const std = @import("std");

pub fn build(b: *std.Build) void {
  const target = b.standardTargetOptions(.{});
  const optimize = b.standardOptimizeOption(.{
    .preferred_optimize_mode = .fast,
  });

  const zigimg_dependency = b.dependency("zigimg", .{
    .target = target,
    .optimize = optimize,
  });

  const forkunion_dependency = b.dependency("forkunion", .{
    .target = target,
    .optimize = optimize,
  });

  const exe = b.addExecutable(.{
    .name = "perlin",
    .root_module = b.createModule(.{
      .root_source_file = b.path("src/main.zig"),
      .target = target,
      .optimize = optimize,
      .imports = &.{
        .{ .name = "zigimg", .module = zigimg_dependency.module("zigimg") },
        .{ .name = "forkunion", .module = forkunion_dependency.module("forkunion") },
      },
    }),
  });

  exe.use_llvm = true;
  exe.use_lld = true;

  b.installArtifact(exe);

  const run_cmd = b.addRunArtifact(exe);
  run_cmd.step.dependOn(b.getInstallStep());
  run_cmd.addPassthruArgs();

  const run_step = b.step("run", "Run the app");
  run_step.dependOn(&run_cmd.step);
}
