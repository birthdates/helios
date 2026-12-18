const std = @import("std");
const vec3 = @import("vec3.zig");
const Vec3 = vec3.Vec3;
const Point3 = vec3.Point3;
const Color = vec3.Color;
const Material = @import("material.zig").Material;
const Texture = @import("texture.zig").Texture;
const geom = @import("geometry.zig");
const Primitive = geom.Primitive;
const CameraConfig = @import("camera.zig").CameraConfig;
const Rng = @import("rng.zig").Rng;
const Bvh = @import("bvh.zig").Bvh;

pub const Environment = union(enum) {
    solid: Color,
    gradient: struct {
        bottom: Color,
        top: Color,
    },

    pub fn sample(self: Environment, dir: Vec3) Color {
        return switch (self) {
            .solid => |c| c,
            .gradient => |g| {
                const t = 0.5 * (dir.normalize().y + 1.0);
                return Color.lerp(g.bottom, g.top, t);
            },
        };
    }
};

pub const SceneMeta = struct {
    id: []const u8,
    name: []const u8,
    description: []const u8,
};

pub const builtin_scenes = [_]SceneMeta{
    .{
        .id = "studio",
        .name = "Glass & Metals Studio",
        .description = "Hero scene with nested dielectric glass, brushed gold, polished chrome, emissive spheres, and softbox lighting.",
    },
    .{
        .id = "cornell",
        .name = "Cornell Box",
        .description = "Classic global illumination box with rotated matte monoliths, warm overhead area light, glass and mirror spheres.",
    },
    .{
        .id = "volumetric",
        .name = "Volumetric Mist Hall",
        .description = "Participating media smoke volumes illuminated by warm amber and cool cyan emissive panels.",
    },
    .{
        .id = "spheres",
        .name = "Bokeh & Motion Spheres",
        .description = "BVH stress-test featuring 180+ glass, metallic, and diffuse spheres with subtle motion blur and shallow depth of field.",
    },
    .{
        .id = "marble",
        .name = "Perlin Marble Atrium",
        .description = "Procedural gradient Perlin marble floor and columns reflecting colorful studio orbs.",
    },
};

pub const Scene = struct {
    allocator: std.mem.Allocator,
    name: []const u8,
    camera: CameraConfig,
    env: Environment,
    materials: std.ArrayList(Material),
    primitives: std.ArrayList(Primitive),
    bvh: ?Bvh = null,
    owns_name: bool = false,

    pub fn initEmpty(allocator: std.mem.Allocator, name: []const u8) Scene {
        return .{
            .allocator = allocator,
            .name = name,
            .camera = .{},
            .env = .{ .gradient = .{
                .bottom = Color.init(0.18, 0.22, 0.30),
                .top = Color.init(0.03, 0.05, 0.11),
            } },
            .materials = .empty,
            .primitives = .empty,
        };
    }

    pub fn deinit(self: *Scene) void {
        if (self.bvh) |*b| b.deinit();
        self.materials.deinit(self.allocator);
        self.primitives.deinit(self.allocator);
        if (self.owns_name) self.allocator.free(self.name);
    }

    pub fn addMat(self: *Scene, mat: Material) !u32 {
        const idx: u32 = @intCast(self.materials.items.len);
        try self.materials.append(self.allocator, mat);
        return idx;
    }

    pub fn buildBvh(self: *Scene) !void {
        if (self.bvh) |*b| b.deinit();
        self.bvh = try Bvh.build(self.allocator, self.primitives.items);
    }

    pub fn findBuiltin(id: []const u8) ?SceneMeta {
        for (builtin_scenes) |m| {
            if (std.mem.eql(u8, m.id, id)) return m;
        }
        return null;
    }

    pub fn loadBuiltin(allocator: std.mem.Allocator, id: []const u8) !Scene {
        var scene = if (std.mem.eql(u8, id, "cornell"))
            try buildCornell(allocator)
        else if (std.mem.eql(u8, id, "volumetric"))
            try buildVolumetric(allocator)
        else if (std.mem.eql(u8, id, "spheres"))
            try buildSpheres(allocator)
        else if (std.mem.eql(u8, id, "marble"))
            try buildMarble(allocator)
        else
            try buildStudio(allocator);
        errdefer scene.deinit();
        try scene.buildBvh();
        return scene;
    }

    /// Parse a custom JSON scene description.
    pub fn loadFromJson(allocator: std.mem.Allocator, json_bytes: []const u8) !Scene {
        var parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_bytes, .{});
        defer parsed.deinit();

        const root = parsed.value;
        if (root != .object) return error.InvalidSceneJson;

        var scene = Scene.initEmpty(allocator, "Custom Scene");
        errdefer scene.deinit();

        if (root.object.get("name")) |n| {
            if (n == .string) {
                scene.name = try allocator.dupe(u8, n.string);
                scene.owns_name = true;
            }
        }

        if (root.object.get("camera")) |cam_v| {
            if (cam_v == .object) {
                const c = cam_v.object;
                if (c.get("look_from")) |v| scene.camera.look_from = parseVec3(v, scene.camera.look_from);
                if (c.get("look_at")) |v| scene.camera.look_at = parseVec3(v, scene.camera.look_at);
                if (c.get("vup")) |v| scene.camera.vup = parseVec3(v, scene.camera.vup);
                if (c.get("vfov")) |v| scene.camera.vfov_deg = parseFloat(v, scene.camera.vfov_deg);
                if (c.get("aperture")) |v| scene.camera.aperture = parseFloat(v, scene.camera.aperture);
                if (c.get("focus_dist")) |v| scene.camera.focus_dist = parseFloat(v, scene.camera.focus_dist);
            }
        }

        if (root.object.get("environment")) |env_v| {
            if (env_v == .object) {
                const e = env_v.object;
                const etype = if (e.get("type")) |t| (if (t == .string) t.string else "gradient") else "gradient";
                if (std.mem.eql(u8, etype, "solid")) {
                    const col = if (e.get("color")) |cv| parseVec3(cv, Color.zero) else Color.zero;
                    scene.env = .{ .solid = col };
                } else {
                    const top = if (e.get("top")) |cv| parseVec3(cv, Color.init(0.03, 0.05, 0.11)) else Color.init(0.03, 0.05, 0.11);
                    const bot = if (e.get("bottom")) |cv| parseVec3(cv, Color.init(0.18, 0.22, 0.30)) else Color.init(0.18, 0.22, 0.30);
                    scene.env = .{ .gradient = .{ .top = top, .bottom = bot } };
                }
            }
        }

        if (root.object.get("objects")) |objs_v| {
            if (objs_v == .array) {
                for (objs_v.array.items) |obj_v| {
                    if (obj_v != .object) continue;
                    const o = obj_v.object;
                    const mat = parseMaterial(o.get("material"));
                    const mat_idx = try scene.addMat(mat);

                    const otype = if (o.get("type")) |t| (if (t == .string) t.string else "") else "";
                    if (std.mem.eql(u8, otype, "sphere")) {
                        const center = if (o.get("center")) |v| parseVec3(v, Vec3.zero) else Vec3.zero;
                        const radius = if (o.get("radius")) |v| parseFloat(v, 0.5) else 0.5;
                        try scene.primitives.append(allocator, .{ .sphere = geom.Sphere.init(center, radius, mat_idx) });
                    } else if (std.mem.eql(u8, otype, "quad")) {
                        const q = if (o.get("q")) |v| parseVec3(v, Vec3.zero) else Vec3.zero;
                        const u = if (o.get("u")) |v| parseVec3(v, Vec3.init(1, 0, 0)) else Vec3.init(1, 0, 0);
                        const v = if (o.get("v")) |vv| parseVec3(vv, Vec3.init(0, 1, 0)) else Vec3.init(0, 1, 0);
                        try scene.primitives.append(allocator, .{ .quad = geom.Quad.init(q, u, v, mat_idx) });
                    } else if (std.mem.eql(u8, otype, "box")) {
                        const mn = if (o.get("min")) |v| parseVec3(v, Vec3.init(-0.5, 0, -0.5)) else Vec3.init(-0.5, 0, -0.5);
                        const mx = if (o.get("max")) |v| parseVec3(v, Vec3.init(0.5, 1, 0.5)) else Vec3.init(0.5, 1, 0.5);
                        const rot = if (o.get("rotate_y")) |v| parseFloat(v, 0.0) else 0.0;
                        const off = if (o.get("offset")) |v| parseVec3(v, Vec3.zero) else Vec3.zero;
                        try geom.appendBox(&scene.primitives, allocator, mn, mx, mat_idx, rot, off);
                    } else if (std.mem.eql(u8, otype, "triangle")) {
                        const v0 = if (o.get("v0")) |v| parseVec3(v, Vec3.zero) else Vec3.zero;
                        const v1 = if (o.get("v1")) |v| parseVec3(v, Vec3.init(1, 0, 0)) else Vec3.init(1, 0, 0);
                        const v2 = if (o.get("v2")) |v| parseVec3(v, Vec3.init(0, 1, 0)) else Vec3.init(0, 1, 0);
                        try scene.primitives.append(allocator, .{ .triangle = geom.Triangle.init(v0, v1, v2, mat_idx) });
                    }
                }
            }
        }

        try scene.buildBvh();
        return scene;
    }
};

fn parseFloat(v: std.json.Value, fallback: f64) f64 {
    return switch (v) {
        .float => |f| f,
        .integer => |i| @floatFromInt(i),
        else => fallback,
    };
}

fn parseVec3(v: std.json.Value, fallback: Vec3) Vec3 {
    if (v != .array or v.array.items.len < 3) return fallback;
    return Vec3.init(
        parseFloat(v.array.items[0], fallback.x),
        parseFloat(v.array.items[1], fallback.y),
        parseFloat(v.array.items[2], fallback.z),
    );
}

fn parseMaterial(opt_v: ?std.json.Value) Material {
    const v = opt_v orelse return .{ .lambertian = .{ .texture = .{ .solid = Color.init(0.7, 0.7, 0.7) } } };
    if (v != .object) return .{ .lambertian = .{ .texture = .{ .solid = Color.init(0.7, 0.7, 0.7) } } };
    const m = v.object;
    const mtype = if (m.get("type")) |t| (if (t == .string) t.string else "lambertian") else "lambertian";
    if (std.mem.eql(u8, mtype, "metal")) {
        const albedo = if (m.get("albedo")) |a| parseVec3(a, Color.init(0.85, 0.85, 0.88)) else Color.init(0.85, 0.85, 0.88);
        const fuzz = if (m.get("fuzz")) |f| parseFloat(f, 0.05) else 0.05;
        return .{ .metal = .{ .albedo = albedo, .fuzz = fuzz } };
    } else if (std.mem.eql(u8, mtype, "dielectric")) {
        const ior = if (m.get("ior")) |f| parseFloat(f, 1.5) else 1.5;
        const tint = if (m.get("tint")) |a| parseVec3(a, Color.one) else Color.one;
        return .{ .dielectric = .{ .ior = ior, .tint = tint } };
    } else if (std.mem.eql(u8, mtype, "light")) {
        const emit = if (m.get("emit")) |a| parseVec3(a, Color.init(5.0, 5.0, 5.0)) else Color.init(5.0, 5.0, 5.0);
        return .{ .diffuse_light = .{ .emit = emit } };
    } else if (std.mem.eql(u8, mtype, "checker")) {
        const a = if (m.get("albedo_a")) |x| parseVec3(x, Color.init(0.1, 0.1, 0.12)) else Color.init(0.1, 0.1, 0.12);
        const b = if (m.get("albedo_b")) |x| parseVec3(x, Color.init(0.75, 0.75, 0.78)) else Color.init(0.75, 0.75, 0.78);
        const scale = if (m.get("scale")) |f| parseFloat(f, 2.0) else 2.0;
        return .{ .lambertian = .{ .texture = .{ .checker = .{ .even = a, .odd = b, .inv_scale = scale } } } };
    } else if (std.mem.eql(u8, mtype, "marble")) {
        const a = if (m.get("base")) |x| parseVec3(x, Color.init(0.84, 0.82, 0.78)) else Color.init(0.84, 0.82, 0.78);
        const b = if (m.get("vein")) |x| parseVec3(x, Color.init(0.24, 0.27, 0.33)) else Color.init(0.24, 0.27, 0.33);
        const scale = if (m.get("scale")) |f| parseFloat(f, 3.0) else 3.0;
        return .{ .lambertian = .{ .texture = .{ .marble = .{ .base = a, .vein = b, .scale = scale } } } };
    }
    const albedo = if (m.get("albedo")) |a| parseVec3(a, Color.init(0.72, 0.72, 0.72)) else Color.init(0.72, 0.72, 0.72);
    return .{ .lambertian = .{ .texture = .{ .solid = albedo } } };
}

fn buildStudio(allocator: std.mem.Allocator) !Scene {
    var s = Scene.initEmpty(allocator, "Glass & Metals Studio");
    s.camera = .{
        .look_from = Vec3.init(0.3, 2.15, 8.1),
        .look_at = Vec3.init(0.0, 1.0, -0.2),
        .vup = Vec3.init(0, 1, 0),
        .vfov_deg = 33.0,
        .aperture = 0.08,
        .focus_dist = 8.2,
    };
    s.env = .{ .gradient = .{
        .bottom = Color.init(0.18, 0.22, 0.30),
        .top = Color.init(0.025, 0.04, 0.09),
    } };

    const floor = try s.addMat(.{ .lambertian = .{ .texture = .{ .checker = .{
        .even = Color.init(0.08, 0.09, 0.11),
        .odd = Color.init(0.68, 0.70, 0.74),
        .inv_scale = 1.4,
    } } } });
    const glass = try s.addMat(.{ .dielectric = .{ .ior = 1.52 } });
    const glass_tint = try s.addMat(.{ .dielectric = .{ .ior = 1.5, .tint = Color.init(0.84, 0.95, 1.0) } });
    const gold = try s.addMat(.{ .metal = .{ .albedo = Color.init(0.96, 0.74, 0.35), .fuzz = 0.05 } });
    const chrome = try s.addMat(.{ .metal = .{ .albedo = Color.init(0.88, 0.90, 0.94), .fuzz = 0.015 } });
    const copper = try s.addMat(.{ .metal = .{ .albedo = Color.init(0.90, 0.48, 0.32), .fuzz = 0.18 } });
    const coral = try s.addMat(.{ .lambertian = .{ .texture = .{ .solid = Color.init(0.86, 0.24, 0.22) } } });
    const cobalt = try s.addMat(.{ .lambertian = .{ .texture = .{ .solid = Color.init(0.14, 0.48, 0.86) } } });
    const ivory = try s.addMat(.{ .lambertian = .{ .texture = .{ .solid = Color.init(0.85, 0.82, 0.78) } } });
    const key_light = try s.addMat(.{ .diffuse_light = .{ .emit = Color.init(6.2, 5.7, 4.9) } });
    const rim_cool = try s.addMat(.{ .diffuse_light = .{ .emit = Color.init(1.6, 2.9, 5.4) } });
    const orb_warm = try s.addMat(.{ .diffuse_light = .{ .emit = Color.init(8.5, 4.4, 1.8) } });

    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(0, -1000, 0), 1000, floor) });
    // Center hollow glass sphere
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(0, 1.15, 0.0), 1.15, glass_tint) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(0, 1.15, 0.0), -0.96, glass) });
    // Flanking hero spheres
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(-2.45, 0.96, -0.55), 0.96, gold) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(2.45, 0.96, -0.55), 0.96, chrome) });
    // Background accents
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(-1.25, 0.58, -2.5), 0.58, copper) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(1.35, 0.68, -2.65), 0.68, ivory) });
    // Foreground spheres
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(-1.08, 0.42, 1.62), 0.42, coral) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(1.18, 0.38, 1.72), 0.38, cobalt) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(0.05, 0.28, 2.25), 0.28, orb_warm) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(-2.25, 0.24, 1.10), 0.24, glass) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(2.35, 0.26, 0.95), 0.26, gold) });

    // Overhead warm softbox + cool side rim light
    try s.primitives.append(allocator, .{ .quad = geom.Quad.init(Vec3.init(-3.4, 5.2, -2.4), Vec3.init(6.8, 0, 0), Vec3.init(0, 0, 4.2), key_light) });
    try s.primitives.append(allocator, .{ .quad = geom.Quad.init(Vec3.init(-5.8, 1.2, -3.2), Vec3.init(0, 0, 4.5), Vec3.init(0, 2.8, 0), rim_cool) });

    return s;
}

fn buildCornell(allocator: std.mem.Allocator) !Scene {
    var s = Scene.initEmpty(allocator, "Cornell Box");
    s.camera = .{
        .look_from = Vec3.init(2.78, 2.78, -8.0),
        .look_at = Vec3.init(2.78, 2.78, 0.0),
        .vup = Vec3.init(0, 1, 0),
        .vfov_deg = 40.0,
        .aperture = 0.0,
        .focus_dist = 8.0,
    };
    s.env = .{ .solid = Color.zero };

    const red = try s.addMat(.{ .lambertian = .{ .texture = .{ .solid = Color.init(0.65, 0.08, 0.08) } } });
    const white = try s.addMat(.{ .lambertian = .{ .texture = .{ .solid = Color.init(0.76, 0.74, 0.71) } } });
    const green = try s.addMat(.{ .lambertian = .{ .texture = .{ .solid = Color.init(0.12, 0.46, 0.16) } } });
    const light = try s.addMat(.{ .diffuse_light = .{ .emit = Color.init(11.0, 9.8, 8.2) } });
    const glass = try s.addMat(.{ .dielectric = .{ .ior = 1.5 } });
    const mirror = try s.addMat(.{ .metal = .{ .albedo = Color.init(0.92, 0.88, 0.80), .fuzz = 0.02 } });

    try s.primitives.append(allocator, .{ .quad = geom.Quad.init(Vec3.init(5.55, 0, 0), Vec3.init(0, 5.55, 0), Vec3.init(0, 0, 5.55), green) });
    try s.primitives.append(allocator, .{ .quad = geom.Quad.init(Vec3.init(0, 0, 0), Vec3.init(0, 5.55, 0), Vec3.init(0, 0, 5.55), red) });
    try s.primitives.append(allocator, .{ .quad = geom.Quad.init(Vec3.init(2.0, 5.54, 2.0), Vec3.init(1.55, 0, 0), Vec3.init(0, 0, 1.55), light) });
    try s.primitives.append(allocator, .{ .quad = geom.Quad.init(Vec3.init(0, 0, 0), Vec3.init(5.55, 0, 0), Vec3.init(0, 0, 5.55), white) });
    try s.primitives.append(allocator, .{ .quad = geom.Quad.init(Vec3.init(5.55, 5.55, 5.55), Vec3.init(-5.55, 0, 0), Vec3.init(0, 0, -5.55), white) });
    try s.primitives.append(allocator, .{ .quad = geom.Quad.init(Vec3.init(0, 0, 5.55), Vec3.init(5.55, 0, 0), Vec3.init(0, 5.55, 0), white) });

    try geom.appendBox(&s.primitives, allocator, Vec3.zero, Vec3.init(1.65, 3.30, 1.65), white, 16.0, Vec3.init(2.65, 0, 2.95));
    try geom.appendBox(&s.primitives, allocator, Vec3.zero, Vec3.init(1.65, 1.65, 1.65), white, -18.0, Vec3.init(1.30, 0, 0.65));

    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(1.9, 2.45, 1.5), 0.80, glass) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(4.25, 0.88, 1.8), 0.88, mirror) });

    return s;
}

fn buildVolumetric(allocator: std.mem.Allocator) !Scene {
    var s = Scene.initEmpty(allocator, "Volumetric Mist Hall");
    s.camera = .{
        .look_from = Vec3.init(0.0, 2.6, 10.5),
        .look_at = Vec3.init(0.0, 1.8, 0.0),
        .vup = Vec3.init(0, 1, 0),
        .vfov_deg = 36.0,
        .aperture = 0.04,
        .focus_dist = 10.5,
    };
    s.env = .{ .solid = Color.init(0.015, 0.02, 0.035) };

    const slate = try s.addMat(.{ .lambertian = .{ .texture = .{ .solid = Color.init(0.18, 0.20, 0.24) } } });
    const brass = try s.addMat(.{ .metal = .{ .albedo = Color.init(0.92, 0.72, 0.38), .fuzz = 0.1 } });
    const amber = try s.addMat(.{ .diffuse_light = .{ .emit = Color.init(9.5, 5.2, 2.0) } });
    const cyan = try s.addMat(.{ .diffuse_light = .{ .emit = Color.init(1.8, 6.4, 9.0) } });
    const fog_light = try s.addMat(.{ .isotropic = .{ .albedo = Color.init(0.85, 0.88, 0.94) } });
    const glass = try s.addMat(.{ .dielectric = .{ .ior = 1.5 } });

    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(0, -1000, 0), 1000, slate) });
    try s.primitives.append(allocator, .{ .quad = geom.Quad.init(Vec3.init(-6.0, 0.5, -2.5), Vec3.init(0, 0, 3.2), Vec3.init(0, 3.8, 0), cyan) });
    try s.primitives.append(allocator, .{ .quad = geom.Quad.init(Vec3.init(6.0, 0.5, -2.5), Vec3.init(0, 0, 3.2), Vec3.init(0, 3.8, 0), amber) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(0, 1.5, 0), 1.5, glass) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(-2.8, 0.9, -1.2), 0.9, brass) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(2.8, 0.9, -1.2), 0.9, brass) });
    try s.primitives.append(allocator, .{ .volume_box = geom.ConstantMediumBox.init(Vec3.init(-6.5, 0.0, -4.5), Vec3.init(6.5, 4.8, 3.5), 0.08, fog_light) });

    return s;
}

fn buildSpheres(allocator: std.mem.Allocator) !Scene {
    var s = Scene.initEmpty(allocator, "Bokeh & Motion Spheres");
    s.camera = .{
        .look_from = Vec3.init(11.5, 2.2, 4.2),
        .look_at = Vec3.init(0.0, 0.7, 0.0),
        .vup = Vec3.init(0, 1, 0),
        .vfov_deg = 24.0,
        .aperture = 0.12,
        .focus_dist = 10.2,
    };
    s.env = .{ .gradient = .{
        .bottom = Color.init(0.95, 0.97, 1.0),
        .top = Color.init(0.32, 0.52, 0.90),
    } };

    const ground = try s.addMat(.{ .lambertian = .{ .texture = .{ .checker = .{
        .even = Color.init(0.18, 0.22, 0.28),
        .odd = Color.init(0.84, 0.86, 0.88),
        .inv_scale = 2.0,
    } } } });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(0, -1000, 0), 1000, ground) });

    var rng = Rng.init(2026);
    var a: i32 = -6;
    while (a < 6) : (a += 1) {
        var b: i32 = -6;
        while (b < 6) : (b += 1) {
            const choose = rng.float();
            const center = Vec3.init(
                @as(f64, @floatFromInt(a)) + 0.82 * rng.float(),
                0.22,
                @as(f64, @floatFromInt(b)) + 0.82 * rng.float(),
            );
            if (center.sub(Vec3.init(4, 0.2, 0)).length() <= 1.1) continue;

            if (choose < 0.55) {
                const albedo = Color.init(rng.float() * rng.float(), rng.float() * rng.float(), rng.float() * rng.float());
                const m = try s.addMat(.{ .lambertian = .{ .texture = .{ .solid = albedo } } });
                const c2 = center.add(Vec3.init(0, rng.range(0, 0.22), 0));
                try s.primitives.append(allocator, .{ .sphere = geom.Sphere.initMoving(center, c2, 0.22, m) });
            } else if (choose < 0.84) {
                const albedo = Color.init(rng.range(0.55, 1.0), rng.range(0.55, 1.0), rng.range(0.55, 1.0));
                const fuzz = rng.range(0.0, 0.35);
                const m = try s.addMat(.{ .metal = .{ .albedo = albedo, .fuzz = fuzz } });
                try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(center, 0.22, m) });
            } else {
                const m = try s.addMat(.{ .dielectric = .{ .ior = 1.5 } });
                try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(center, 0.22, m) });
            }
        }
    }

    const m1 = try s.addMat(.{ .dielectric = .{ .ior = 1.5 } });
    const m2 = try s.addMat(.{ .lambertian = .{ .texture = .{ .solid = Color.init(0.75, 0.24, 0.16) } } });
    const m3 = try s.addMat(.{ .metal = .{ .albedo = Color.init(0.84, 0.72, 0.52), .fuzz = 0.02 } });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(0, 1, 0), 1.0, m1) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(-3.6, 1, 0), 1.0, m2) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(3.6, 1, 0), 1.0, m3) });

    return s;
}

fn buildMarble(allocator: std.mem.Allocator) !Scene {
    var s = Scene.initEmpty(allocator, "Perlin Marble Atrium");
    s.camera = .{
        .look_from = Vec3.init(0.0, 2.5, 8.8),
        .look_at = Vec3.init(0.0, 1.1, 0.0),
        .vup = Vec3.init(0, 1, 0),
        .vfov_deg = 34.0,
        .aperture = 0.05,
        .focus_dist = 8.9,
    };
    s.env = .{ .gradient = .{
        .bottom = Color.init(0.28, 0.30, 0.36),
        .top = Color.init(0.06, 0.09, 0.16),
    } };

    const marble_floor = try s.addMat(.{ .lambertian = .{ .texture = .{ .marble = .{
        .base = Color.init(0.86, 0.84, 0.80),
        .vein = Color.init(0.22, 0.25, 0.32),
        .scale = 2.2,
    } } } });
    const marble_dark = try s.addMat(.{ .lambertian = .{ .texture = .{ .marble = .{
        .base = Color.init(0.24, 0.27, 0.31),
        .vein = Color.init(0.82, 0.76, 0.64),
        .scale = 3.2,
    } } } });
    const glass = try s.addMat(.{ .dielectric = .{ .ior = 1.52 } });
    const gold = try s.addMat(.{ .metal = .{ .albedo = Color.init(0.95, 0.78, 0.38), .fuzz = 0.05 } });
    const teal = try s.addMat(.{ .diffuse_light = .{ .emit = Color.init(2.2, 6.8, 7.2) } });
    const warm = try s.addMat(.{ .diffuse_light = .{ .emit = Color.init(7.8, 4.9, 2.4) } });

    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(0, -1000, 0), 1000, marble_floor) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(0, 1.35, -0.3), 1.35, marble_dark) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(-2.45, 0.9, 0.75), 0.9, glass) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(2.45, 0.9, 0.75), 0.9, gold) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(-1.2, 0.36, 2.15), 0.36, teal) });
    try s.primitives.append(allocator, .{ .sphere = geom.Sphere.init(Vec3.init(1.2, 0.36, 2.15), 0.36, warm) });
    try s.primitives.append(allocator, .{ .quad = geom.Quad.init(Vec3.init(-3.5, 5.4, -2.5), Vec3.init(7.0, 0, 0), Vec3.init(0, 0, 4.5), warm) });

    return s;
}

test "builtin scenes build valid bvh" {
    for (builtin_scenes) |meta| {
        var s = try Scene.loadBuiltin(std.testing.allocator, meta.id);
        defer s.deinit();
        try std.testing.expect(s.primitives.items.len > 0);
        try std.testing.expect(s.bvh != null);
        try std.testing.expect(s.bvh.?.nodes.len > 0);
    }
}

test "custom json scene parses" {
    const sample =
        \\{
        \\  "name": "Unit Test Scene",
        \\  "camera": { "look_from": [0, 1, 5], "look_at": [0, 1, 0], "vfov": 40 },
        \\  "objects": [
        \\    { "type": "sphere", "center": [0, 1, 0], "radius": 1.0, "material": { "type": "metal", "albedo": [0.9, 0.8, 0.7], "fuzz": 0.1 } },
        \\    { "type": "box", "min": [-2, 0, -1], "max": [-1, 1, 0], "material": { "type": "lambertian", "albedo": [0.5, 0.5, 0.5] } }
        \\  ]
        \\}
    ;
    var s = try Scene.loadFromJson(std.testing.allocator, sample);
    defer s.deinit();
    try std.testing.expectEqualStrings("Unit Test Scene", s.name);
    try std.testing.expectEqual(@as(usize, 7), s.primitives.items.len);
}
