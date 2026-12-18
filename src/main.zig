const std = @import("std");
const scene_mod = @import("scene.zig");
const Scene = scene_mod.Scene;
const renderer = @import("renderer.zig");
const image = @import("image.zig");
const server = @import("server.zig");
const ui = @import("ui_assets");

const c = std.c;

fn dupeZ(allocator: std.mem.Allocator, s: []const u8) ![:0]u8 {
    const buf = try allocator.alloc(u8, s.len + 1);
    @memcpy(buf[0..s.len], s);
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

fn writeFile(path: []const u8, data: []const u8) !void {
    const path_z = try dupeZ(std.heap.c_allocator, path);
    defer std.heap.c_allocator.free(path_z.ptr[0 .. path_z.len + 1]);
    const f = c.fopen(path_z.ptr, "wb") orelse return error.FileOpenFailed;
    defer _ = c.fclose(f);
    if (data.len > 0) {
        const written = c.fwrite(data.ptr, 1, data.len, f);
        if (written != data.len) return error.FileWriteFailed;
    }
}

fn readFile(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    const path_z = try dupeZ(allocator, path);
    defer allocator.free(path_z.ptr[0 .. path_z.len + 1]);
    const f = c.fopen(path_z.ptr, "rb") orelse return error.FileOpenFailed;
    defer _ = c.fclose(f);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var tmp: [4096]u8 = undefined;
    while (true) {
        const got = c.fread(&tmp, 1, tmp.len, f);
        if (got == 0) break;
        try out.appendSlice(allocator, tmp[0..got]);
    }
    return try out.toOwnedSlice(allocator);
}

fn printUsage() void {
    std.debug.print(
        \\Helios — Physically-Based Path Tracer & Interactive Studio (Zig)
        \\
        \\USAGE:
        \\  helios render [options]   Render a scene to PNG or PPM
        \\  helios serve [options]    Launch the interactive Web Studio server
        \\  helios scenes             List built-in showcase scenes
        \\  helios bench              Run a quick multi-threaded benchmark
        \\  helios help               Show this help message
        \\
        \\RENDER OPTIONS:
        \\  --scene <id>       Built-in scene (studio, cornell, volumetric, spheres, marble)
        \\  --file <path>      Load a custom JSON scene file
        \\  --width <px>       Output width (default: 800)
        \\  --height <px>      Output height (default: 450)
        \\  --samples <n>      Samples per pixel (default: 64)
        \\  --depth <n>        Max bounce depth (default: 12)
        \\  --exposure <f>     Exposure multiplier (default: 1.0)
        \\  --mode <m>         beauty | normals | depth | bvh (default: beauty)
        \\  --threads <n>      Worker threads (0 = auto)
        \\  --out <path>       Output path (.png or .ppm, default: render.png)
        \\
        \\SERVE OPTIONS:
        \\  --port <n>         HTTP port for Helios Studio (default: 8080)
        \\
    , .{});
}

pub fn main(init: std.process.Init.Minimal) !void {
    const allocator = std.heap.c_allocator;

    // Collect CLI arguments safely across Zig 0.17.1
    var args_list: std.ArrayList([]const u8) = .empty;
    defer args_list.deinit(allocator);
    var it = init.args.iterate();
    while (it.next()) |arg| {
        try args_list.append(allocator, arg);
    }
    const args = args_list.items;

    if (args.len < 2) {
        printUsage();
        return;
    }

    const cmd = args[1];
    if (std.mem.eql(u8, cmd, "help") or std.mem.eql(u8, cmd, "-h") or std.mem.eql(u8, cmd, "--help")) {
        printUsage();
        return;
    }

    if (std.mem.eql(u8, cmd, "scenes")) {
        std.debug.print("Built-in Helios scenes:\n", .{});
        for (scene_mod.builtin_scenes) |m| {
            std.debug.print("  {s:<12} {s}\n               {s}\n", .{ m.id, m.name, m.description });
        }
        return;
    }

    if (std.mem.eql(u8, cmd, "serve")) {
        var port: u16 = 8080;
        var i: usize = 2;
        while (i < args.len) : (i += 1) {
            if (std.mem.eql(u8, args[i], "--port") and i + 1 < args.len) {
                i += 1;
                port = std.fmt.parseInt(u16, args[i], 10) catch 8080;
            }
        }
        try server.serve(allocator, port, ui.index_html);
        return;
    }

    if (std.mem.eql(u8, cmd, "bench")) {
        std.debug.print("Running Helios benchmark (spheres, 640x360, 16 spp, max depth 10)...\n", .{});
        var scn = try Scene.loadBuiltin(allocator, "spheres");
        defer scn.deinit();
        var res = try renderer.render(allocator, &scn, .{
            .width = 640,
            .height = 360,
            .samples = 16,
            .max_depth = 10,
        }, null, null);
        defer res.deinit();
        std.debug.print(
            \\  Primitives : {d}
            \\  BVH nodes  : {d} (depth {d})
            \\  Threads    : {d}
            \\  Rays traced: {d}
            \\  BVH visits : {d} ({d:.1} visits/ray)
            \\  Time       : {d:.1} ms
            \\  Throughput : {d:.2} Mrays/s
            \\
        , .{
            res.stats.primitives,
            res.stats.bvh_nodes,
            res.stats.bvh_depth,
            res.stats.threads_used,
            res.stats.rays_traced,
            res.stats.bvh_node_visits,
            if (res.stats.rays_traced > 0) @as(f64, @floatFromInt(res.stats.bvh_node_visits)) / @as(f64, @floatFromInt(res.stats.rays_traced)) else 0.0,
            res.stats.elapsed_ms,
            res.stats.rays_per_sec / 1_000_000.0,
        });
        return;
    }

    if (std.mem.eql(u8, cmd, "render")) {
        var scene_id: []const u8 = "studio";
        var scene_file: ?[]const u8 = null;
        var width: u32 = 800;
        var height: u32 = 450;
        var samples: u32 = 64;
        var depth: u32 = 12;
        var exposure: f64 = 1.0;
        var threads: u32 = 0;
        var mode: renderer.RenderMode = .beauty;
        var out_path: []const u8 = "render.png";

        var i: usize = 2;
        while (i < args.len) : (i += 1) {
            const a = args[i];
            if (std.mem.eql(u8, a, "--scene") and i + 1 < args.len) {
                i += 1;
                scene_id = args[i];
            } else if (std.mem.eql(u8, a, "--file") and i + 1 < args.len) {
                i += 1;
                scene_file = args[i];
            } else if (std.mem.eql(u8, a, "--width") and i + 1 < args.len) {
                i += 1;
                width = std.fmt.parseInt(u32, args[i], 10) catch width;
            } else if (std.mem.eql(u8, a, "--height") and i + 1 < args.len) {
                i += 1;
                height = std.fmt.parseInt(u32, args[i], 10) catch height;
            } else if (std.mem.eql(u8, a, "--samples") and i + 1 < args.len) {
                i += 1;
                samples = std.fmt.parseInt(u32, args[i], 10) catch samples;
            } else if (std.mem.eql(u8, a, "--depth") and i + 1 < args.len) {
                i += 1;
                depth = std.fmt.parseInt(u32, args[i], 10) catch depth;
            } else if (std.mem.eql(u8, a, "--exposure") and i + 1 < args.len) {
                i += 1;
                exposure = std.fmt.parseFloat(f64, args[i]) catch exposure;
            } else if (std.mem.eql(u8, a, "--threads") and i + 1 < args.len) {
                i += 1;
                threads = std.fmt.parseInt(u32, args[i], 10) catch threads;
            } else if (std.mem.eql(u8, a, "--mode") and i + 1 < args.len) {
                i += 1;
                mode = renderer.RenderMode.fromString(args[i]);
            } else if (std.mem.eql(u8, a, "--out") and i + 1 < args.len) {
                i += 1;
                out_path = args[i];
            }
        }

        var scn = if (scene_file) |path| blk: {
            const bytes = try readFile(allocator, path);
            defer allocator.free(bytes);
            break :blk try Scene.loadFromJson(allocator, bytes);
        } else try Scene.loadBuiltin(allocator, scene_id);
        defer scn.deinit();

        std.debug.print("Rendering '{s}' ({d}x{d}, {d} spp, depth {d})...\n", .{ scn.name, width, height, samples, depth });
        var res = try renderer.render(allocator, &scn, .{
            .width = width,
            .height = height,
            .samples = samples,
            .max_depth = depth,
            .exposure = exposure,
            .threads = threads,
            .mode = mode,
        }, null, null);
        defer res.deinit();

        const encoded = if (std.mem.endsWith(u8, out_path, ".ppm"))
            try image.encodePpm(allocator, res.width, res.height, res.rgb)
        else
            try image.encodePngRgb(allocator, res.width, res.height, res.rgb);
        defer allocator.free(encoded);

        try writeFile(out_path, encoded);
        std.debug.print(
            "Saved {s} ({d:.1} ms, {d} rays, {d:.2} Mrays/s, {d} BVH nodes)\n",
            .{ out_path, res.stats.elapsed_ms, res.stats.rays_traced, res.stats.rays_per_sec / 1_000_000.0, res.stats.bvh_nodes },
        );
        return;
    }

    std.debug.print("Unknown command: {s}\n\n", .{cmd});
    printUsage();
}
