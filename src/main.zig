//! The meatpie executable.
//!
//! Responsibility: open. The design of the first slice names the library (root.zig) and the parity
//! probe, and gives this program no job. Decide the job before you write the body of `main`. Until
//! then the program stops with a panic.
//!
//! Invariants, whatever the job becomes:
//! - This file reaches the library through the module `meatpie` only, never by a file path. So the
//!   program can use only what root.zig makes `pub`.
//! - Arguments, the environment, `io` and the allocators come from the `init` parameter. Zig 0.17
//!   has no global for any of them.
//! - `main` stays the first function of this file (Tiger Style).
//! - A test in this file runs under `zig build test`, because build.zig gives this module its own
//!   test binary.
//!
//! Non-goals: the parity probe. It is a separate program with its own file and its own build step,
//! and the agent writes it (parity/SCOPE.md).

const std = @import("std");

const meatpie = @import("meatpie");

pub fn main(init: std.process.Init) !void {
    // No subgoal yet, because this program has no designed job (see the file header).
    // The two discards keep the stub compiling. The second one also makes every build check that
    // the module `meatpie` resolves, so a mistake in the wiring of build.zig shows now.
    _ = init;
    _ = meatpie;
    @panic("TODO: decide what the meatpie executable does, then implement main");
}
