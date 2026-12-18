const std = @import("std");
const vec3 = @import("vec3.zig");
const Vec3 = vec3.Vec3;
const Point3 = vec3.Point3;

pub const Ray = struct {
    origin: Point3,
    dir: Vec3,
    time: f64 = 0.0,

    pub inline fn init(origin: Point3, dir: Vec3, time: f64) Ray {
        return .{ .origin = origin, .dir = dir, .time = time };
    }

    pub inline fn at(self: Ray, t: f64) Point3 {
        return self.origin.add(self.dir.scale(t));
    }
};

pub const Interval = struct {
    min: f64,
    max: f64,

    pub const empty = Interval{ .min = std.math.inf(f64), .max = -std.math.inf(f64) };
    pub const universe = Interval{ .min = -std.math.inf(f64), .max = std.math.inf(f64) };

    pub inline fn init(min: f64, max: f64) Interval {
        return .{ .min = min, .max = max };
    }

    pub inline fn size(self: Interval) f64 {
        return self.max - self.min;
    }

    pub inline fn contains(self: Interval, x: f64) bool {
        return self.min <= x and x <= self.max;
    }

    pub inline fn surrounds(self: Interval, x: f64) bool {
        return self.min < x and x < self.max;
    }

    pub inline fn expand(self: Interval, delta: f64) Interval {
        const pad = delta * 0.5;
        return .{ .min = self.min - pad, .max = self.max + pad };
    }
};

pub const Aabb = struct {
    min: Vec3,
    max: Vec3,

    pub const empty = Aabb{
        .min = Vec3.splat(std.math.inf(f64)),
        .max = Vec3.splat(-std.math.inf(f64)),
    };

    pub fn fromPoints(a: Point3, b: Point3) Aabb {
        var box = Aabb{
            .min = a.minComp(b),
            .max = a.maxComp(b),
        };
        box.padToMinimums();
        return box;
    }

    pub fn surrounding(a: Aabb, b: Aabb) Aabb {
        return .{
            .min = a.min.minComp(b.min),
            .max = a.max.maxComp(b.max),
        };
    }

    pub fn padToMinimums(self: *Aabb) void {
        const delta = 0.0001;
        if (self.max.x - self.min.x < delta) {
            self.min.x -= delta * 0.5;
            self.max.x += delta * 0.5;
        }
        if (self.max.y - self.min.y < delta) {
            self.min.y -= delta * 0.5;
            self.max.y += delta * 0.5;
        }
        if (self.max.z - self.min.z < delta) {
            self.min.z -= delta * 0.5;
            self.max.z += delta * 0.5;
        }
    }

    pub fn longestAxis(self: Aabb) u2 {
        const dx = self.max.x - self.min.x;
        const dy = self.max.y - self.min.y;
        const dz = self.max.z - self.min.z;
        if (dx > dy) return if (dx > dz) 0 else 2;
        return if (dy > dz) 1 else 2;
    }

    pub fn surfaceArea(self: Aabb) f64 {
        const d = self.max.sub(self.min);
        if (d.x < 0 or d.y < 0 or d.z < 0) return 0.0;
        return 2.0 * (d.x * d.y + d.y * d.z + d.z * d.x);
    }

    pub fn centroid(self: Aabb) Vec3 {
        return self.min.add(self.max).scale(0.5);
    }

    /// Slab intersection test.
    pub inline fn hit(self: Aabb, ray: Ray, t_bounds: Interval) bool {
        var t_min = t_bounds.min;
        var t_max = t_bounds.max;

        inline for (0..3) |axis_usize| {
            const axis: u2 = @intCast(axis_usize);
            const inv_d = 1.0 / ray.dir.component(axis);
            var t0 = (self.min.component(axis) - ray.origin.component(axis)) * inv_d;
            var t1 = (self.max.component(axis) - ray.origin.component(axis)) * inv_d;
            if (inv_d < 0.0) {
                const tmp = t0;
                t0 = t1;
                t1 = tmp;
            }
            if (t0 > t_min) t_min = t0;
            if (t1 < t_max) t_max = t1;
            if (t_max <= t_min) return false;
        }
        return true;
    }
};

pub const HitRecord = struct {
    p: Point3 = Point3.zero,
    normal: Vec3 = Vec3.init(0, 1, 0),
    t: f64 = 0.0,
    u: f64 = 0.0,
    v: f64 = 0.0,
    front_face: bool = true,
    mat_index: u32 = 0,

    pub inline fn setFaceNormal(self: *HitRecord, ray: Ray, outward_normal: Vec3) void {
        self.front_face = ray.dir.dot(outward_normal) < 0.0;
        self.normal = if (self.front_face) outward_normal else outward_normal.negate();
    }
};

test "aabb hit and surface area" {
    const box = Aabb.fromPoints(Vec3.init(-1, -1, -1), Vec3.init(1, 1, 1));
    try std.testing.expectApproxEqAbs(box.surfaceArea(), 24.0, 1e-6);

    const hit_ray = Ray.init(Vec3.init(0, 0, -5), Vec3.init(0, 0, 1), 0.0);
    try std.testing.expect(box.hit(hit_ray, Interval.init(0.001, 100.0)));

    const miss_ray = Ray.init(Vec3.init(5, 5, -5), Vec3.init(0, 0, 1), 0.0);
    try std.testing.expect(!box.hit(miss_ray, Interval.init(0.001, 100.0)));
}
