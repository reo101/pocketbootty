const std = @import("std");

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Ghostty's Zig module is the VT engine. SIMD stays off for the
    // 32-bit ARM target because the SIMD C++ helpers otherwise build
    // for the host architecture.
    const ghostty = b.dependency("ghostty", .{
        .simd = false,
    });

    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        // libc is required by the TinyIo fix on 32-bit ARM.
        .link_libc = true,
    });
    module.addImport("ghostty-vt", ghostty.module("ghostty-vt"));

    const executable = b.addExecutable(.{
        .name = "pocketbootty",
        .root_module = module,
    });
    b.installArtifact(executable);

    const run = b.addRunArtifact(executable);
    run.addPassthruArgs();
    b.step("run", "Run pocketbootty").dependOn(&run.step);

    const tests = b.addTest(.{
        .root_module = module,
    });
    const run_tests = b.addRunArtifact(tests);
    b.step("test", "Run pocketbootty tests").dependOn(&run_tests.step);

    const fmt_step = b.addFmt(.{
        .paths = b.pathList(&.{ "src", "build.zig" }),
    });
    b.step("fmt", "Format source files").dependOn(&fmt_step.step);
}
