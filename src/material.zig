const std = @import("std");
const vec3 = @import("vec3.zig");
const Vec3 = vec3.Vec3;
const Color = vec3.Color;
const ray_mod = @import("ray.zig");
const Ray = ray_mod.Ray;
const HitRecord = ray_mod.HitRecord;
const Rng = @import("rng.zig").Rng;
const tex_mod = @import("texture.zig");
const Texture = tex_mod.Texture;
const Perlin = tex_mod.Perlin;

pub const ScatterResult = struct {
    attenuation: Color,
    scattered: Ray,
};

pub const Material = union(enum) {
    lambertian: struct {
        texture: Texture,
    },
    metal: struct {
        albedo: Color,
        fuzz: f64,
    },
    dielectric: struct {
        ior: f64,
        tint: Color = Color.one,
    },
    diffuse_light: struct {
        emit: Color,
    },
    isotropic: struct {
        albedo: Color,
    },

    pub fn emitted(self: Material) Color {
        return switch (self) {
            .diffuse_light => |l| l.emit,
            else => Color.zero,
        };
    }

    pub fn scatter(self: Material, r_in: Ray, rec: HitRecord, rng: *Rng, perlin: *const Perlin) ?ScatterResult {
        return switch (self) {
            .lambertian => |lam| {
                var scatter_dir = rec.normal.add(rng.unitVector());
                if (scatter_dir.nearZero()) scatter_dir = rec.normal;
                const albedo = lam.texture.value(rec.u, rec.v, rec.p, perlin);
                return .{
                    .attenuation = albedo,
                    .scattered = Ray.init(rec.p, scatter_dir.normalize(), r_in.time),
                };
            },
            .metal => |m| {
                const unit_dir = r_in.dir.normalize();
                const reflected = Vec3.reflect(unit_dir, rec.normal).normalize();
                const fuzzed = reflected.add(rng.inUnitSphere().scale(std.math.clamp(m.fuzz, 0.0, 1.0)));
                if (fuzzed.dot(rec.normal) <= 0.0) return null;
                return .{
                    .attenuation = m.albedo,
                    .scattered = Ray.init(rec.p, fuzzed.normalize(), r_in.time),
                };
            },
            .dielectric => |d| {
                const ri = if (rec.front_face) (1.0 / d.ior) else d.ior;
                const unit_dir = r_in.dir.normalize();
                const cos_theta = @min(unit_dir.negate().dot(rec.normal), 1.0);
                const sin_theta = @sqrt(@max(0.0, 1.0 - cos_theta * cos_theta));
                const cannot_refract = ri * sin_theta > 1.0;

                const dir = if (cannot_refract or reflectance(cos_theta, ri) > rng.float())
                    Vec3.reflect(unit_dir, rec.normal)
                else
                    Vec3.refract(unit_dir, rec.normal, ri);

                return .{
                    .attenuation = d.tint,
                    .scattered = Ray.init(rec.p, dir.normalize(), r_in.time),
                };
            },
            .diffuse_light => null,
            .isotropic => |iso| .{
                .attenuation = iso.albedo,
                .scattered = Ray.init(rec.p, rng.unitVector(), r_in.time),
            },
        };
    }
};

/// Schlick's approximation for Fresnel reflectance.
pub inline fn reflectance(cosine: f64, refraction_index: f64) f64 {
    var r0 = (1.0 - refraction_index) / (1.0 + refraction_index);
    r0 = r0 * r0;
    return r0 + (1.0 - r0) * std.math.pow(f64, 1.0 - cosine, 5.0);
}

test "material emission and dielectric scatter" {
    const perlin = Perlin.init(1);
    var rng = Rng.init(99);
    const light = Material{ .diffuse_light = .{ .emit = Color.init(5, 4, 3) } };
    try std.testing.expectEqual(@as(f64, 5.0), light.emitted().x);

    const glass = Material{ .dielectric = .{ .ior = 1.5 } };
    const r_in = Ray.init(Vec3.init(0, 2, -1), Vec3.init(0, -1, 1).normalize(), 0.0);
    var rec = HitRecord{ .p = Vec3.zero, .t = 1.0 };
    rec.setFaceNormal(r_in, Vec3.init(0, 1, 0));
    const res = glass.scatter(r_in, rec, &rng, &perlin);
    try std.testing.expect(res != null);
    try std.testing.expectApproxEqAbs(res.?.scattered.dir.length(), 1.0, 1e-9);
}
