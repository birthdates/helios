const std = @import("std");
const vec3 = @import("vec3.zig");
const Vec3 = vec3.Vec3;
const Point3 = vec3.Point3;
const ray_mod = @import("ray.zig");
const Ray = ray_mod.Ray;
const Interval = ray_mod.Interval;
const Aabb = ray_mod.Aabb;
const HitRecord = ray_mod.HitRecord;
const Rng = @import("rng.zig").Rng;

pub const Sphere = struct {
    center: Point3,
    radius: f64,
    mat_index: u32,
    is_moving: bool = false,
    center_vec: Vec3 = Vec3.zero,
    bbox: Aabb,

    pub fn init(center: Point3, radius: f64, mat_index: u32) Sphere {
        const r_abs = @abs(radius);
        const rvec = Vec3.splat(r_abs);
        return .{
            .center = center,
            .radius = radius,
            .mat_index = mat_index,
            .bbox = Aabb.fromPoints(center.sub(rvec), center.add(rvec)),
        };
    }

    pub fn initMoving(center0: Point3, center1: Point3, radius: f64, mat_index: u32) Sphere {
        const r_abs = @abs(radius);
        const rvec = Vec3.splat(r_abs);
        const b0 = Aabb.fromPoints(center0.sub(rvec), center0.add(rvec));
        const b1 = Aabb.fromPoints(center1.sub(rvec), center1.add(rvec));
        return .{
            .center = center0,
            .radius = radius,
            .mat_index = mat_index,
            .is_moving = true,
            .center_vec = center1.sub(center0),
            .bbox = Aabb.surrounding(b0, b1),
        };
    }

    pub inline fn centerAt(self: Sphere, time: f64) Point3 {
        if (!self.is_moving) return self.center;
        return self.center.add(self.center_vec.scale(time));
    }

    pub fn hit(self: Sphere, ray: Ray, ray_t: Interval, rec: *HitRecord) bool {
        const c = self.centerAt(ray.time);
        const oc = c.sub(ray.origin);
        const a = ray.dir.lengthSquared();
        const h = ray.dir.dot(oc);
        const c_term = oc.lengthSquared() - self.radius * self.radius;
        const discriminant = h * h - a * c_term;
        if (discriminant < 0.0) return false;

        const sqrtd = @sqrt(discriminant);
        var root = (h - sqrtd) / a;
        if (!ray_t.surrounds(root)) {
            root = (h + sqrtd) / a;
            if (!ray_t.surrounds(root)) return false;
        }

        rec.t = root;
        rec.p = ray.at(root);
        const outward_normal = rec.p.sub(c).divScalar(self.radius);
        rec.setFaceNormal(ray, outward_normal);
        const uv = sphereUv(outward_normal);
        rec.u = uv[0];
        rec.v = uv[1];
        rec.mat_index = self.mat_index;
        return true;
    }
};

fn sphereUv(p: Vec3) [2]f64 {
    const theta = std.math.acos(std.math.clamp(-p.y, -1.0, 1.0));
    const phi = std.math.atan2(-p.z, p.x) + std.math.pi;
    return .{ phi / (2.0 * std.math.pi), theta / std.math.pi };
}

pub const Quad = struct {
    q: Point3,
    u: Vec3,
    v: Vec3,
    w: Vec3,
    normal: Vec3,
    d: f64,
    mat_index: u32,
    bbox: Aabb,

    pub fn init(q: Point3, u: Vec3, v: Vec3, mat_index: u32) Quad {
        const n = u.cross(v);
        const normal = n.normalize();
        const d = normal.dot(q);
        const denom = n.dot(n);
        const w = if (denom > 1e-12) n.divScalar(denom) else Vec3.zero;
        const b1 = Aabb.fromPoints(q, q.add(u).add(v));
        const b2 = Aabb.fromPoints(q.add(u), q.add(v));
        return .{
            .q = q,
            .u = u,
            .v = v,
            .w = w,
            .normal = normal,
            .d = d,
            .mat_index = mat_index,
            .bbox = Aabb.surrounding(b1, b2),
        };
    }

    pub fn hit(self: Quad, ray: Ray, ray_t: Interval, rec: *HitRecord) bool {
        const denom = self.normal.dot(ray.dir);
        if (@abs(denom) < 1e-8) return false;

        const t = (self.d - self.normal.dot(ray.origin)) / denom;
        if (!ray_t.contains(t)) return false;

        const intersection = ray.at(t);
        const planar = intersection.sub(self.q);
        const alpha = self.w.dot(planar.cross(self.v));
        const beta = self.w.dot(self.u.cross(planar));
        if (alpha < 0.0 or alpha > 1.0 or beta < 0.0 or beta > 1.0) return false;

        rec.t = t;
        rec.p = intersection;
        rec.u = alpha;
        rec.v = beta;
        rec.mat_index = self.mat_index;
        rec.setFaceNormal(ray, self.normal);
        return true;
    }
};

pub const Triangle = struct {
    v0: Point3,
    e1: Vec3,
    e2: Vec3,
    normal: Vec3,
    mat_index: u32,
    bbox: Aabb,

    pub fn init(v0: Point3, v1: Point3, v2: Point3, mat_index: u32) Triangle {
        const e1 = v1.sub(v0);
        const e2 = v2.sub(v0);
        const normal = e1.cross(e2).normalize();
        const b0 = Aabb.fromPoints(v0, v1);
        const b1 = Aabb.fromPoints(v2, v2);
        return .{
            .v0 = v0,
            .e1 = e1,
            .e2 = e2,
            .normal = normal,
            .mat_index = mat_index,
            .bbox = Aabb.surrounding(b0, b1),
        };
    }

    /// Möller–Trumbore ray-triangle intersection.
    pub fn hit(self: Triangle, ray: Ray, ray_t: Interval, rec: *HitRecord) bool {
        const h = ray.dir.cross(self.e2);
        const a = self.e1.dot(h);
        if (@abs(a) < 1e-8) return false;
        const f = 1.0 / a;
        const s = ray.origin.sub(self.v0);
        const u = f * s.dot(h);
        if (u < 0.0 or u > 1.0) return false;
        const q = s.cross(self.e1);
        const v = f * ray.dir.dot(q);
        if (v < 0.0 or u + v > 1.0) return false;
        const t = f * self.e2.dot(q);
        if (!ray_t.contains(t)) return false;

        rec.t = t;
        rec.p = ray.at(t);
        rec.u = u;
        rec.v = v;
        rec.mat_index = self.mat_index;
        rec.setFaceNormal(ray, self.normal);
        return true;
    }
};

pub const ConstantMediumBox = struct {
    min: Point3,
    max: Point3,
    neg_inv_density: f64,
    mat_index: u32,
    bbox: Aabb,

    pub fn init(min: Point3, max: Point3, density: f64, mat_index: u32) ConstantMediumBox {
        return .{
            .min = min,
            .max = max,
            .neg_inv_density = -1.0 / @max(density, 1e-6),
            .mat_index = mat_index,
            .bbox = Aabb.fromPoints(min, max),
        };
    }

    pub fn hit(self: ConstantMediumBox, ray: Ray, ray_t: Interval, rec: *HitRecord, rng: *Rng) bool {
        var t0: f64 = -std.math.inf(f64);
        var t1: f64 = std.math.inf(f64);
        inline for (0..3) |axis_u| {
            const axis: u2 = @intCast(axis_u);
            const inv_d = 1.0 / ray.dir.component(axis);
            var a = (self.min.component(axis) - ray.origin.component(axis)) * inv_d;
            var b = (self.max.component(axis) - ray.origin.component(axis)) * inv_d;
            if (inv_d < 0.0) {
                const tmp = a;
                a = b;
                b = tmp;
            }
            if (a > t0) t0 = a;
            if (b < t1) t1 = b;
            if (t1 <= t0) return false;
        }

        if (t0 < ray_t.min) t0 = ray_t.min;
        if (t1 > ray_t.max) t1 = ray_t.max;
        if (t0 >= t1) return false;
        if (t0 < 0.0) t0 = 0.0;

        const ray_length = ray.dir.length();
        const distance_inside = (t1 - t0) * ray_length;
        const hit_distance = self.neg_inv_density * @log(@max(rng.float(), 1e-12));
        if (hit_distance > distance_inside) return false;

        rec.t = t0 + hit_distance / ray_length;
        rec.p = ray.at(rec.t);
        rec.normal = Vec3.init(1, 0, 0);
        rec.front_face = true;
        rec.mat_index = self.mat_index;
        return true;
    }
};

pub const Primitive = union(enum) {
    sphere: Sphere,
    quad: Quad,
    triangle: Triangle,
    volume_box: ConstantMediumBox,

    pub fn boundingBox(self: Primitive) Aabb {
        return switch (self) {
            .sphere => |s| s.bbox,
            .quad => |q| q.bbox,
            .triangle => |t| t.bbox,
            .volume_box => |v| v.bbox,
        };
    }

    pub fn hit(self: Primitive, ray: Ray, ray_t: Interval, rec: *HitRecord, rng: *Rng) bool {
        return switch (self) {
            .sphere => |s| s.hit(ray, ray_t, rec),
            .quad => |q| q.hit(ray, ray_t, rec),
            .triangle => |t| t.hit(ray, ray_t, rec),
            .volume_box => |v| v.hit(ray, ray_t, rec, rng),
        };
    }
};

/// Helper: append 6 quads forming an axis-aligned box rotated by `angle_deg` around Y and translated by `offset`.
pub fn appendBox(
    list: *std.ArrayList(Primitive),
    allocator: std.mem.Allocator,
    a: Point3,
    b: Point3,
    mat_index: u32,
    rotate_y_deg: f64,
    offset: Vec3,
) !void {
    const mn = a.minComp(b);
    const mx = a.maxComp(b);
    const dx = Vec3.init(mx.x - mn.x, 0, 0);
    const dy = Vec3.init(0, mx.y - mn.y, 0);
    const dz = Vec3.init(0, 0, mx.z - mn.z);

    const rad = std.math.degreesToRadians(rotate_y_deg);
    const cos_t = @cos(rad);
    const sin_t = @sin(rad);

    const rotPt = struct {
        fn f(p: Point3, c: f64, s: f64, off: Vec3) Point3 {
            return Vec3.init(c * p.x + s * p.z, p.y, -s * p.x + c * p.z).add(off);
        }
    }.f;
    const rotVec = struct {
        fn f(v: Vec3, c: f64, s: f64) Vec3 {
            return Vec3.init(c * v.x + s * v.z, v.y, -s * v.x + c * v.z);
        }
    }.f;

    const faces = [_][3]Vec3{
        .{ Vec3.init(mn.x, mn.y, mx.z), dx, dy }, // front
        .{ Vec3.init(mx.x, mn.y, mx.z), dz.negate(), dy }, // right
        .{ Vec3.init(mx.x, mn.y, mn.z), dx.negate(), dy }, // back
        .{ Vec3.init(mn.x, mn.y, mn.z), dz, dy }, // left
        .{ Vec3.init(mn.x, mx.y, mx.z), dx, dz.negate() }, // top
        .{ Vec3.init(mn.x, mn.y, mn.z), dx, dz }, // bottom
    };

    for (faces) |face| {
        const q = rotPt(face[0], cos_t, sin_t, offset);
        const u = rotVec(face[1], cos_t, sin_t);
        const v = rotVec(face[2], cos_t, sin_t);
        try list.append(allocator, .{ .quad = Quad.init(q, u, v, mat_index) });
    }
}

test "sphere, quad, and triangle hits" {
    const s = Sphere.init(Vec3.init(0, 0, -5), 1.0, 0);
    var rec = HitRecord{};
    try std.testing.expect(s.hit(Ray.init(Vec3.zero, Vec3.init(0, 0, -1), 0), Interval.init(0.001, 100), &rec));
    try std.testing.expectApproxEqAbs(rec.t, 4.0, 1e-9);

    const q = Quad.init(Vec3.init(-1, -1, -3), Vec3.init(2, 0, 0), Vec3.init(0, 2, 0), 1);
    try std.testing.expect(q.hit(Ray.init(Vec3.zero, Vec3.init(0, 0, -1), 0), Interval.init(0.001, 100), &rec));
    try std.testing.expectApproxEqAbs(rec.t, 3.0, 1e-9);

    const tri = Triangle.init(Vec3.init(-1, -1, -2), Vec3.init(1, -1, -2), Vec3.init(0, 1, -2), 2);
    try std.testing.expect(tri.hit(Ray.init(Vec3.zero, Vec3.init(0, 0, -1), 0), Interval.init(0.001, 100), &rec));
    try std.testing.expectApproxEqAbs(rec.t, 2.0, 1e-9);
}
