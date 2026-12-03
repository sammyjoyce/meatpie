//! LinuxIo: the `Io` contract (io.zig) on Linux.
//!
//! Responsibility: run the data plane through one io_uring, and the control plane through blocking
//! system calls on the calling thread. io_uring has no operation that lists a directory, and `uring`
//! has no `ftruncate`, which an open needs. An open blocks, and a commit never does.
//!
//! The ring is baskingspot's `uring`. build.zig gives the library the module `uring`. Import it here
//! when the fields need it.
//!
//! Ownership:
//! - `init` sets up the ring and allocates its completion batch. `deinit` frees them. No other call
//!   allocates.
//! - The caller owns the LinuxIo and calls `tick`. Every callback runs inside `tick`, on the caller's
//!   thread.
//! - A handle is a file descriptor that this LinuxIo opened.
//!
//! Invariants:
//! - At most `operations_max` data-plane operations are in flight. Starting one more is a caller's
//!   mistake. A JSONL log needs one for each sidecar of a commit, and one more.
//! - A transient result (EINTR, EAGAIN, a short write) is retried inside LinuxIo. An operation that
//!   moves no byte in `retries_max` attempts in a row fails with `IoFailed`.
//! - One thread uses a LinuxIo.
//!
//! Non-goals: systems other than Linux, registered files and buffers, cancellation, and reads through
//! the data plane.

// Fields: yours. They go here, above the declarations: this project puts a struct's fields first.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const io = @import("io.zig");

/// The bounds of one ring.
pub const Options = struct {
    /// Data-plane operations in flight at once. The ring's queues hold at least this many.
    operations_max: u32,
    /// Attempts in a row that move no byte before an operation fails.
    retries_max: u32,
};

/// The state of one data-plane operation while it is in flight.
pub const Completion = struct {
    // Fields: yours.
};

pub const Callback = *const fn (completion: *Completion, result: io.Error!void) void;
pub const OpenCallback = *const fn (completion: *Completion, result: io.Error!io.Handle) void;

const LinuxIo = @This();

/// Sets up the ring.
pub fn init(linux_io: *LinuxIo, gpa: Allocator, options: *const Options) error{ OutOfMemory, IoFailed }!void {
    // SUBGOAL: Take every byte and every kernel resource that the ring will use, now.
    // PRECONDITION: Every bound in `options` is above zero.
    // FAILURE: error.IoFailed when the kernel refuses the ring, as `uring` does on a kernel older than
    // 5.11. error.OutOfMemory. Either leaves nothing allocated.
    _ = linux_io;
    _ = gpa;
    _ = options;
    @panic("TODO: implement LinuxIo.init");
}

/// Ends the ring and frees what `init` allocated.
pub fn deinit(linux_io: *LinuxIo, gpa: Allocator) void {
    // SUBGOAL: Release the ring and every byte, and make a later use fail loudly in a safe build.
    // PRECONDITION: No operation is in flight.
    _ = linux_io;
    _ = gpa;
    @panic("TODO: implement LinuxIo.deinit");
}

/// Runs one pass of the loop. It submits what is queued, waits when nothing is ready, and runs the
/// callbacks of what completed.
pub fn tick(linux_io: *LinuxIo) io.Error!void {
    // SUBGOAL: Move every operation that the kernel finished to its callback.
    // POSTCONDITION: Each completed operation's callback ran once. A transient result started the
    // operation again instead (file header, "Invariants").
    // INVARIANT: A pass waits only when an operation is in flight and none is ready.

    // SUBGOAL: Fail loudly when the ring itself breaks.
    // FAILURE: error.IoFailed when the ring cannot enter or submit after the retries. Operations in
    // flight then never complete, so nothing that waits on one can be deinitialized, and the process ends.
    // ASSUMPTION: a broken ring ends the process, as TigerBeetle's replica ends on an error of its
    // loop.
    _ = linux_io;
    @panic("TODO: implement LinuxIo.tick");
}

/// Opens or makes the directory `path` (io.zig, `openDirectory`).
pub fn openDirectory(linux_io: *LinuxIo, path: []const u8, mode: io.DirectoryMode) io.Error!io.Handle {
    // SUBGOAL: Answer a handle of the directory as `mode` asks.
    // POSTCONDITION: `create_durable` flushes the parent of each directory that it made, deepest
    // first, as pi's open with `fsync` does.
    // FAILURE: error.IoFailed for `existing` on a missing directory, and for every failure of the
    // system.
    _ = linux_io;
    _ = path;
    _ = mode;
    @panic("TODO: implement LinuxIo.openDirectory");
}

/// The names of the regular files that `keep` accepts (io.zig, `listFiles`).
pub fn listFiles(
    linux_io: *LinuxIo,
    directory: io.Handle,
    comptime keep: fn (name: []const u8) bool,
    name_bytes: []u8,
    names: [][]const u8,
) io.ListError!u32 {
    // SUBGOAL: List the directory's regular files, as pi's `listDir` filtered to `kind === "file"`.
    // POSTCONDITION: A name of another kind is not listed, also when the system does not report its
    // kind until asked.
    // FAILURE: error.TooManyFiles when the accepted names do not fit. error.IoFailed otherwise.
    _ = linux_io;
    _ = directory;
    _ = keep;
    _ = name_bytes;
    _ = names;
    @panic("TODO: implement LinuxIo.listFiles");
}

/// Reads a whole file into `target` (io.zig, `readFile`).
pub fn readFile(linux_io: *LinuxIo, directory: io.Handle, name: []const u8, target: []u8) io.ReadError!?u32 {
    // SUBGOAL: Give the file's bytes as one read sees them.
    // POSTCONDITION: Null when no file has the name.
    // FAILURE: error.FileTooLarge when the file is longer than `target`. error.IoFailed otherwise.
    _ = linux_io;
    _ = directory;
    _ = name;
    _ = target;
    @panic("TODO: implement LinuxIo.readFile");
}

/// The length of a file, or null (io.zig, `fileSize`).
pub fn fileSize(linux_io: *LinuxIo, directory: io.Handle, name: []const u8) io.Error!?u64 {
    // SUBGOAL: Give the length that a reader sees now.
    // FAILURE: error.IoFailed for every failure but a missing file.
    _ = linux_io;
    _ = directory;
    _ = name;
    @panic("TODO: implement LinuxIo.fileSize");
}

/// Cuts a file to `length` bytes (io.zig, `truncateFile`).
pub fn truncateFile(linux_io: *LinuxIo, directory: io.Handle, name: []const u8, length: u64) io.Error!void {
    // SUBGOAL: Shorten the file. A flush of the file makes the cut last.
    // FAILURE: error.IoFailed.
    _ = linux_io;
    _ = directory;
    _ = name;
    _ = length;
    @panic("TODO: implement LinuxIo.truncateFile");
}

/// Makes a file hold exactly `bytes` (io.zig, `writeFile`).
pub fn writeFile(
    linux_io: *LinuxIo,
    directory: io.Handle,
    name: []const u8,
    bytes: []const u8,
    durability: io.Durability,
) io.Error!void {
    // SUBGOAL: Replace the file's content, made when it is missing.
    // POSTCONDITION: With `power_loss`, the bytes last when this returns.
    // FAILURE: error.IoFailed. The file may then hold a prefix of `bytes`.
    _ = linux_io;
    _ = directory;
    _ = name;
    _ = bytes;
    _ = durability;
    @panic("TODO: implement LinuxIo.writeFile");
}

/// Gives the file `from` the name `to` (io.zig, `renameFile`).
pub fn renameFile(linux_io: *LinuxIo, directory: io.Handle, from: []const u8, to: []const u8) io.Error!void {
    // SUBGOAL: Move the name in one step for every reader. A flush of the directory makes it last.
    // FAILURE: error.IoFailed.
    _ = linux_io;
    _ = directory;
    _ = from;
    _ = to;
    @panic("TODO: implement LinuxIo.renameFile");
}

/// Removes a file (io.zig, `removeFile`).
pub fn removeFile(linux_io: *LinuxIo, directory: io.Handle, name: []const u8) io.Error!void {
    // SUBGOAL: Remove the name. A flush of the directory makes the removal last.
    // POSTCONDITION: A missing file is not an error, as pi's `remove` with `force`.
    // FAILURE: error.IoFailed.
    _ = linux_io;
    _ = directory;
    _ = name;
    @panic("TODO: implement LinuxIo.removeFile");
}

/// Opens a file for appending, made when it is missing (io.zig, `openFile`).
pub fn openFile(linux_io: *LinuxIo, directory: io.Handle, name: []const u8) io.Error!io.Handle {
    // SUBGOAL: Answer a handle whose every write lands at the end of the file.
    // FAILURE: error.IoFailed.
    _ = linux_io;
    _ = directory;
    _ = name;
    @panic("TODO: implement LinuxIo.openFile");
}

/// Makes what a file or directory holds last (io.zig, `flush`).
pub fn flush(linux_io: *LinuxIo, handle: io.Handle) io.Error!void {
    // SUBGOAL: Make the bytes of a file, or the names of a directory, last through a power loss.
    // FAILURE: error.IoFailed. After a failed flush nothing is known about what lasts, so a caller
    // does not flush again and trust it.
    _ = linux_io;
    _ = handle;
    @panic("TODO: implement LinuxIo.flush");
}

/// Ends a handle (io.zig, `close`).
pub fn close(linux_io: *LinuxIo, handle: io.Handle) void {
    // SUBGOAL: Free the descriptor.
    // PRECONDITION: No operation in flight uses the handle.
    // POSTCONDITION: An error of the system is dropped (io.zig, "Invariants").
    _ = linux_io;
    _ = handle;
    @panic("TODO: implement LinuxIo.close");
}

/// Starts `openFile` (io.zig, `startOpen`).
pub fn startOpen(
    linux_io: *LinuxIo,
    completion: *Completion,
    directory: io.Handle,
    name: []const u8,
    callback: OpenCallback,
) void {
    // SUBGOAL: Queue the open on the ring, to complete inside a later `tick`.
    // PRECONDITION: Fewer than `operations_max` operations are in flight. `name` stays unchanged until
    // the callback.
    // POSTCONDITION: The callback gets what `openFile` would answer.
    _ = linux_io;
    _ = completion;
    _ = directory;
    _ = name;
    _ = callback;
    @panic("TODO: implement LinuxIo.startOpen");
}

/// Starts an append of all of `bytes` (io.zig, `startAppend`).
pub fn startAppend(
    linux_io: *LinuxIo,
    completion: *Completion,
    file: io.Handle,
    bytes: []const u8,
    callback: Callback,
) void {
    // SUBGOAL: Queue the write on the ring, and carry on after a short write until every byte landed.
    // PRECONDITION: Fewer than `operations_max` operations are in flight. `file` was opened to append.
    // POSTCONDITION: On success, every byte of `bytes` is at the end of the file, in order.
    // FAILURE: error.IoFailed. A prefix of `bytes` may have landed.
    _ = linux_io;
    _ = completion;
    _ = file;
    _ = bytes;
    _ = callback;
    @panic("TODO: implement LinuxIo.startAppend");
}

/// Starts `flush` (io.zig, `startFlush`).
pub fn startFlush(linux_io: *LinuxIo, completion: *Completion, handle: io.Handle, callback: Callback) void {
    // SUBGOAL: Queue the flush on the ring, to complete inside a later `tick`.
    // PRECONDITION: Fewer than `operations_max` operations are in flight.
    // POSTCONDITION: On success, what the file or directory held when the flush started lasts.
    _ = linux_io;
    _ = completion;
    _ = handle;
    _ = callback;
    @panic("TODO: implement LinuxIo.startFlush");
}

/// Starts `close` (io.zig, `startClose`).
pub fn startClose(linux_io: *LinuxIo, completion: *Completion, file: io.Handle, callback: Callback) void {
    // SUBGOAL: Queue the close on the ring, to complete inside a later `tick` with success.
    // PRECONDITION: Fewer than `operations_max` operations are in flight, and none other uses `file`.
    _ = linux_io;
    _ = completion;
    _ = file;
    _ = callback;
    @panic("TODO: implement LinuxIo.startClose");
}

// Tests. Each test states one claim for you to challenge. The setup and the call are wired. The
// assertion is yours: every test fails with `error.TodoWriteAssertions` until you replace that line.
// Run this file alone through `zig build test`, because it needs the module `uring`. src/root.zig names
// this file on Linux only.
//
// These tests use a real directory under `.zig-cache/tmp`, so they check the system calls and not
// the model. SimIo.zig checks the model.
//
// Not declared, because no test in this process can exercise them:
// - What lasts through a power loss. No test can cut the power.
// - A transient result. The kernel decides when a write is short.

/// Bounds and helpers that the tests below share.
const fixtures = struct {
    const options: Options = .{ .operations_max = 8, .retries_max = 4 };

    /// Ticks enough for every operation of these tests.
    const ticks_max = 64;

    /// The result of one operation for the test that started it.
    const Waiter = struct {
        completion: Completion,
        result: ?io.Error!void,

        fn onDone(completion: *Completion, result: io.Error!void) void {
            // `Completion` has no fields yet, so its alignment is lower than `Waiter`'s and needs `@alignCast`.
            const waiter: *Waiter = @alignCast(@fieldParentPtr("completion", completion));
            waiter.result = result;
        }
    };

    /// Takes the results of a test whose assertions are not written yet, so that the test compiles.
    /// Delete the call together with the `return error.TodoWriteAssertions` line below it.
    fn unasserted(results: anytype) void {
        _ = results;
    }

    /// Accepts the names that end with `.jsonl`.
    fn keepJsonl(name: []const u8) bool {
        return std.mem.endsWith(u8, name, ".jsonl");
    }

    /// The path of `tmp` from the working directory of the test.
    fn path(target: []u8, tmp: *const testing.TmpDir) []const u8 {
        return std.mem.print(target, "{s}/{s}", .{ testing.TmpDir.parent_dir_path, tmp.sub_path }) catch
            @panic("path: buffer too small");
    }
};

// Claim: an append through the ring, then a blocking read of the same file, gives the appended bytes in order.
test "an append lands at the end of the file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_bytes: [256]u8 = undefined;
    const path = fixtures.path(&path_bytes, &tmp);

    var linux_io: LinuxIo = undefined;
    try linux_io.init(testing.allocator, &fixtures.options);
    defer linux_io.deinit(testing.allocator);
    const directory = try linux_io.openDirectory(path, .existing);
    defer linux_io.close(directory);
    const file = try linux_io.openFile(directory, "f.jsonl");
    try linux_io.writeFile(directory, "f.jsonl", "first\n", .process_crash);
    var waiter: fixtures.Waiter = .{ .completion = undefined, .result = null };
    linux_io.startAppend(&waiter.completion, file, "second\n", fixtures.Waiter.onDone);
    for (0..fixtures.ticks_max) |_| {
        if (waiter.result != null) break;
        try linux_io.tick();
    }
    linux_io.close(file);
    var target: [64]u8 = undefined;
    const length = try linux_io.readFile(directory, "f.jsonl", &target);

    // TODO(assert): `waiter.result` succeeded. `length` is 13, and `target` starts with
    // "first\nsecond\n".
    fixtures.unasserted(.{ waiter.result, length, target });
    return error.TodoWriteAssertions;
}

// Claim: listFiles gives only the regular files that keep accepts, and readFile of a missing name is null.
test "listFiles filters, and a missing file reads as null" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_bytes: [256]u8 = undefined;
    const path = fixtures.path(&path_bytes, &tmp);

    var linux_io: LinuxIo = undefined;
    try linux_io.init(testing.allocator, &fixtures.options);
    defer linux_io.deinit(testing.allocator);
    const directory = try linux_io.openDirectory(path, .existing);
    defer linux_io.close(directory);
    try linux_io.writeFile(directory, "doc-1.jsonl", "", .process_crash);
    try linux_io.writeFile(directory, "notes.txt", "", .process_crash);
    var name_bytes: [128]u8 = undefined;
    var names: [4][]const u8 = undefined;
    const count = try linux_io.listFiles(directory, fixtures.keepJsonl, &name_bytes, &names);
    var target: [16]u8 = undefined;
    const missing = try linux_io.readFile(directory, "doc-2.jsonl", &target);

    // TODO(assert): `count` is 1 and `names[0]` is "doc-1.jsonl". `missing` is null.
    fixtures.unasserted(.{ count, names, missing });
    return error.TodoWriteAssertions;
}
