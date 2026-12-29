const std = @import("std");
const builtin = @import("builtin");

// Zig is not at 1.0 yet, and each 0.x release changes the language or its
// library, so accept only the one that this was written for.
comptime {
    const zig = builtin.zig_version;
    if (zig.major != 0 or zig.minor != 17)
        @compileError("one_line_stats needs Zig 0.17.x, not " ++ builtin.zig_version_string);
}

pub fn build(b: *std.Build) void {
    // Default to a generic CPU, so that the binary also runs on other machines.
    const target = b.standardTargetOptions(.{ .default_target = .{ .cpu_model = .baseline } });
    const optimize = b.option(std.lang.Optimize, "optimize", "Build mode (default: safe)") orelse .safe;

    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize != .debug,
        // libpipewire is the only direct dependency. It loads the system's libc,
        // which has then already set up thread storage for this process. Zig would
        // set it up again in a multi-threaded build, and crash.
        .link_libc = false,
        .single_threaded = true,
    });
    module.linkSystemLibrary("pipewire-0.3", .{ .use_pkg_config = .no });

    const exe = b.addExecutable(.{ .name = "one_line_stats", .root_module = module });
    b.installArtifact(exe);

    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
    }) });
    b.step("test", "Run the unit tests").dependOn(&b.addRunArtifact(tests).step);
}
