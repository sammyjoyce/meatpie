//! meatpie: the root of the library module.
//!
//! Responsibility: name what the library offers to a program outside it, and reach every source
//! file of the library, so that the test step compiles the tests of all of them.
//!
//! Invariants:
//! - Every library file that holds tests is named in the `test` block below. `zig build test`
//!   compiles the tests of this file and of the files that this block reaches, and of no other
//!   file. A file that is missing here has tests that never run, and the build still reports
//!   success.
//! - Dependencies point one way: json.zig, then Replay.zig, then Storage.zig, and ContentStore.zig,
//!   then Storage.zig. This file imports them, and none of them imports this file.
//! - This file holds no logic and no tests of its own.
//!
//! Non-goals: the executable (main.zig) and the parity probe. Both are programs outside this
//! module, and they reach the library only through what is `pub` here.

/// Canonical JSON text. A program that hands records to storage needs it to check and read them.
pub const json = @import("json.zig");

/// The memory storage.
pub const Storage = @import("Storage.zig");

/// Not `pub`: only Storage.zig rebuilds a document value.
/// ASSUMPTION: the design does not say what the library exports. Make this `pub` when a layer
/// outside the library applies operations itself.
const Replay = @import("Replay.zig");

/// Only Storage keeps bytes in it, so it is not `pub`.
const ContentStore = @import("ContentStore.zig");

test {
    _ = json;
    _ = Replay;
    _ = ContentStore;
    _ = Storage;
}
