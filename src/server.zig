const std = @import("std");
const scene_mod = @import("scene.zig");
const Scene = scene_mod.Scene;
const renderer = @import("renderer.zig");
const image = @import("image.zig");
const vec3 = @import("vec3.zig");

const c = std.c;
const posix = std.posix;

const StudioState = struct {
    allocator: std.mem.Allocator,
    mutex: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    rendering: bool = false,
    generation: u64 = 0,
    scene_id: [64]u8 = undefined,
    scene_id_len: usize = 0,
    scene_name: [128]u8 = undefined,
    scene_name_len: usize = 0,
    mode: renderer.RenderMode = .beauty,
    width: u32 = 640,
    height: u32 = 360,
    target_samples: u32 = 32,
    completed_samples: u32 = 0,
    max_depth: u32 = 12,
    exposure: f64 = 1.0,
    rays_traced: u64 = 0,
    bvh_node_visits: u64 = 0,
    bvh_prim_tests: u64 = 0,
    bvh_nodes: usize = 0,
    bvh_depth: u32 = 0,
    primitives: usize = 0,
    threads_used: u32 = 0,
    elapsed_ms: f64 = 0.0,
    rays_per_sec: f64 = 0.0,
    frame_png: ?[]u8 = null,
    active_progress: ?*renderer.ProgressState = null,
    active_thread: ?std.Thread = null,
    last_error: [160]u8 = undefined,
    last_error_len: usize = 0,

    fn lock(self: *StudioState) void {
        while (self.mutex.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
            std.atomic.spinLoopHint();
        }
    }

    fn unlock(self: *StudioState) void {
        self.mutex.store(false, .release);
    }

    fn setSceneInfo(self: *StudioState, id: []const u8, name: []const u8) void {
        const id_n = @min(id.len, self.scene_id.len);
        @memcpy(self.scene_id[0..id_n], id[0..id_n]);
        self.scene_id_len = id_n;
        const nm_n = @min(name.len, self.scene_name.len);
        @memcpy(self.scene_name[0..nm_n], name[0..nm_n]);
        self.scene_name_len = nm_n;
    }

    fn setError(self: *StudioState, msg: []const u8) void {
        const n = @min(msg.len, self.last_error.len);
        @memcpy(self.last_error[0..n], msg[0..n]);
        self.last_error_len = n;
    }

    fn deinit(self: *StudioState) void {
        self.cancelAndJoin();
        if (self.frame_png) |png| self.allocator.free(png);
    }

    fn cancelAndJoin(self: *StudioState) void {
        self.lock();
        if (self.active_progress) |p| p.cancel.store(true, .monotonic);
        const maybe_thread = self.active_thread;
        self.active_thread = null;
        self.unlock();
        if (maybe_thread) |t| t.join();
    }
};

const RenderJob = struct {
    state: *StudioState,
    scene: Scene,
    cfg: renderer.RenderConfig,
    scene_id: [64]u8,
    scene_id_len: usize,
    generation: u64,
};

fn renderJobThread(job: *RenderJob) void {
    defer {
        job.scene.deinit();
        job.state.allocator.destroy(job);
    }

    const s = job.state;
    const alloc = s.allocator;
    const pixel_count = @as(usize, job.cfg.width) * @as(usize, job.cfg.height);
    const rgb = alloc.alloc(u8, pixel_count * 3) catch {
        s.lock();
        s.rendering = false;
        s.setError("Out of memory allocating framebuffer");
        s.unlock();
        return;
    };
    defer alloc.free(rgb);
    @memset(rgb, 14);

    var progress = renderer.ProgressState{};
    s.lock();
    if (s.generation != job.generation) {
        s.unlock();
        return;
    }
    s.active_progress = &progress;
    s.rendering = true;
    s.completed_samples = 0;
    s.target_samples = job.cfg.samples;
    s.width = job.cfg.width;
    s.height = job.cfg.height;
    s.mode = job.cfg.mode;
    s.max_depth = job.cfg.max_depth;
    s.exposure = job.cfg.exposure;
    s.bvh_nodes = if (job.scene.bvh) |b| b.nodes.len else 0;
    s.bvh_depth = if (job.scene.bvh) |b| b.depth else 0;
    s.primitives = job.scene.primitives.items.len;
    s.setSceneInfo(job.scene_id[0..job.scene_id_len], job.scene.name);
    s.last_error_len = 0;
    s.unlock();

    // Render progressively in small batches so the browser sees live convergence!
    const batch_size: u32 = if (job.cfg.width * job.cfg.height > 640 * 360) 2 else 4;
    var done: u32 = 0;
    const start_ns = monotonicNs();

    // Accumulator persists across progressive batches.
    const accum = alloc.alloc(vec3.Color, pixel_count) catch {
        s.lock();
        s.active_progress = null;
        s.rendering = false;
        s.setError("Out of memory allocating accumulator");
        s.unlock();
        return;
    };
    defer alloc.free(accum);
    @memset(accum, vec3.Color.zero);

    var total_rays: u64 = 0;
    var total_visits: u64 = 0;
    var total_tests: u64 = 0;
    var threads_used: u32 = 0;

    while (done < job.cfg.samples) {
        if (progress.cancel.load(.monotonic)) break;
        const step = @min(batch_size, job.cfg.samples - done);

        // Simple progressive rendering: run single pass at done+step by reusing renderer.render with external_rgb
        // For clean progressive refinement without duplicating trace logic, render chunks and blend linearly.
        const chunk_res = renderer.render(alloc, &job.scene, .{
            .width = job.cfg.width,
            .height = job.cfg.height,
            .samples = step,
            .max_depth = job.cfg.max_depth,
            .threads = job.cfg.threads,
            .seed = job.cfg.seed +% (@as(u64, done) *% 0x9e3779b97f4a7c15),
            .exposure = job.cfg.exposure,
            .firefly_clamp = job.cfg.firefly_clamp,
            .mode = job.cfg.mode,
            .tone_map = false,
        }, &progress, null) catch break;
        defer alloc.free(chunk_res.rgb);

        const prev_w = @as(f64, @floatFromInt(done));
        const step_w = @as(f64, @floatFromInt(step));
        const new_total = prev_w + step_w;

        for (0..pixel_count) |i| {
            const cr = srgbToLinear(@as(f64, @floatFromInt(chunk_res.rgb[i * 3 + 0])) / 255.0);
            const cg = srgbToLinear(@as(f64, @floatFromInt(chunk_res.rgb[i * 3 + 1])) / 255.0);
            const cb = srgbToLinear(@as(f64, @floatFromInt(chunk_res.rgb[i * 3 + 2])) / 255.0);
            accum[i] = accum[i].add(vec3.Color.init(cr, cg, cb).scale(step_w));
            var avg = accum[i].divScalar(new_total);
            if (job.cfg.mode == .beauty and job.cfg.tone_map) {
                avg = vec3.acesFilm(avg);
            }
            const rgb8 = vec3.colorToRgb8(avg);
            rgb[i * 3 + 0] = rgb8[0];
            rgb[i * 3 + 1] = rgb8[1];
            rgb[i * 3 + 2] = rgb8[2];
        }

        done += step;
        total_rays += chunk_res.stats.rays_traced;
        total_visits += chunk_res.stats.bvh_node_visits;
        total_tests += chunk_res.stats.bvh_prim_tests;
        threads_used = chunk_res.stats.threads_used;

        const png = image.encodePngRgb(alloc, job.cfg.width, job.cfg.height, rgb) catch null;
        const elapsed_ms = @as(f64, @floatFromInt(monotonicNs() - start_ns)) / 1_000_000.0;
        const rps = if (elapsed_ms > 0.001) @as(f64, @floatFromInt(total_rays)) / (elapsed_ms / 1000.0) else 0.0;

        s.lock();
        if (s.generation == job.generation) {
            if (png) |new_png| {
                if (s.frame_png) |old| alloc.free(old);
                s.frame_png = new_png;
            }
            s.completed_samples = done;
            s.rays_traced = total_rays;
            s.bvh_node_visits = total_visits;
            s.bvh_prim_tests = total_tests;
            s.threads_used = threads_used;
            s.elapsed_ms = elapsed_ms;
            s.rays_per_sec = rps;
        } else {
            if (png) |new_png| alloc.free(new_png);
            s.unlock();
            break;
        }
        s.unlock();
    }

    s.lock();
    if (s.generation == job.generation) {
        s.rendering = false;
        s.active_progress = null;
    }
    s.unlock();
}

fn srgbToLinear(ch: f64) f64 {
    if (ch <= 0.04045) return ch / 12.92;
    return std.math.pow(f64, (ch + 0.055) / 1.055, 2.4);
}

fn monotonicNs() u64 {
    var ts: c.timespec = undefined;
    _ = c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

fn startRender(state: *StudioState, scene: Scene, scene_id: []const u8, cfg: renderer.RenderConfig) !void {
    state.cancelAndJoin();
    const job = try state.allocator.create(RenderJob);
    var id_buf: [64]u8 = undefined;
    const id_len = @min(scene_id.len, id_buf.len);
    @memcpy(id_buf[0..id_len], scene_id[0..id_len]);

    state.lock();
    state.generation += 1;
    const gen = state.generation;
    state.rendering = true;
    state.unlock();

    job.* = .{
        .state = state,
        .scene = scene,
        .cfg = cfg,
        .scene_id = id_buf,
        .scene_id_len = id_len,
        .generation = gen,
    };

    const t = try std.Thread.spawn(.{}, renderJobThread, .{job});
    state.lock();
    state.active_thread = t;
    state.unlock();
}

fn sendAll(fd: c.fd_t, data: []const u8) void {
    var sent: usize = 0;
    while (sent < data.len) {
        const rc = c.send(fd, data.ptr + sent, data.len - sent, 0);
        if (rc <= 0) return;
        sent += @intCast(rc);
    }
}

fn sendResponse(fd: c.fd_t, status: []const u8, content_type: []const u8, body: []const u8) void {
    var hdr_buf: [512]u8 = undefined;
    const hdr = std.fmt.bufPrint(
        &hdr_buf,
        "HTTP/1.1 {s}\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nCache-Control: no-store\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n",
        .{ status, content_type, body.len },
    ) catch return;
    sendAll(fd, hdr);
    sendAll(fd, body);
}

fn readHttpRequest(allocator: std.mem.Allocator, fd: c.fd_t) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);
    var tmp: [4096]u8 = undefined;
    var header_end: ?usize = null;
    var content_len: usize = 0;

    while (buf.items.len < 2 * 1024 * 1024) {
        const rc = c.recv(fd, &tmp, tmp.len, 0);
        if (rc <= 0) break;
        try buf.appendSlice(allocator, tmp[0..@intCast(rc)]);

        if (header_end == null) {
            if (std.mem.indexOf(u8, buf.items, "\r\n\r\n")) |idx| {
                header_end = idx + 4;
                content_len = parseContentLength(buf.items[0..idx]);
            }
        }
        if (header_end) |he| {
            if (buf.items.len >= he + content_len) break;
        }
    }
    return try buf.toOwnedSlice(allocator);
}

fn parseContentLength(headers: []const u8) usize {
    var lines = std.mem.splitSequence(u8, headers, "\r\n");
    while (lines.next()) |line| {
        if (line.len >= 15 and std.ascii.eqlIgnoreCase(line[0..15], "content-length:")) {
            const val = std.mem.trim(u8, line[15..], " \t");
            return std.fmt.parseInt(usize, val, 10) catch 0;
        }
    }
    return 0;
}

pub fn serve(allocator: std.mem.Allocator, port: u16, index_html: []const u8) !void {
    const fd = c.socket(c.AF.INET, c.SOCK.STREAM, 0);
    if (fd < 0) return error.SocketCreateFailed;
    defer _ = c.close(fd);

    const opt: c_int = 1;
    _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.REUSEADDR, &opt, @sizeOf(c_int));

    var addr = std.mem.zeroes(c.sockaddr.in);
    addr.family = c.AF.INET;
    addr.port = std.mem.nativeToBig(u16, port);
    addr.addr = 0; // 0.0.0.0

    if (c.bind(fd, @ptrCast(&addr), @sizeOf(c.sockaddr.in)) < 0) return error.BindFailed;
    if (c.listen(fd, 16) < 0) return error.ListenFailed;

    var state = StudioState{ .allocator = allocator };
    defer state.deinit();

    // Kick off an immediate hero render so the studio opens with a gorgeous live frame!
    if (Scene.loadBuiltin(allocator, "studio")) |hero| {
        startRender(&state, hero, "studio", .{
            .width = 640,
            .height = 360,
            .samples = 24,
            .max_depth = 10,
            .exposure = 1.0,
            .mode = .beauty,
        }) catch {};
    } else |_| {}

    std.debug.print("Helios Studio listening on http://127.0.0.1:{d}\n", .{port});
    std.debug.print("Press Ctrl+C to stop.\n", .{});

    while (true) {
        var client_addr: c.sockaddr.in = undefined;
        var client_len: c.socklen_t = @sizeOf(c.sockaddr.in);
        const client_fd = c.accept(fd, @ptrCast(&client_addr), &client_len);
        if (client_fd < 0) continue;
        defer _ = c.close(client_fd);

        const req = readHttpRequest(allocator, client_fd) catch continue;
        defer allocator.free(req);
        if (req.len == 0) continue;

        const first_line_end = std.mem.indexOf(u8, req, "\r\n") orelse continue;
        const first_line = req[0..first_line_end];
        var parts = std.mem.splitScalar(u8, first_line, ' ');
        const method = parts.next() orelse continue;
        const raw_path = parts.next() orelse continue;
        const q_idx = std.mem.indexOfScalar(u8, raw_path, '?');
        const path = if (q_idx) |i| raw_path[0..i] else raw_path;

        const body = if (std.mem.indexOf(u8, req, "\r\n\r\n")) |idx| req[idx + 4 ..] else "";

        if (std.mem.eql(u8, method, "OPTIONS")) {
            sendResponse(client_fd, "204 No Content", "text/plain", "");
            continue;
        }

        if (std.mem.eql(u8, method, "GET") and (std.mem.eql(u8, path, "/") or std.mem.eql(u8, path, "/index.html"))) {
            sendResponse(client_fd, "200 OK", "text/html; charset=utf-8", index_html);
        } else if (std.mem.eql(u8, method, "GET") and std.mem.eql(u8, path, "/api/scenes")) {
            var json_out: std.ArrayList(u8) = .empty;
            defer json_out.deinit(allocator);
            try json_out.appendSlice(allocator, "[");
            for (scene_mod.builtin_scenes, 0..) |m, i| {
                if (i > 0) try json_out.appendSlice(allocator, ",");
                var buf: [512]u8 = undefined;
                const item = try std.fmt.bufPrint(
                    &buf,
                    "{{\"id\":\"{s}\",\"name\":\"{s}\",\"description\":\"{s}\"}}",
                    .{ m.id, m.name, m.description },
                );
                try json_out.appendSlice(allocator, item);
            }
            try json_out.appendSlice(allocator, "]");
            sendResponse(client_fd, "200 OK", "application/json", json_out.items);
        } else if (std.mem.eql(u8, method, "GET") and std.mem.eql(u8, path, "/api/status")) {
            state.lock();
            const mode_str = switch (state.mode) {
                .beauty => "beauty",
                .normals => "normals",
                .depth => "depth",
                .bvh_heatmap => "bvh",
            };
            var status_buf: [1024]u8 = undefined;
            const json_str = std.fmt.bufPrint(
                &status_buf,
                "{{\"rendering\":{s},\"scene_id\":\"{s}\",\"scene_name\":\"{s}\",\"mode\":\"{s}\",\"width\":{d},\"height\":{d},\"completed_samples\":{d},\"target_samples\":{d},\"max_depth\":{d},\"exposure\":{d:.2},\"rays_traced\":{d},\"bvh_node_visits\":{d},\"bvh_prim_tests\":{d},\"bvh_nodes\":{d},\"bvh_depth\":{d},\"primitives\":{d},\"threads_used\":{d},\"elapsed_ms\":{d:.1},\"rays_per_sec\":{d:.0},\"has_frame\":{s},\"error\":\"{s}\"}}",
                .{
                    if (state.rendering) "true" else "false",
                    state.scene_id[0..state.scene_id_len],
                    state.scene_name[0..state.scene_name_len],
                    mode_str,
                    state.width,
                    state.height,
                    state.completed_samples,
                    state.target_samples,
                    state.max_depth,
                    state.exposure,
                    state.rays_traced,
                    state.bvh_node_visits,
                    state.bvh_prim_tests,
                    state.bvh_nodes,
                    state.bvh_depth,
                    state.primitives,
                    state.threads_used,
                    state.elapsed_ms,
                    state.rays_per_sec,
                    if (state.frame_png != null) "true" else "false",
                    state.last_error[0..state.last_error_len],
                },
            ) catch "{}";
            state.unlock();
            sendResponse(client_fd, "200 OK", "application/json", json_str);
        } else if (std.mem.eql(u8, method, "GET") and std.mem.eql(u8, path, "/api/frame.png")) {
            state.lock();
            const copy = if (state.frame_png) |png| allocator.dupe(u8, png) catch null else null;
            state.unlock();
            if (copy) |png| {
                defer allocator.free(png);
                sendResponse(client_fd, "200 OK", "image/png", png);
            } else {
                sendResponse(client_fd, "204 No Content", "image/png", "");
            }
        } else if (std.mem.eql(u8, method, "POST") and std.mem.eql(u8, path, "/api/cancel")) {
            state.cancelAndJoin();
            sendResponse(client_fd, "200 OK", "application/json", "{\"ok\":true}");
        } else if (std.mem.eql(u8, method, "POST") and std.mem.eql(u8, path, "/api/render")) {
            var parsed = std.json.parseFromSlice(std.json.Value, allocator, body, .{}) catch {
                sendResponse(client_fd, "400 Bad Request", "application/json", "{\"error\":\"Invalid JSON\"}");
                continue;
            };
            defer parsed.deinit();
            const obj = if (parsed.value == .object) parsed.value.object else {
                sendResponse(client_fd, "400 Bad Request", "application/json", "{\"error\":\"Expected JSON object\"}");
                continue;
            };
            const sid = if (obj.get("scene")) |v| (if (v == .string) v.string else "studio") else "studio";
            var scn = try Scene.loadBuiltin(allocator, sid);
            const width = std.math.clamp(getJsonU32(obj, "width", 640), 160, 1920);
            const height = std.math.clamp(getJsonU32(obj, "height", 360), 90, 1080);
            const samples = std.math.clamp(getJsonU32(obj, "samples", 32), 1, 1024);
            const max_depth = std.math.clamp(getJsonU32(obj, "max_depth", 12), 1, 32);
            const exposure = std.math.clamp(getJsonF64(obj, "exposure", 1.0), 0.1, 8.0);
            const mode_s = if (obj.get("mode")) |v| (if (v == .string) v.string else "beauty") else "beauty";
            if (obj.get("vfov")) |v| scn.camera.vfov_deg = std.math.clamp(jsonValF64(v, scn.camera.vfov_deg), 10.0, 90.0);
            if (obj.get("aperture")) |v| scn.camera.aperture = std.math.clamp(jsonValF64(v, scn.camera.aperture), 0.0, 1.0);

            try startRender(&state, scn, sid, .{
                .width = width,
                .height = height,
                .samples = samples,
                .max_depth = max_depth,
                .exposure = exposure,
                .mode = renderer.RenderMode.fromString(mode_s),
            });
            sendResponse(client_fd, "200 OK", "application/json", "{\"ok\":true}");
        } else if (std.mem.eql(u8, method, "POST") and std.mem.eql(u8, path, "/api/render-custom")) {
            var parsed = std.json.parseFromSlice(std.json.Value, allocator, body, .{}) catch {
                sendResponse(client_fd, "400 Bad Request", "application/json", "{\"error\":\"Invalid JSON\"}");
                continue;
            };
            defer parsed.deinit();
            const obj = if (parsed.value == .object) parsed.value.object else {
                sendResponse(client_fd, "400 Bad Request", "application/json", "{\"error\":\"Expected JSON object\"}");
                continue;
            };
            const scene_json = if (obj.get("scene_json")) |v| (if (v == .string) v.string else "") else "";
            const scn = Scene.loadFromJson(allocator, scene_json) catch {
                sendResponse(client_fd, "400 Bad Request", "application/json", "{\"error\":\"Invalid scene JSON schema\"}");
                continue;
            };
            const width = std.math.clamp(getJsonU32(obj, "width", 640), 160, 1920);
            const height = std.math.clamp(getJsonU32(obj, "height", 360), 90, 1080);
            const samples = std.math.clamp(getJsonU32(obj, "samples", 24), 1, 1024);
            const max_depth = std.math.clamp(getJsonU32(obj, "max_depth", 10), 1, 32);
            const exposure = std.math.clamp(getJsonF64(obj, "exposure", 1.0), 0.1, 8.0);
            const mode_s = if (obj.get("mode")) |v| (if (v == .string) v.string else "beauty") else "beauty";

            try startRender(&state, scn, "custom", .{
                .width = width,
                .height = height,
                .samples = samples,
                .max_depth = max_depth,
                .exposure = exposure,
                .mode = renderer.RenderMode.fromString(mode_s),
            });
            sendResponse(client_fd, "200 OK", "application/json", "{\"ok\":true}");
        } else {
            sendResponse(client_fd, "404 Not Found", "application/json", "{\"error\":\"Not found\"}");
        }
    }
    _ = posix;
}

fn jsonValF64(v: std.json.Value, fallback: f64) f64 {
    return switch (v) {
        .float => |f| f,
        .integer => |i| @floatFromInt(i),
        else => fallback,
    };
}

fn getJsonF64(obj: std.json.ObjectMap, key: []const u8, fallback: f64) f64 {
    const v = obj.get(key) orelse return fallback;
    return jsonValF64(v, fallback);
}

fn getJsonU32(obj: std.json.ObjectMap, key: []const u8, fallback: u32) u32 {
    const v = obj.get(key) orelse return fallback;
    return switch (v) {
        .integer => |i| if (i > 0) @intCast(i) else fallback,
        .float => |f| if (f > 0) @intFromFloat(f) else fallback,
        else => fallback,
    };
}
