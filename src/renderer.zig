const std = @import("std");
const vec3 = @import("vec3.zig");
const Color = vec3.Color;
const Vec3 = vec3.Vec3;
const ray_mod = @import("ray.zig");
const Ray = ray_mod.Ray;
const Interval = ray_mod.Interval;
const HitRecord = ray_mod.HitRecord;
const Camera = @import("camera.zig").Camera;
const Scene = @import("scene.zig").Scene;
const Rng = @import("rng.zig").Rng;
const Perlin = @import("texture.zig").Perlin;
const BvhStats = @import("bvh.zig").BvhStats;

pub const RenderMode = enum {
    beauty,
    normals,
    depth,
    bvh_heatmap,

    pub fn fromString(s: []const u8) RenderMode {
        if (std.mem.eql(u8, s, "normals")) return .normals;
        if (std.mem.eql(u8, s, "depth")) return .depth;
        if (std.mem.eql(u8, s, "bvh") or std.mem.eql(u8, s, "bvh_heatmap")) return .bvh_heatmap;
        return .beauty;
    }
};

pub const RenderConfig = struct {
    width: u32 = 800,
    height: u32 = 450,
    samples: u32 = 32,
    max_depth: u32 = 12,
    threads: u32 = 0, // 0 = auto detect CPU count
    seed: u64 = 20261218,
    exposure: f64 = 1.0,
    firefly_clamp: f64 = 12.0,
    mode: RenderMode = .beauty,
    tone_map: bool = true,
};

pub const RenderStats = struct {
    width: u32,
    height: u32,
    samples_completed: u32,
    rays_traced: u64,
    bvh_node_visits: u64,
    bvh_prim_tests: u64,
    bvh_nodes: usize,
    bvh_depth: u32,
    primitives: usize,
    threads_used: u32,
    elapsed_ms: f64,
    rays_per_sec: f64,
};

pub const RenderResult = struct {
    allocator: std.mem.Allocator,
    width: u32,
    height: u32,
    rgb: []u8,
    stats: RenderStats,

    pub fn deinit(self: *RenderResult) void {
        self.allocator.free(self.rgb);
    }
};

/// Optional progress callback called after each sample pass finishes.
pub const ProgressState = struct {
    current_sample: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    cancel: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    rays_traced: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    bvh_visits: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    prim_tests: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
};

const WorkerCtx = struct {
    scene: *const Scene,
    camera: Camera,
    perlin: *const Perlin,
    cfg: RenderConfig,
    accum: []Color,
    rgb: []u8,
    sample_idx: u32,
    next_row: *std.atomic.Value(u32),
    progress: *ProgressState,
};

fn workerFn(ctx: *WorkerCtx) void {
    const w = ctx.cfg.width;
    const h = ctx.cfg.height;
    const inv_w = 1.0 / @as(f64, @floatFromInt(w));
    const inv_h = 1.0 / @as(f64, @floatFromInt(h));
    const inv_spp = 1.0 / @as(f64, @floatFromInt(ctx.sample_idx + 1));

    var local_rays: u64 = 0;
    var local_visits: u64 = 0;
    var local_tests: u64 = 0;

    while (true) {
        if (ctx.progress.cancel.load(.monotonic)) break;
        const row = ctx.next_row.fetchAdd(1, .monotonic);
        if (row >= h) break;

        var rng = Rng.init(ctx.cfg.seed ^ (@as(u64, ctx.sample_idx) *% 0x9e3779b97f4a7c15) ^ (@as(u64, row) *% 0xbf58476d1ce4e5b9));
        const v_base = @as(f64, @floatFromInt(h - 1 - row));

        var x: u32 = 0;
        while (x < w) : (x += 1) {
            const u = (@as(f64, @floatFromInt(x)) + rng.float()) * inv_w;
            const v = (v_base + rng.float()) * inv_h;
            const ray = ctx.camera.getRay(u, v, &rng);

            var stats = BvhStats{};
            var sample_col = switch (ctx.cfg.mode) {
                .beauty => tracePath(ctx.scene, ray, ctx.cfg.max_depth, &rng, ctx.perlin, &stats, &local_rays),
                .normals => traceNormal(ctx.scene, ray, &rng, &stats, &local_rays),
                .depth => traceDepth(ctx.scene, ray, &rng, &stats, &local_rays),
                .bvh_heatmap => traceBvhHeat(ctx.scene, ray, &rng, &stats, &local_rays),
            };
            local_visits += stats.node_visits;
            local_tests += stats.prim_tests;

            if (!sample_col.isFinite()) sample_col = Color.zero;
            if (ctx.cfg.mode == .beauty and ctx.cfg.firefly_clamp > 0.0) {
                sample_col = sample_col.clampLuminance(ctx.cfg.firefly_clamp);
            }

            const px_idx = @as(usize, row) * @as(usize, w) + @as(usize, x);
            ctx.accum[px_idx] = ctx.accum[px_idx].add(sample_col);

            var avg = ctx.accum[px_idx].scale(inv_spp);
            if (ctx.cfg.mode == .beauty) {
                avg = avg.scale(ctx.cfg.exposure);
                if (ctx.cfg.tone_map) avg = vec3.acesFilm(avg);
            } else {
                avg = avg.clamp(0.0, 1.0);
            }
            const rgb8 = vec3.colorToRgb8(avg);
            ctx.rgb[px_idx * 3 + 0] = rgb8[0];
            ctx.rgb[px_idx * 3 + 1] = rgb8[1];
            ctx.rgb[px_idx * 3 + 2] = rgb8[2];
        }
    }

    _ = ctx.progress.rays_traced.fetchAdd(local_rays, .monotonic);
    _ = ctx.progress.bvh_visits.fetchAdd(local_visits, .monotonic);
    _ = ctx.progress.prim_tests.fetchAdd(local_tests, .monotonic);
}

fn tracePath(
    scene: *const Scene,
    initial_ray: Ray,
    max_depth: u32,
    rng: *Rng,
    perlin: *const Perlin,
    stats: *BvhStats,
    ray_counter: *u64,
) Color {
    var cur_ray = initial_ray;
    var throughput = Color.one;
    var radiance = Color.zero;

    var depth: u32 = 0;
    while (depth < max_depth) : (depth += 1) {
        ray_counter.* += 1;
        var rec = HitRecord{};
        const bvh = &(scene.bvh orelse return radiance);
        if (!bvh.hit(cur_ray, Interval.init(0.001, std.math.inf(f64)), &rec, rng, stats)) {
            radiance = radiance.add(throughput.mul(scene.env.sample(cur_ray.dir)));
            break;
        }

        const mat = scene.materials.items[rec.mat_index];
        const emit = mat.emitted();
        if (emit.maxElement() > 0.0) {
            radiance = radiance.add(throughput.mul(emit));
        }

        const scattered = mat.scatter(cur_ray, rec, rng, perlin) orelse break;
        throughput = throughput.mul(scattered.attenuation);
        cur_ray = scattered.scattered;

        // Russian Roulette termination after a few bounces
        if (depth >= 4) {
            const p = std.math.clamp(throughput.maxElement(), 0.05, 0.95);
            if (rng.float() > p) break;
            throughput = throughput.divScalar(p);
        }
    }

    return radiance;
}

fn traceNormal(scene: *const Scene, ray: Ray, rng: *Rng, stats: *BvhStats, ray_counter: *u64) Color {
    ray_counter.* += 1;
    var rec = HitRecord{};
    const bvh = &(scene.bvh orelse return Color.zero);
    if (!bvh.hit(ray, Interval.init(0.001, std.math.inf(f64)), &rec, rng, stats)) {
        return Color.init(0.08, 0.09, 0.12);
    }
    return rec.normal.add(Vec3.one).scale(0.5);
}

fn traceDepth(scene: *const Scene, ray: Ray, rng: *Rng, stats: *BvhStats, ray_counter: *u64) Color {
    ray_counter.* += 1;
    var rec = HitRecord{};
    const bvh = &(scene.bvh orelse return Color.zero);
    if (!bvh.hit(ray, Interval.init(0.001, std.math.inf(f64)), &rec, rng, stats)) {
        return Color.zero;
    }
    const d = 1.0 - std.math.clamp(rec.t / 18.0, 0.0, 1.0);
    const v = d * d;
    return Color.init(v * 0.95, v * 0.92, v);
}

fn traceBvhHeat(scene: *const Scene, ray: Ray, rng: *Rng, stats: *BvhStats, ray_counter: *u64) Color {
    ray_counter.* += 1;
    var rec = HitRecord{};
    const before = stats.node_visits;
    const bvh = &(scene.bvh orelse return Color.zero);
    _ = bvh.hit(ray, Interval.init(0.001, std.math.inf(f64)), &rec, rng, stats);
    const cost = @as(f64, @floatFromInt(stats.node_visits - before));
    const t = std.math.clamp(cost / 28.0, 0.0, 1.0);
    // Deep indigo -> cyan -> amber -> crimson heatmap
    if (t < 0.35) return Color.lerp(Color.init(0.04, 0.06, 0.18), Color.init(0.08, 0.72, 0.85), t / 0.35);
    if (t < 0.7) return Color.lerp(Color.init(0.08, 0.72, 0.85), Color.init(0.98, 0.76, 0.18), (t - 0.35) / 0.35);
    return Color.lerp(Color.init(0.98, 0.76, 0.18), Color.init(0.92, 0.16, 0.18), (t - 0.7) / 0.3);
}

pub fn render(
    allocator: std.mem.Allocator,
    scene: *const Scene,
    cfg: RenderConfig,
    progress_opt: ?*ProgressState,
    external_rgb: ?[]u8,
) !RenderResult {
    const start_ns = monotonicNs();
    const w = @max(1, cfg.width);
    const h = @max(1, cfg.height);
    const pixel_count = @as(usize, w) * @as(usize, h);

    const accum = try allocator.alloc(Color, pixel_count);
    defer allocator.free(accum);
    @memset(accum, Color.zero);

    const owns_rgb = external_rgb == null;
    const rgb = external_rgb orelse try allocator.alloc(u8, pixel_count * 3);
    errdefer if (owns_rgb) allocator.free(rgb);

    const aspect = @as(f64, @floatFromInt(w)) / @as(f64, @floatFromInt(h));
    const camera = Camera.init(scene.camera, aspect);
    const perlin = Perlin.init(1337);

    const detected = std.Thread.getCpuCount() catch 4;
    const threads_used: u32 = if (cfg.threads > 0)
        @min(cfg.threads, 32)
    else
        @intCast(@min(@max(detected, 1), 16));

    var local_progress = ProgressState{};
    const progress = progress_opt orelse &local_progress;
    progress.current_sample.store(0, .monotonic);
    progress.rays_traced.store(0, .monotonic);
    progress.bvh_visits.store(0, .monotonic);
    progress.prim_tests.store(0, .monotonic);

    var completed: u32 = 0;
    var s: u32 = 0;
    while (s < cfg.samples) : (s += 1) {
        if (progress.cancel.load(.monotonic)) break;

        var next_row = std.atomic.Value(u32).init(0);
        var ctx = WorkerCtx{
            .scene = scene,
            .camera = camera,
            .perlin = &perlin,
            .cfg = .{
                .width = w,
                .height = h,
                .samples = cfg.samples,
                .max_depth = cfg.max_depth,
                .threads = threads_used,
                .seed = cfg.seed,
                .exposure = cfg.exposure,
                .firefly_clamp = cfg.firefly_clamp,
                .mode = cfg.mode,
                .tone_map = cfg.tone_map,
            },
            .accum = accum,
            .rgb = rgb,
            .sample_idx = s,
            .next_row = &next_row,
            .progress = progress,
        };

        if (threads_used <= 1) {
            workerFn(&ctx);
        } else {
            var handles: [32]std.Thread = undefined;
            var spawned: usize = 0;
            while (spawned < threads_used) : (spawned += 1) {
                handles[spawned] = std.Thread.spawn(.{}, workerFn, .{&ctx}) catch break;
            }
            if (spawned == 0) {
                workerFn(&ctx);
            } else {
                for (handles[0..spawned]) |t| t.join();
            }
        }
        completed = s + 1;
        progress.current_sample.store(completed, .monotonic);
    }

    const elapsed_ns = monotonicNs() - start_ns;
    const elapsed_ms = @as(f64, @floatFromInt(elapsed_ns)) / 1_000_000.0;
    const rays = progress.rays_traced.load(.monotonic);
    const rps = if (elapsed_ms > 0.001) @as(f64, @floatFromInt(rays)) / (elapsed_ms / 1000.0) else 0.0;

    const bvh_nodes: usize = if (scene.bvh) |b| b.nodes.len else 0;
    const bvh_depth: u32 = if (scene.bvh) |b| b.depth else 0;

    return .{
        .allocator = allocator,
        .width = w,
        .height = h,
        .rgb = rgb,
        .stats = .{
            .width = w,
            .height = h,
            .samples_completed = completed,
            .rays_traced = rays,
            .bvh_node_visits = progress.bvh_visits.load(.monotonic),
            .bvh_prim_tests = progress.prim_tests.load(.monotonic),
            .bvh_nodes = bvh_nodes,
            .bvh_depth = bvh_depth,
            .primitives = scene.primitives.items.len,
            .threads_used = threads_used,
            .elapsed_ms = elapsed_ms,
            .rays_per_sec = rps,
        },
    };
}

fn monotonicNs() u64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

test "renderer produces non-empty image" {
    var scene = try Scene.loadBuiltin(std.testing.allocator, "studio");
    defer scene.deinit();

    var res = try render(std.testing.allocator, &scene, .{
        .width = 48,
        .height = 27,
        .samples = 2,
        .max_depth = 5,
        .threads = 2,
    }, null, null);
    defer res.deinit();

    try std.testing.expectEqual(@as(usize, 48 * 27 * 3), res.rgb.len);
    try std.testing.expect(res.stats.rays_traced > 0);
    try std.testing.expectEqual(@as(u32, 2), res.stats.samples_completed);
}
