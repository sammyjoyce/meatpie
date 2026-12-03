//! The build of meatpie.
//!
//! Responsibility: describe the library module, the executable, and the steps `run` and `test`.
//!
//! Invariants:
//! - `zig build test` runs the tests of every library file and of the executable's module. The
//!   library's tests are the ones that src/root.zig reaches, so a new library file needs a line
//!   there and none here.
//! - `-Dtarget` and `-Doptimize` reach everything that this file compiles, the library's tests
//!   included. A test run in a release mode is how you see which asserts that mode keeps.
//! - The executable imports the library as the module `meatpie`, never by a file path.
//! - This file reads no file and no environment variable while it configures, so
//!   `zig build --cache-poison=disallowed` passes.
//!
//! Non-goals in this slice:
//! - The executable of the parity probe. The agent adds it together with the probe. Its name is
//!   `storage-probe`, because parity/README.md runs `zig-out/bin/storage-probe`.
//! - Dependencies other than `uring` (baskingspot), which src/LinuxIo.zig uses. AGENTS.md ("Add a
//!   library") gives the steps for another.
//! - The mode that ships. That decision is open (parity/SCOPE.md).

const std = @import("std");

pub fn build(b: *std.Build) void {
    // SUBGOAL: Let the person who runs the build choose the target and the mode.
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // SUBGOAL: Offer the library to this build, and to a package that depends on this one.
    // INVARIANT: The module carries the mode. The `zig init` template left it out, and the library's
    // tests then ran in Debug whatever `-Doptimize` said.
    // INVARIANT: `uring` builds for the same target and mode as the library.
    const uring = b.dependency("uring", .{ .target = target, .optimize = optimize });
    const library = b.addModule("meatpie", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "uring", .module = uring.module("uring") }},
    });

    // SUBGOAL: Build and install the executable, and run it with `zig build run -- arguments`.
    // INVARIANT: The run uses the installed binary, as a person who runs the program does.
    const executable = b.addExecutable(.{
        .name = "meatpie",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "meatpie", .module = library }},
        }),
    });
    b.installArtifact(executable);

    const run_executable = b.addRunArtifact(executable);
    run_executable.step.dependOn(b.getInstallStep());
    run_executable.addPassthruArgs();
    const run_step = b.step("run", "Run the meatpie executable");
    run_step.dependOn(&run_executable.step);

    // SUBGOAL: Run every test with `zig build test`.
    // INVARIANT: One test binary covers one module, so the library and the executable have one each.
    // FAILURE: A test binary that the `test` step does not depend on never runs, and the build still
    // reports success.
    const library_tests = b.addTest(.{ .root_module = library });
    const executable_tests = b.addTest(.{ .root_module = executable.root_module });
    const test_step = b.step("test", "Run the tests of the library and of the executable");
    test_step.dependOn(&b.addRunArtifact(library_tests).step);
    test_step.dependOn(&b.addRunArtifact(executable_tests).step);

    // TODO(you), optional. SUBGOAL: Let a run name the tests that it wants.
    // While stubs remain, a full run prints one stack trace for each test that reaches a stub, so
    // work on one file is buried under the traces of the others. `zig test src/json.zig` runs one
    // file without this.
}
