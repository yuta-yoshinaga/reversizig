const std = @import("std");

/// Defines the project build steps.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const reversizig = b.addModule("reversizig", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const executable = b.addExecutable(.{
        .name = "reversizig",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "reversizig", .module = reversizig }},
        }),
    });
    b.installArtifact(executable);
    const run = b.addRunArtifact(executable);
    run.step.dependOn(b.getInstallStep());
    b.step("run", "Run reversizig").dependOn(&run.step);

    const unit_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);
    run_unit_tests.setCwd(b.path("."));
    b.step("test", "Run unit tests").dependOn(&run_unit_tests.step);

    addImportedTestStep(b, "test-golden", "tests/golden.zig", target);
    addImportedTestStep(b, "test-web", "tests/web.zig", target);
}

fn addImportedTestStep(
    b: *std.Build,
    comptime name: []const u8,
    comptime root_path: []const u8,
    target: std.Build.ResolvedTarget,
) void {
    const reversizig = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = .ReleaseSafe,
    });
    const test_module = b.createModule(.{
        .root_source_file = b.path(root_path),
        .target = target,
        .optimize = .ReleaseSafe,
        .imports = &.{.{ .name = "reversizig", .module = reversizig }},
    });
    const tests = b.addTest(.{ .root_module = test_module });
    const run_tests = b.addRunArtifact(tests);
    run_tests.setCwd(b.path("."));
    b.step(name, "Run " ++ name ++ " tests").dependOn(&run_tests.step);
}
