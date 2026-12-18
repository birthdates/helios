const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Create a clean module that exposes web/index.html as an embedded asset.
    const root_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const assets_mod = b.createModule(.{
        .root_source_file = b.path("web/assets.zig"),
    });
    root_mod.addImport("ui_assets", assets_mod);

    const exe = b.addExecutable(.{
        .name = "helios",
        .root_module = root_mod,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Run Helios");
    run_step.dependOn(&run_cmd.step);

    // Comprehensive unit test step
    const test_step = b.step("test", "Run unit tests");
    const test_files = [_][]const u8{
        "src/vec3.zig",
        "src/rng.zig",
        "src/ray.zig",
        "src/texture.zig",
        "src/material.zig",
        "src/camera.zig",
        "src/geometry.zig",
        "src/bvh.zig",
        "src/scene.zig",
        "src/image.zig",
        "src/renderer.zig",
    };
    for (test_files) |tf| {
        const t = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path(tf),
                .target = target,
                .optimize = optimize,
                .link_libc = true,
            }),
        });
        const run_t = b.addRunArtifact(t);
        test_step.dependOn(&run_t.step);
    }
}
