const std = @import("std");
const vec3 = @import("vec3.zig");
const Vec3 = vec3.Vec3;
const Point3 = vec3.Point3;
const Ray = @import("ray.zig").Ray;
const Rng = @import("rng.zig").Rng;

pub const CameraConfig = struct {
    look_from: Point3 = Vec3.init(0, 2.2, 8.2),
    look_at: Point3 = Vec3.init(0, 1.0, 0),
    vup: Vec3 = Vec3.init(0, 1, 0),
    vfov_deg: f64 = 35.0,
    aperture: f64 = 0.06,
    focus_dist: f64 = 8.2,
    shutter_open: f64 = 0.0,
    shutter_close: f64 = 1.0,
};

pub const Camera = struct {
    origin: Point3,
    lower_left_corner: Point3,
    horizontal: Vec3,
    vertical: Vec3,
    u: Vec3,
    v: Vec3,
    w: Vec3,
    lens_radius: f64,
    shutter_open: f64,
    shutter_close: f64,

    pub fn init(cfg: CameraConfig, aspect_ratio: f64) Camera {
        const theta = std.math.degreesToRadians(std.math.clamp(cfg.vfov_deg, 5.0, 120.0));
        const h = @tan(theta * 0.5);
        const viewport_height = 2.0 * h;
        const viewport_width = aspect_ratio * viewport_height;

        const focus = @max(0.1, cfg.focus_dist);
        const w = cfg.look_from.sub(cfg.look_at).normalize();
        const u = cfg.vup.cross(w).normalize();
        const v = w.cross(u);

        const horizontal = u.scale(focus * viewport_width);
        const vertical = v.scale(focus * viewport_height);
        const lower_left_corner = cfg.look_from
            .sub(horizontal.scale(0.5))
            .sub(vertical.scale(0.5))
            .sub(w.scale(focus));

        return .{
            .origin = cfg.look_from,
            .lower_left_corner = lower_left_corner,
            .horizontal = horizontal,
            .vertical = vertical,
            .u = u,
            .v = v,
            .w = w,
            .lens_radius = @max(0.0, cfg.aperture) * 0.5,
            .shutter_open = cfg.shutter_open,
            .shutter_close = cfg.shutter_close,
        };
    }

    pub fn getRay(self: Camera, s: f64, t: f64, rng: *Rng) Ray {
        const rd = if (self.lens_radius > 0.0) rng.inUnitDisk().scale(self.lens_radius) else Vec3.zero;
        const offset = self.u.scale(rd.x).add(self.v.scale(rd.y));
        const ray_origin = self.origin.add(offset);
        const target = self.lower_left_corner
            .add(self.horizontal.scale(s))
            .add(self.vertical.scale(t));
        const ray_time = if (self.shutter_close > self.shutter_open)
            rng.range(self.shutter_open, self.shutter_close)
        else
            self.shutter_open;
        return Ray.init(ray_origin, target.sub(ray_origin).normalize(), ray_time);
    }
};

test "camera center ray points toward look_at" {
    const cam = Camera.init(.{
        .look_from = Vec3.init(0, 0, 5),
        .look_at = Vec3.init(0, 0, 0),
        .aperture = 0.0,
        .focus_dist = 5.0,
    }, 16.0 / 9.0);
    var rng = Rng.init(1);
    const r = cam.getRay(0.5, 0.5, &rng);
    try std.testing.expectApproxEqAbs(r.dir.x, 0.0, 1e-9);
    try std.testing.expectApproxEqAbs(r.dir.y, 0.0, 1e-9);
    try std.testing.expectApproxEqAbs(r.dir.z, -1.0, 1e-9);
}
