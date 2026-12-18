const std = @import("std");
const vec3 = @import("vec3.zig");
const Vec3 = vec3.Vec3;
const Point3 = vec3.Point3;
const Color = vec3.Color;
const Rng = @import("rng.zig").Rng;

/// Gradient Perlin noise with turbulence for procedural marble & organic surfaces.
pub const Perlin = struct {
    const point_count = 256;
    ranvec: [point_count]Vec3,
    perm_x: [point_count]u8,
    perm_y: [point_count]u8,
    perm_z: [point_count]u8,

    pub fn init(seed: u64) Perlin {
        var rng = Rng.init(seed);
        var p: Perlin = undefined;
        for (&p.ranvec) |*v| {
            v.* = Vec3.init(rng.range(-1.0, 1.0), rng.range(-1.0, 1.0), rng.range(-1.0, 1.0)).normalize();
        }
        permute(&p.perm_x, &rng);
        permute(&p.perm_y, &rng);
        permute(&p.perm_z, &rng);
        return p;
    }

    fn permute(arr: *[point_count]u8, rng: *Rng) void {
        for (arr, 0..) |*slot, i| slot.* = @intCast(i);
        var i: usize = point_count - 1;
        while (i > 0) : (i -= 1) {
            const target = rng.intRange(0, i + 1);
            const tmp = arr[i];
            arr[i] = arr[target];
            arr[target] = tmp;
        }
    }

    pub fn noise(self: *const Perlin, p: Point3) f64 {
        const u = p.x - @floor(p.x);
        const v = p.y - @floor(p.y);
        const w = p.z - @floor(p.z);
        const i: i64 = @intFromFloat(@floor(p.x));
        const j: i64 = @intFromFloat(@floor(p.y));
        const k: i64 = @intFromFloat(@floor(p.z));

        var c: [2][2][2]Vec3 = undefined;
        for (0..2) |di| {
            for (0..2) |dj| {
                for (0..2) |dk| {
                    const ix: usize = @intCast(@mod(i + @as(i64, @intCast(di)), 256));
                    const jy: usize = @intCast(@mod(j + @as(i64, @intCast(dj)), 256));
                    const kz: usize = @intCast(@mod(k + @as(i64, @intCast(dk)), 256));
                    c[di][dj][dk] = self.ranvec[self.perm_x[ix] ^ self.perm_y[jy] ^ self.perm_z[kz]];
                }
            }
        }

        const uu = u * u * (3.0 - 2.0 * u);
        const vv = v * v * (3.0 - 2.0 * v);
        const ww = w * w * (3.0 - 2.0 * w);
        var accum: f64 = 0.0;
        for (0..2) |di| {
            for (0..2) |dj| {
                for (0..2) |dk| {
                    const fi: f64 = @floatFromInt(di);
                    const fj: f64 = @floatFromInt(dj);
                    const fk: f64 = @floatFromInt(dk);
                    const weight_v = Vec3.init(u - fi, v - fj, w - fk);
                    accum += (fi * uu + (1.0 - fi) * (1.0 - uu)) *
                        (fj * vv + (1.0 - fj) * (1.0 - vv)) *
                        (fk * ww + (1.0 - fk) * (1.0 - ww)) *
                        c[di][dj][dk].dot(weight_v);
                }
            }
        }
        return accum;
    }

    pub fn turb(self: *const Perlin, p: Point3, depth: usize) f64 {
        var accum: f64 = 0.0;
        var temp_p = p;
        var weight: f64 = 1.0;
        for (0..depth) |_| {
            accum += weight * self.noise(temp_p);
            weight *= 0.5;
            temp_p = temp_p.scale(2.0);
        }
        return @abs(accum);
    }
};

pub const Texture = union(enum) {
    solid: Color,
    checker: struct {
        even: Color,
        odd: Color,
        inv_scale: f64,
    },
    marble: struct {
        base: Color,
        vein: Color,
        scale: f64,
    },
    gradient_uv: struct {
        a: Color,
        b: Color,
    },

    pub fn value(self: Texture, u: f64, v: f64, p: Point3, perlin: *const Perlin) Color {
        return switch (self) {
            .solid => |c| c,
            .checker => |ch| {
                const xi: i64 = @intFromFloat(@floor(ch.inv_scale * p.x));
                const yi: i64 = @intFromFloat(@floor(ch.inv_scale * p.y));
                const zi: i64 = @intFromFloat(@floor(ch.inv_scale * p.z));
                const is_even = @mod(xi + yi + zi, 2) == 0;
                return if (is_even) ch.even else ch.odd;
            },
            .marble => |m| {
                const t = 0.5 * (1.0 + @sin(m.scale * p.z + 8.0 * perlin.turb(p.scale(m.scale * 0.45), 6)));
                return Color.lerp(m.base, m.vein, t);
            },
            .gradient_uv => |g| Color.lerp(g.a, g.b, std.math.clamp(u * 0.35 + v * 0.65, 0.0, 1.0)),
        };
    }
};

test "perlin and checker texture" {
    const perlin = Perlin.init(1337);
    const n = perlin.noise(Vec3.init(1.2, 3.4, 5.6));
    try std.testing.expect(n >= -1.5 and n <= 1.5);
    const t = Texture{ .checker = .{
        .even = Color.splat(1.0),
        .odd = Color.zero,
        .inv_scale = 1.0,
    } };
    try std.testing.expectEqual(@as(f64, 1.0), t.value(0, 0, Vec3.init(0.2, 0.2, 0.2), &perlin).x);
    try std.testing.expectEqual(@as(f64, 0.0), t.value(0, 0, Vec3.init(1.2, 0.2, 0.2), &perlin).x);
}
