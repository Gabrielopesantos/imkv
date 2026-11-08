const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "imkv",
        .root_module = exe_mod,
    });

    // Add args dependency
    exe.root_module.addImport("args", b.dependency("args", .{ .target = target, .optimize = optimize }).module("args"));

    b.installArtifact(exe);

    // Test client executable
    const test_client_mod = b.createModule(.{
        .root_source_file = b.path("src/test_client.zig"),
        .target = target,
        .optimize = optimize,
    });
    const test_client = b.addExecutable(.{
        .name = "test_client",
        .root_module = test_client_mod,
    });
    b.installArtifact(test_client);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);

    // Run test client
    const run_test_client = b.addRunArtifact(test_client);
    run_test_client.step.dependOn(b.getInstallStep());
    run_test_client.addPassthruArgs();
    const run_test_client_step = b.step("test-client", "Run the test client");
    run_test_client_step.dependOn(&run_test_client.step);

    // Unit tests
    const unit_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/test_unit.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_unit_tests.step);
}
