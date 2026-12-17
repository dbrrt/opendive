const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const os = target.result.os.tag;

    const exe = b.addExecutable(.{
        .name = "opendive",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    exe.root_module.addIncludePath(b.path("src"));

    if (os == .macos) {
        exe.root_module.addCSourceFiles(.{
            .files = &.{ "src/appkit.m", "src/ax.m", "src/agent.m", "src/speech.m" },
            .flags = &.{"-fobjc-arc"},
        });
        exe.root_module.linkFramework("AppKit", .{});
        exe.root_module.linkFramework("ApplicationServices", .{});
        exe.root_module.linkFramework("Carbon", .{});
        exe.root_module.linkFramework("ScreenCaptureKit", .{});
        exe.root_module.linkFramework("Speech", .{});
        exe.root_module.linkFramework("AVFoundation", .{});

        const bundle = b.addInstallArtifact(exe, .{
            .dest_dir = .{ .override = .{ .custom = "OpenDive.app/Contents/MacOS" } },
            .dest_sub_path = "opendive",
        });
        b.getInstallStep().dependOn(&bundle.step);
        b.getInstallStep().dependOn(&b.addInstallFile(b.path("src/Info.plist"), "OpenDive.app/Contents/Info.plist").step);

        const run_cmd = b.addSystemCommand(&.{ "open", "-W", "-n" });
        run_cmd.addArg("zig-out/OpenDive.app");
        run_cmd.step.dependOn(b.getInstallStep());
        b.step("run", "Run OpenDive").dependOn(&run_cmd.step);
    } else if (os == .windows) {
        exe.subsystem = .Windows;
        exe.root_module.addCSourceFiles(.{
            .files = &.{"src/win/host.c"},
            .flags = &.{ "-std=c11", "-DCOBJMACROS", "-DINITGUID" },
        });
        const libs = [_][]const u8{ "user32", "gdi32", "shell32", "ole32", "oleaut32", "uuid", "shlwapi" };
        for (libs) |name| exe.root_module.linkSystemLibrary(name, .{});
        const run_cmd = b.addRunArtifact(exe);
        run_cmd.step.dependOn(b.getInstallStep());
        b.step("run", "Run OpenDive").dependOn(&run_cmd.step);
    } else if (os == .linux) {
        exe.root_module.addCSourceFiles(.{
            .files = &.{"src/linux/host.c"},
            .flags = &.{"-std=c11"},
        });
        const run_cmd = b.addRunArtifact(exe);
        run_cmd.step.dependOn(b.getInstallStep());
        b.step("run", "Run OpenDive").dependOn(&run_cmd.step);
    } else {
        @panic("OpenDive builds for macOS, Windows, and Linux");
    }

    b.installArtifact(exe);

    const tests = b.addTest(.{ .root_module = exe.root_module });
    const run_tests = b.addRunArtifact(tests);
    b.step("test", "Run command tests").dependOn(&run_tests.step);
}
