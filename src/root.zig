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
//! - Dependencies point one way. json.zig feeds Replay.zig, which feeds storage.zig, which feeds
//!   jsonl.zig, which feeds jsonl_log.zig. ContentStore.zig feeds storage.zig. io.zig feeds
//!   LinuxIo.zig, SimIo.zig and jsonl_log.zig, and the tests of jsonl_log.zig use SimIo.zig. This
//!   file imports them, and none of them imports this file.
//! - LinuxIo.zig builds on Linux only, so the `test` block names it there only, and nothing else in
//!   the library reaches it.
//! - This file holds no logic and no tests of its own.
//!
//! Non-goals: the executable (main.zig) and the parity probe. Both are programs outside this
//! module, and they reach the library only through what is `pub` here.

const builtin = @import("builtin");

/// Canonical JSON text. A program that hands records to storage needs it to check and read them.
pub const json = @import("json.zig");

/// The storage, generic over its log, and every type of its calls.
pub const storage = @import("storage.zig");

/// The file operations of the JSONL log, and the types that every `Io` shares.
pub const io = @import("io.zig");

/// The log that keeps pi's JSONL directory, and how an open may write.
pub const JsonlLogType = @import("jsonl_log.zig").JsonlLogType;
pub const Access = @import("jsonl_log.zig").Access;

/// The `Io` of Linux.
pub const LinuxIo = @import("LinuxIo.zig");

/// The simulated `Io`, for tests of a program that uses the JSONL log.
pub const SimIo = @import("SimIo.zig");

/// The storage of pi's JsonlStorage, on Linux.
pub const JsonlStorage = storage.StorageType(JsonlLogType(LinuxIo));

/// The storage of pi's MemoryStorage.
pub const MemoryStorage = storage.MemoryStorage;

/// Only storage.zig rebuilds a document value, so it is not `pub`.
/// ASSUMPTION: the design does not say what the library exports. Make this `pub` when a layer
/// outside the library applies operations itself.
const Replay = @import("Replay.zig");

/// Only storage keeps bytes in it, so it is not `pub`.
const ContentStore = @import("ContentStore.zig");

/// Only the JSONL log reads and writes pi's lines, so it is not `pub`.
const jsonl = @import("jsonl.zig");

/// The file of `JsonlLogType`, named here for its tests.
const jsonl_log = @import("jsonl_log.zig");

test {
    _ = json;
    _ = Replay;
    _ = ContentStore;
    _ = storage;
    _ = jsonl;
    _ = io;
    _ = SimIo;
    _ = jsonl_log;
    if (builtin.os.tag == .linux) {
        _ = LinuxIo;
    }
}
