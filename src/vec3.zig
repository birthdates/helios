const std = @import("std");

pub const Vec3 = struct {
    x: f64,
    y: f64,
    z: f64,

    pub const zero = Vec3{ .x = 0.0, .y = 0.0, .z = 0.0 };
    pub const one = Vec3{ .x = 1.0, .y = 1.0, .z = 1.0 };

    pub inline fn init(x: f64, y: f64, z: f64) Vec3 {
        return .{ .x = x, .y = y, .z = z };
    }

    pub inline fn splat(v: f64) Vec3 {
        return .{ .x = v, .y = v, .z = v };
    }

    pub inline fn add(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x + b.x, .y = a.y + b.y, .z = a.z + b.z };
    }

    pub inline fn sub(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x - b.x, .y = a.y - b.y, .z = a.z - b.z };
    }

    pub inline fn mul(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x * b.x, .y = a.y * b.y, .z = a.z * b.z };
    }

    pub inline fn scale(a: Vec3, s: f64) Vec3 {
        return .{ .x = a.x * s, .y = a.y * s, .z = a.z * s };
    }

    pub inline fn divScalar(a: Vec3, s: f64) Vec3 {
        return a.scale(1.0 / s);
    }

    pub inline fn negate(a: Vec3) Vec3 {
        return .{ .x = -a.x, .y = -a.y, .z = -a.z };
    }

    pub inline fn dot(a: Vec3, b: Vec3) f64 {
        return a.x * b.x + a.y * b.y + a.z * b.z;
    }

    pub inline fn cross(a: Vec3, b: Vec3) Vec3 {
        return .{
            .x = a.y * b.z - a.z * b.y,
            .y = a.z * b.x - a.x * b.z,
            .z = a.x * b.y - a.y * b.x,
        };
    }

    pub inline fn lengthSquared(a: Vec3) f64 {
        return a.dot(a);
    }

    pub inline fn length(a: Vec3) f64 {
        return @sqrt(a.lengthSquared());
    }

    pub inline fn normalize(a: Vec3) Vec3 {
        const len = a.length();
        if (len <= 1e-12) return Vec3.zero;
        return a.divScalar(len);
    }

    pub inline fn nearZero(a: Vec3) bool {
        const eps = 1e-8;
        return (@abs(a.x) < eps) and (@abs(a.y) < eps) and (@abs(a.z) < eps);
    }

    pub inline fn reflect(v: Vec3, n: Vec3) Vec3 {
        return v.sub(n.scale(2.0 * v.dot(n)));
    }

    pub inline fn refract(uv: Vec3, n: Vec3, etai_over_etat: f64) Vec3 {
        const cos_theta = @min(uv.negate().dot(n), 1.0);
        const r_out_perp = uv.add(n.scale(cos_theta)).scale(etai_over_etat);
        const r_out_parallel = n.scale(-@sqrt(@abs(1.0 - r_out_perp.lengthSquared())));
        return r_out_perp.add(r_out_parallel);
    }

    pub inline fn component(a: Vec3, axis: u2) f64 {
        return switch (axis) {
            0 => a.x,
            1 => a.y,
            2 => a.z,
            else => unreachable,
        };
    }

    pub inline fn minComp(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = @min(a.x, b.x), .y = @min(a.y, b.y), .z = @min(a.z, b.z) };
    }

    pub inline fn maxComp(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = @max(a.x, b.x), .y = @max(a.y, b.y), .z = @max(a.z, b.z) };
    }

    pub inline fn clamp(a: Vec3, lo: f64, hi: f64) Vec3 {
        return .{
            .x = std.math.clamp(a.x, lo, hi),
            .y = std.math.clamp(a.y, lo, hi),
            .z = std.math.clamp(a.z, lo, hi),
        };
    }

    pub inline fn lerp(a: Vec3, b: Vec3, t: f64) Vec3 {
        return a.scale(1.0 - t).add(b.scale(t));
    }

    pub inline fn isFinite(a: Vec3) bool {
        return std.math.isFinite(a.x) and std.math.isFinite(a.y) and std.math.isFinite(a.z);
    }

    pub inline fn maxElement(a: Vec3) f64 {
        return @max(a.x, @max(a.y, a.z));
    }

    pub inline fn clampLuminance(c: Vec3, max_lum: f64) Vec3 {
        const m = c.maxElement();
        if (m <= max_lum or m <= 1e-12) return c;
        return c.scale(max_lum / m);
    }
};

pub const Color = Vec3;
pub const Point3 = Vec3;

/// ACES Filmic tone-mapping approximation (Narkowicz 2015).
pub inline fn acesFilm(c: Color) Color {
    const a = 2.51;
    const b = 0.03;
    const cc = 2.43;
    const d = 0.59;
    const e = 0.14;
    return .{
        .x = std.math.clamp((c.x * (a * c.x + b)) / (c.x * (cc * c.x + d) + e), 0.0, 1.0),
        .y = std.math.clamp((c.y * (a * c.y + b)) / (c.y * (cc * c.y + d) + e), 0.0, 1.0),
        .z = std.math.clamp((c.z * (a * c.z + b)) / (c.z * (cc * c.z + d) + e), 0.0, 1.0),
    };
}

pub inline fn linearToSrgb(v: f64) f64 {
    const c = std.math.clamp(v, 0.0, 1.0);
    if (c <= 0.0031308) return c * 12.92;
    return 1.055 * std.math.pow(f64, c, 1.0 / 2.4) - 0.055;
}

pub inline fn colorToRgb8(c: Color) [3]u8 {
    return .{
        @intFromFloat(std.math.clamp(linearToSrgb(c.x) * 255.0 + 0.5, 0.0, 255.0)),
        @intFromFloat(std.math.clamp(linearToSrgb(c.y) * 255.0 + 0.5, 0.0, 255.0)),
        @intFromFloat(std.math.clamp(linearToSrgb(c.z) * 255.0 + 0.5, 0.0, 255.0)),
    };
}

test "vec3 basic operations" {
    const a = Vec3.init(1.0, 2.0, 3.0);
    const b = Vec3.init(4.0, -5.0, 6.0);
    try std.testing.expectApproxEqAbs(a.dot(b), 12.0, 1e-9);
    const c = a.cross(b);
    try std.testing.expectApproxEqAbs(c.dot(a), 0.0, 1e-9);
    try std.testing.expectApproxEqAbs(c.dot(b), 0.0, 1e-9);
    try std.testing.expectApproxEqAbs(Vec3.init(3.0, 4.0, 0.0).length(), 5.0, 1e-9);
    try std.testing.expectApproxEqAbs(Vec3.init(3.0, 4.0, 0.0).normalize().length(), 1.0, 1e-9);
}

test "vec3 reflect and refract" {
    const n = Vec3.init(0.0, 1.0, 0.0);
    const v = Vec3.init(1.0, -1.0, 0.0).normalize();
    const r = Vec3.reflect(v, n);
    try std.testing.expectApproxEqAbs(r.x, v.x, 1e-9);
    try std.testing.expectApproxEqAbs(r.y, -v.y, 1e-9);

    const t = Vec3.refract(v, n, 1.0 / 1.5);
    try std.testing.expectApproxEqAbs(t.length(), 1.0, 1e-9);
    try std.testing.expect(t.y < 0.0);
}

test "aces film and srgb conversion" {
    const mapped = acesFilm(Color.init(10.0, 1.0, 0.0));
    try std.testing.expect(mapped.x > mapped.y and mapped.y > mapped.z);
    try std.testing.expect(mapped.x <= 1.0 and mapped.z >= 0.0);
    const rgb = colorToRgb8(Color.init(0.0, 0.5, 1.0));
    try std.testing.expectEqual(@as(u8, 0), rgb[0]);
    try std.testing.expect(rgb[1] > 170 and rgb[1] < 200);
    try std.testing.expectEqual(@as(u8, 255), rgb[2]);
}
