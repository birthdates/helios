const std = @import("std");
const ray_mod = @import("ray.zig");
const Ray = ray_mod.Ray;
const Interval = ray_mod.Interval;
const Aabb = ray_mod.Aabb;
const HitRecord = ray_mod.HitRecord;
const Primitive = @import("geometry.zig").Primitive;
const Rng = @import("rng.zig").Rng;

pub const BvhStats = struct {
    node_visits: u64 = 0,
    prim_tests: u64 = 0,
};

pub const BvhNode = struct {
    bbox: Aabb,
    left: u32,
    right: u32,
    prim_index: u32,
    is_leaf: bool,
};

/// Flat array-backed Bounding Volume Hierarchy using Surface Area Heuristic (SAH) binning.
pub const Bvh = struct {
    nodes: []BvhNode,
    prims: []Primitive,
    allocator: std.mem.Allocator,
    depth: u32,

    pub fn build(allocator: std.mem.Allocator, source_prims: []const Primitive) !Bvh {
        const prims = try allocator.alloc(Primitive, source_prims.len);
        @memcpy(prims, source_prims);

        if (prims.len == 0) {
            return .{
                .nodes = try allocator.alloc(BvhNode, 0),
                .prims = prims,
                .allocator = allocator,
                .depth = 0,
            };
        }

        var nodes: std.ArrayList(BvhNode) = .empty;
        errdefer nodes.deinit(allocator);
        try nodes.ensureTotalCapacity(allocator, prims.len * 2);

        const max_depth = try buildNode(&nodes, allocator, prims, 0, prims.len, 0);
        return .{
            .nodes = try nodes.toOwnedSlice(allocator),
            .prims = prims,
            .allocator = allocator,
            .depth = max_depth,
        };
    }

    pub fn deinit(self: *Bvh) void {
        self.allocator.free(self.nodes);
        self.allocator.free(self.prims);
    }

    fn buildNode(
        nodes: *std.ArrayList(BvhNode),
        allocator: std.mem.Allocator,
        prims: []Primitive,
        start: usize,
        end: usize,
        depth: u32,
    ) !u32 {
        var bbox = prims[start].boundingBox();
        var centroid_box = Aabb.fromPoints(bbox.centroid(), bbox.centroid());
        for (prims[start + 1 .. end]) |p| {
            const pb = p.boundingBox();
            bbox = Aabb.surrounding(bbox, pb);
            const c = pb.centroid();
            centroid_box.min = centroid_box.min.minComp(c);
            centroid_box.max = centroid_box.max.maxComp(c);
        }

        const count = end - start;
        const node_idx: u32 = @intCast(nodes.items.len);
        try nodes.append(allocator, .{
            .bbox = bbox,
            .left = 0,
            .right = 0,
            .prim_index = @intCast(start),
            .is_leaf = false,
        });

        if (count == 1) {
            nodes.items[node_idx].is_leaf = true;
            return depth;
        }

        const axis = centroid_box.longestAxis();
        const span = end - start;
        var mid: usize = start + span / 2;

        if (span >= 4) {
            // 12-bin SAH split on longest centroid axis
            const n_bins = 12;
            const cmin = centroid_box.min.component(axis);
            const cmax = centroid_box.max.component(axis);
            if (cmax - cmin > 1e-6) {
                var bin_count: [n_bins]usize = @splat(0);
                var bin_box: [n_bins]Aabb = @splat(Aabb.empty);
                const scale = @as(f64, @floatFromInt(n_bins)) / (cmax - cmin);

                for (prims[start..end]) |p| {
                    const b = p.boundingBox();
                    const c = b.centroid().component(axis);
                    var bi: usize = @intFromFloat((c - cmin) * scale);
                    if (bi >= n_bins) bi = n_bins - 1;
                    bin_count[bi] += 1;
                    bin_box[bi] = if (bin_count[bi] == 1) b else Aabb.surrounding(bin_box[bi], b);
                }

                var best_cost = std.math.inf(f64);
                var best_split: f64 = (cmin + cmax) * 0.5;
                var left_area: [n_bins - 1]f64 = @splat(0.0);
                var left_cnt: [n_bins - 1]usize = @splat(0);
                var cur_box = Aabb.empty;
                var cur_cnt: usize = 0;
                for (0..n_bins - 1) |i| {
                    if (bin_count[i] > 0) {
                        cur_box = if (cur_cnt == 0) bin_box[i] else Aabb.surrounding(cur_box, bin_box[i]);
                        cur_cnt += bin_count[i];
                    }
                    left_cnt[i] = cur_cnt;
                    left_area[i] = if (cur_cnt > 0) cur_box.surfaceArea() else 0.0;
                }

                cur_box = Aabb.empty;
                cur_cnt = 0;
                var i: usize = n_bins - 1;
                while (i > 0) : (i -= 1) {
                    if (bin_count[i] > 0) {
                        cur_box = if (cur_cnt == 0) bin_box[i] else Aabb.surrounding(cur_box, bin_box[i]);
                        cur_cnt += bin_count[i];
                    }
                    const lc = left_cnt[i - 1];
                    if (lc > 0 and cur_cnt > 0) {
                        const cost = @as(f64, @floatFromInt(lc)) * left_area[i - 1] +
                            @as(f64, @floatFromInt(cur_cnt)) * cur_box.surfaceArea();
                        if (cost < best_cost) {
                            best_cost = cost;
                            best_split = cmin + (@as(f64, @floatFromInt(i)) / scale);
                        }
                    }
                }

                // Partition around best_split
                var l = start;
                var r = end;
                while (l < r) {
                    const c = prims[l].boundingBox().centroid().component(axis);
                    if (c < best_split) {
                        l += 1;
                    } else {
                        r -= 1;
                        const tmp = prims[l];
                        prims[l] = prims[r];
                        prims[r] = tmp;
                    }
                }
                if (l > start and l < end) {
                    mid = l;
                }
            }
        } else {
            // Simple median sort for tiny ranges
            const Ctx = struct { axis: u2 };
            std.mem.sort(Primitive, prims[start..end], Ctx{ .axis = axis }, struct {
                fn lt(ctx: Ctx, a: Primitive, b: Primitive) bool {
                    return a.boundingBox().centroid().component(ctx.axis) <
                        b.boundingBox().centroid().component(ctx.axis);
                }
            }.lt);
        }

        const left_idx: u32 = @intCast(nodes.items.len);
        const dl = try buildNode(nodes, allocator, prims, start, mid, depth + 1);
        const right_idx: u32 = @intCast(nodes.items.len);
        const dr = try buildNode(nodes, allocator, prims, mid, end, depth + 1);

        nodes.items[node_idx].left = left_idx;
        nodes.items[node_idx].right = right_idx;
        return @max(dl, dr);
    }

    /// Iterative BVH traversal avoiding recursion overhead and recording traversal stats.
    pub fn hit(self: *const Bvh, ray: Ray, ray_t: Interval, rec: *HitRecord, rng: *Rng, stats: *BvhStats) bool {
        if (self.nodes.len == 0) return false;

        var stack: [64]u32 = undefined;
        var sp: usize = 0;
        stack[sp] = 0;
        sp += 1;

        var hit_anything = false;
        var closest = ray_t.max;
        var temp_rec = HitRecord{};

        while (sp > 0) {
            sp -= 1;
            const node = self.nodes[stack[sp]];
            stats.node_visits += 1;
            if (!node.bbox.hit(ray, Interval.init(ray_t.min, closest))) continue;

            if (node.is_leaf) {
                stats.prim_tests += 1;
                if (self.prims[node.prim_index].hit(ray, Interval.init(ray_t.min, closest), &temp_rec, rng)) {
                    hit_anything = true;
                    closest = temp_rec.t;
                    rec.* = temp_rec;
                }
            } else if (sp + 2 <= stack.len) {
                stack[sp] = node.left;
                sp += 1;
                stack[sp] = node.right;
                sp += 1;
            }
        }
        return hit_anything;
    }
};

test "bvh builds and hits closest sphere" {
    const alloc = std.testing.allocator;
    const geom = @import("geometry.zig");
    const vec3 = @import("vec3.zig");
    var prims = [_]Primitive{
        .{ .sphere = geom.Sphere.init(vec3.Vec3.init(0, 0, -10), 1.0, 0) },
        .{ .sphere = geom.Sphere.init(vec3.Vec3.init(0, 0, -4), 1.0, 1) },
        .{ .sphere = geom.Sphere.init(vec3.Vec3.init(10, 0, -5), 1.0, 2) },
        .{ .sphere = geom.Sphere.init(vec3.Vec3.init(-10, 0, -5), 1.0, 3) },
    };
    var bvh = try Bvh.build(alloc, &prims);
    defer bvh.deinit();

    var rng = Rng.init(7);
    var rec = HitRecord{};
    var stats = BvhStats{};
    const hit = bvh.hit(Ray.init(vec3.Vec3.zero, vec3.Vec3.init(0, 0, -1), 0), Interval.init(0.001, 100.0), &rec, &rng, &stats);
    try std.testing.expect(hit);
    try std.testing.expectEqual(@as(u32, 1), rec.mat_index);
    try std.testing.expectApproxEqAbs(rec.t, 3.0, 1e-9);
    try std.testing.expect(stats.node_visits > 0);
}
