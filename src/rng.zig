const std = @import("std");
const Vec3 = @import("vec3.zig").Vec3;

/// Fast, deterministic SplitMix64 + xoshiro256** PRNG suitable for multi-threaded path tracing.
pub const Rng = struct {
    s: [4]u64,

    pub fn init(seed: u64) Rng {
        var z = seed;
        var s: [4]u64 = undefined;
        for (&s) |*slot| {
            z +%= 0x9e3779b97f4a7c15;
            var r = z;
            r = (r ^ (r >> 30)) *% 0xbf58476d1ce4e5b9;
            r = (r ^ (r >> 27)) *% 0x94d049bb133111eb;
            slot.* = r ^ (r >> 31);
        }
        return .{ .s = s };
    }

    pub inline fn nextU64(self: *Rng) u64 {
        const result = std.math.rotl(u64, self.s[1] *% 5, 7) *% 9;
        const t = self.s[1] << 17;
        self.s[2] ^= self.s[0];
        self.s[3] ^= self.s[1];
        self.s[1] ^= self.s[2];
        self.s[0] ^= self.s[3];
        self.s[2] ^= t;
        self.s[3] = std.math.rotl(u64, self.s[3], 45);
        return result;
    }

    /// Uniform float in [0, 1).
    pub inline fn float(self: *Rng) f64 {
        const v = self.nextU64() >> 11;
        return @as(f64, @floatFromInt(v)) * (1.0 / 9007199254740992.0);
    }

    pub inline fn range(self: *Rng, lo: f64, hi: f64) f64 {
        return lo + (hi - lo) * self.float();
    }

    pub inline fn intRange(self: *Rng, lo: usize, hi: usize) usize {
        if (hi <= lo) return lo;
        return lo + @as(usize, @intCast(self.nextU64() % (hi - lo)));
    }

    pub fn inUnitDisk(self: *Rng) Vec3 {
        const r = @sqrt(self.float());
        const theta = 2.0 * std.math.pi * self.float();
        return Vec3.init(r * @cos(theta), r * @sin(theta), 0.0);
    }

    pub fn unitVector(self: *Rng) Vec3 {
        const z = self.range(-1.0, 1.0);
        const a = self.range(0.0, 2.0 * std.math.pi);
        const r = @sqrt(@max(0.0, 1.0 - z * z));
        return Vec3.init(r * @cos(a), r * @sin(a), z);
    }

    pub fn inUnitSphere(self: *Rng) Vec3 {
        const u = self.unitVector();
        const r = std.math.cbrt(self.float());
        return u.scale(r);
    }

    pub fn onHemisphere(self: *Rng, normal: Vec3) Vec3 {
        const u = self.unitVector();
        return if (u.dot(normal) > 0.0) u else u.negate();
    }
};

test "rng determinism and range" {
    var a = Rng.init(42);
    var b = Rng.init(42);
    for (0..100) |_| {
        const fa = a.float();
        const fb = b.float();
        try std.testing.expectEqual(fa, fb);
        try std.testing.expect(fa >= 0.0 and fa < 1.0);
    }
    const u = a.unitVector();
    try std.testing.expectApproxEqAbs(u.length(), 1.0, 1e-9);
    const d = a.inUnitDisk();
    try std.testing.expect(d.length() <= 1.0 + 1e-9);
    try std.testing.expectEqual(@as(f64, 0.0), d.z);
}
