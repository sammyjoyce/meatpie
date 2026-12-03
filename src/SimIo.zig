//! SimIo: the `Io` contract (io.zig) on a simulated file system in memory, for tests.
//!
//! Responsibility: give a JSONL log the operations that LinuxIo gives, deterministic from a seed, and
//! let a test fail an operation, kill the process, cut the power, and look at or change the files
//! between two steps.
//!
//! The model:
//! - Every file and every name has two states. One is what a process sees, and one is what lasts
//!   through a power loss. An operation changes what a process sees when it completes. A flush of a
//!   file makes its bytes last. A flush of a directory makes its creations, renames and removals last.
//! - A directory path is one name in one root, and a directory lasts once it exists.
//!   ASSUMPTION: no tree of directories. A JSONL log uses one directory, and the flush of a new
//!   directory's parent has nothing to model.
//! - A data-plane operation completes only inside `tick`. Among the operations that are ready, the seed
//!   picks which completes first.
//! - A crash ends every operation in flight without its callback, and makes every handle invalid. A
//!   test then drops the storage that held them and opens a new one.
//!
//! Ownership: `init` allocates every byte from `Options`, and `deinit` frees it. No other call
//! allocates. A file or a name past a bound of `Options` fails its operation with `IoFailed`.
//!
//! Invariants:
//! - The same seed and the same calls give the same files, the same order of callbacks and the same
//!   states after a crash.
//! - Callbacks run only inside `tick`. A control-plane call completes before it returns.
//! - One thread uses a SimIo.
//!
//! Non-goals: speed, permissions, file kinds other than regular files and directories, and reads
//! through the data plane.

// Fields: yours. They go here, above the declarations: this project puts a struct's fields first.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const io = @import("io.zig");

/// The bounds of one simulation, and its seed.
pub const Options = struct {
    /// Picks the order of ready operations, the prefixes that a crash keeps, and the damage it does.
    seed: u64,
    directories_max: u32,
    /// Files of all directories together, a replacement and its target counted apart.
    files_max: u32,
    /// Bytes of one file.
    file_bytes_max: u32,
    /// Data-plane operations in flight at once.
    operations_max: u32,
    /// Handles open at once.
    handles_max: u32,
};

/// The state of one data-plane operation while it is in flight.
pub const Completion = struct {
    // Fields: yours.
};

pub const Callback = *const fn (completion: *Completion, result: io.Error!void) void;
pub const OpenCallback = *const fn (completion: *Completion, result: io.Error!io.Handle) void;

/// What `tick` did.
pub const Tick = enum {
    /// One operation completed, and its callback ran.
    completed,
    /// No operation was in flight.
    idle,
};

/// What a crash keeps.
pub const Crash = enum {
    /// A killed process. An append in flight lands as a prefix of its bytes that the seed picks, which
    /// may be empty or whole. Everything that completed stays, lasting or not.
    process,
    /// A power loss after `process`. Every file and name returns to what lasts, except that each file
    /// keeps a prefix, that the seed picks, of the bytes appended since its last flush.
    power_loss_prefix,
    /// As `power_loss_prefix`, except that the kept bytes of a file may hold runs of zero bytes, as a
    /// disk that writes a file's length before its data leaves them.
    power_loss_torn,
};

/// The kinds of operation that `failNext` can fail. Each names the control-plane and data-plane calls
/// that do it. A close never fails.
pub const Operation = enum { open, list, read, stat, truncate, write, rename, remove, append, flush };

/// A test's code that runs inside a SimIo call, to play another process between two steps.
pub const Hook = struct {
    context: *anyopaque,
    /// Runs after each `readFile` that found its file, before `readFile` returns, with the file's name.
    /// It may call the control plane of the same SimIo.
    after_read: *const fn (context: *anyopaque, sim_io: *SimIo, name: []const u8) void,
};

const SimIo = @This();

/// Makes an empty simulation with fixed bounds.
pub fn init(sim_io: *SimIo, gpa: Allocator, options: *const Options) error{OutOfMemory}!void {
    // SUBGOAL: Take every byte that the simulation will use, now.
    // PRECONDITION: Every bound in `options` is above zero.
    // FAILURE: error.OutOfMemory leaves nothing allocated.

    // SUBGOAL: Start with no directory, no handle, no operation and no hook.
    _ = sim_io;
    _ = gpa;
    _ = options;
    @panic("TODO: implement SimIo.init");
}

/// Frees what `init` allocated.
pub fn deinit(sim_io: *SimIo, gpa: Allocator) void {
    // SUBGOAL: Release everything, and make a later use fail loudly in a safe build.
    // PRECONDITION: No operation is in flight. Handles may still be open, because a crash leaves them.
    _ = sim_io;
    _ = gpa;
    @panic("TODO: implement SimIo.deinit");
}

/// Completes one ready operation and runs its callback.
pub fn tick(sim_io: *SimIo) Tick {
    // SUBGOAL: Complete the operation that the seed picks among those in flight.
    // POSTCONDITION: Its effect is what a process sees from now on, and its callback ran once.
    // POSTCONDITION: `idle` exactly when no operation was in flight. Nothing changed then.
    // FAILURE: An operation that `failNext` marked completes with error.IoFailed. An append that fails
    // has written a prefix of its bytes that the seed picks.
    _ = sim_io;
    @panic("TODO: implement SimIo.tick");
}

/// How many data-plane operations are in flight.
pub fn operationsInFlight(sim_io: *const SimIo) u32 {
    // SUBGOAL: Let a test check that a caller waited for every operation that it started.
    _ = sim_io;
    @panic("TODO: implement SimIo.operationsInFlight");
}

/// Ends the simulated process, and with a power loss also what did not last.
pub fn crash(sim_io: *SimIo, kind: Crash) void {
    // SUBGOAL: Leave the files that `kind` leaves (`Crash`).
    // POSTCONDITION: No operation is in flight and no callback of one will run. Every handle is
    // invalid.

    // SUBGOAL: Leave what lasts as a real system leaves it.
    // POSTCONDITION: After a power loss, every file and name lasts as it is. After `process`, what
    // lasts does not change, so a later power loss can still take what the killed process did not
    // flush.
    _ = sim_io;
    _ = kind;
    @panic("TODO: implement SimIo.crash");
}

/// Makes the next `count` operations of `operation` fail with `IoFailed`.
pub fn failNext(sim_io: *SimIo, operation: Operation, count: u32) void {
    // SUBGOAL: Mark operations to fail, in the order that they start, in both planes.
    // POSTCONDITION: A later call for the same `operation` replaces what is left of this count.
    _ = sim_io;
    _ = operation;
    _ = count;
    @panic("TODO: implement SimIo.failNext");
}

/// Runs `hook` inside later calls, or none with null.
pub fn setHook(sim_io: *SimIo, hook: ?Hook) void {
    // SUBGOAL: Let a test act as another process between two steps of an open.
    // INVARIANT: A hook's own calls do not run the hook.
    _ = sim_io;
    _ = hook;
    @panic("TODO: implement SimIo.setHook");
}

/// Copies the files of the simulated directory `path`, as a process sees them, into `target`.
pub fn exportDirectory(sim_io: *SimIo, path: []const u8, std_io: std.Io, target: std.Io.Dir) io.Error!void {
    // SUBGOAL: Give a check that needs pi a directory on disk.
    // PRECONDITION: The directory exists in the simulation.
    // POSTCONDITION: `target` holds a file for each file of the directory, with the same name and bytes.
    // FAILURE: error.IoFailed when a file of `target` cannot be written.
    _ = sim_io;
    _ = path;
    _ = std_io;
    _ = target;
    @panic("TODO: implement SimIo.exportDirectory");
}

/// Copies the regular files of `source` into the simulated directory `path`, as lasting files.
pub fn importDirectory(
    sim_io: *SimIo,
    path: []const u8,
    std_io: std.Io,
    source: std.Io.Dir,
) io.Error!void {
    // SUBGOAL: Let a test start from a directory that pi wrote, crash states included.
    // POSTCONDITION: The directory exists in the simulation and holds each regular file of `source`,
    // with the same name and bytes, lasting.
    // FAILURE: error.IoFailed when a file cannot be read, or the files pass a bound of `Options`.
    _ = sim_io;
    _ = path;
    _ = std_io;
    _ = source;
    @panic("TODO: implement SimIo.importDirectory");
}

/// Opens or makes the directory `path` (io.zig, `openDirectory`).
pub fn openDirectory(sim_io: *SimIo, path: []const u8, mode: io.DirectoryMode) io.Error!io.Handle {
    // SUBGOAL: Answer a handle of the directory as `mode` asks.
    // POSTCONDITION: `create` and `create_durable` make a missing directory, and it lasts.
    // FAILURE: error.IoFailed for `existing` on a missing directory, past `directories_max` or
    // `handles_max`, or when `failNext(.open, ...)` marked it.
    _ = sim_io;
    _ = path;
    _ = mode;
    @panic("TODO: implement SimIo.openDirectory");
}

/// The names of the files that `keep` accepts (io.zig, `listFiles`).
pub fn listFiles(
    sim_io: *SimIo,
    directory: io.Handle,
    comptime keep: fn (name: []const u8) bool,
    name_bytes: []u8,
    names: [][]const u8,
) io.ListError!u32 {
    // SUBGOAL: List what a process sees, in an order that the seed picks.
    // POSTCONDITION: The result counts the names in `names`. Each is a slice of `name_bytes`.
    // FAILURE: error.TooManyFiles when the names do not fit. error.IoFailed when `failNext(.list, ...)`
    // marked it.
    _ = sim_io;
    _ = directory;
    _ = keep;
    _ = name_bytes;
    _ = names;
    @panic("TODO: implement SimIo.listFiles");
}

/// Reads a whole file into `target` (io.zig, `readFile`).
pub fn readFile(sim_io: *SimIo, directory: io.Handle, name: []const u8, target: []u8) io.ReadError!?u32 {
    // SUBGOAL: Give the bytes that a process sees.
    // POSTCONDITION: Null when no file has the name. Otherwise the hook ran, after the read.
    // FAILURE: error.FileTooLarge when the file is longer than `target`. error.IoFailed when
    // `failNext(.read, ...)` marked it.
    _ = sim_io;
    _ = directory;
    _ = name;
    _ = target;
    @panic("TODO: implement SimIo.readFile");
}

/// The length of a file, or null (io.zig, `fileSize`).
pub fn fileSize(sim_io: *SimIo, directory: io.Handle, name: []const u8) io.Error!?u64 {
    // SUBGOAL: Give the length that a process sees.
    // FAILURE: error.IoFailed when `failNext(.stat, ...)` marked it.
    _ = sim_io;
    _ = directory;
    _ = name;
    @panic("TODO: implement SimIo.fileSize");
}

/// Cuts a file to `length` bytes (io.zig, `truncateFile`).
pub fn truncateFile(sim_io: *SimIo, directory: io.Handle, name: []const u8, length: u64) io.Error!void {
    // SUBGOAL: Shorten what a process sees. A flush of the file makes the cut last.
    // PRECONDITION: The file exists and is at least `length` bytes long.
    // FAILURE: error.IoFailed when `failNext(.truncate, ...)` marked it.
    _ = sim_io;
    _ = directory;
    _ = name;
    _ = length;
    @panic("TODO: implement SimIo.truncateFile");
}

/// Makes a file hold exactly `bytes` (io.zig, `writeFile`).
pub fn writeFile(
    sim_io: *SimIo,
    directory: io.Handle,
    name: []const u8,
    bytes: []const u8,
    durability: io.Durability,
) io.Error!void {
    // SUBGOAL: Replace what a process sees of the file, made when it is missing.
    // POSTCONDITION: With `power_loss`, the bytes last. A new name lasts only after a flush of the
    // directory.
    // FAILURE: error.IoFailed past `files_max` or `file_bytes_max`, or when `failNext(.write, ...)`
    // marked it.
    _ = sim_io;
    _ = directory;
    _ = name;
    _ = bytes;
    _ = durability;
    @panic("TODO: implement SimIo.writeFile");
}

/// Gives the file `from` the name `to` (io.zig, `renameFile`).
pub fn renameFile(sim_io: *SimIo, directory: io.Handle, from: []const u8, to: []const u8) io.Error!void {
    // SUBGOAL: Move the name in one step for every reader. A flush of the directory makes it last.
    // PRECONDITION: The file `from` exists.
    // FAILURE: error.IoFailed when `failNext(.rename, ...)` marked it.
    _ = sim_io;
    _ = directory;
    _ = from;
    _ = to;
    @panic("TODO: implement SimIo.renameFile");
}

/// Removes a file (io.zig, `removeFile`).
pub fn removeFile(sim_io: *SimIo, directory: io.Handle, name: []const u8) io.Error!void {
    // SUBGOAL: Remove the name. A flush of the directory makes the removal last.
    // POSTCONDITION: A missing file is not an error.
    // FAILURE: error.IoFailed when `failNext(.remove, ...)` marked it.
    _ = sim_io;
    _ = directory;
    _ = name;
    @panic("TODO: implement SimIo.removeFile");
}

/// Opens a file for appending, made when it is missing (io.zig, `openFile`).
pub fn openFile(sim_io: *SimIo, directory: io.Handle, name: []const u8) io.Error!io.Handle {
    // SUBGOAL: Answer a handle that appends at the end of the file.
    // POSTCONDITION: A file that this call made is empty, and its name lasts only after a flush of the
    // directory.
    // FAILURE: error.IoFailed past `files_max` or `handles_max`, or when `failNext(.open, ...)` marked it.
    _ = sim_io;
    _ = directory;
    _ = name;
    @panic("TODO: implement SimIo.openFile");
}

/// Makes what a file or directory holds last (io.zig, `flush`).
pub fn flush(sim_io: *SimIo, handle: io.Handle) io.Error!void {
    // SUBGOAL: Make the bytes of a file, or the names of a directory, last as a process sees them.
    // FAILURE: error.IoFailed when `failNext(.flush, ...)` marked it. Nothing new lasts then.
    _ = sim_io;
    _ = handle;
    @panic("TODO: implement SimIo.flush");
}

/// Ends a handle (io.zig, `close`).
pub fn close(sim_io: *SimIo, handle: io.Handle) void {
    // SUBGOAL: Free the handle's slot. What the file holds does not change.
    // PRECONDITION: The handle is open, and no operation in flight uses it.
    _ = sim_io;
    _ = handle;
    @panic("TODO: implement SimIo.close");
}

/// Starts `openFile` (io.zig, `startOpen`).
pub fn startOpen(
    sim_io: *SimIo,
    completion: *Completion,
    directory: io.Handle,
    name: []const u8,
    callback: OpenCallback,
) void {
    // SUBGOAL: Queue the open, to complete inside a later `tick`.
    // PRECONDITION: Fewer than `operations_max` operations are in flight.
    // POSTCONDITION: The callback gets what `openFile` would answer when the operation completes.
    _ = sim_io;
    _ = completion;
    _ = directory;
    _ = name;
    _ = callback;
    @panic("TODO: implement SimIo.startOpen");
}

/// Starts an append of all of `bytes` (io.zig, `startAppend`).
pub fn startAppend(
    sim_io: *SimIo,
    completion: *Completion,
    file: io.Handle,
    bytes: []const u8,
    callback: Callback,
) void {
    // SUBGOAL: Queue the append, to complete inside a later `tick`.
    // PRECONDITION: Fewer than `operations_max` operations are in flight. `file` was opened to append.
    // POSTCONDITION: On success, a process sees `bytes` at the end of the file. They last only after a
    // flush of the file.
    // FAILURE: error.IoFailed past `file_bytes_max`, or when `failNext(.append, ...)` marked it.
    _ = sim_io;
    _ = completion;
    _ = file;
    _ = bytes;
    _ = callback;
    @panic("TODO: implement SimIo.startAppend");
}

/// Starts `flush` (io.zig, `startFlush`).
pub fn startFlush(sim_io: *SimIo, completion: *Completion, handle: io.Handle, callback: Callback) void {
    // SUBGOAL: Queue the flush, to complete inside a later `tick`.
    // PRECONDITION: Fewer than `operations_max` operations are in flight.
    // POSTCONDITION: What lasts is what a process saw when the flush completed, not when it started.
    _ = sim_io;
    _ = completion;
    _ = handle;
    _ = callback;
    @panic("TODO: implement SimIo.startFlush");
}

/// Starts `close` (io.zig, `startClose`).
pub fn startClose(sim_io: *SimIo, completion: *Completion, file: io.Handle, callback: Callback) void {
    // SUBGOAL: Queue the close, to complete inside a later `tick` with success.
    // PRECONDITION: Fewer than `operations_max` operations are in flight, and none other uses `file`.
    _ = sim_io;
    _ = completion;
    _ = file;
    _ = callback;
    @panic("TODO: implement SimIo.startClose");
}

// Tests. Each test states one claim for you to challenge. The setup and the call are wired. The
// assertion is yours: every test fails with `error.TodoWriteAssertions` until you replace that line.
// Run this file alone with `zig test src/SimIo.zig`. `zig build test` runs it with the others,
// because src/root.zig names this file.
//
// These tests pin the model. A JSONL test that passes on a model that is wrong proves nothing.
//
// Not declared, because no test in this process can exercise them:
// - That the model matches a real disk. It is the model that pi's spec assumes (spec section 11.3).

/// Bounds and helpers that the tests below share.
const fixtures = struct {
    const options: Options = .{
        .seed = 7,
        .directories_max = 2,
        .files_max = 8,
        .file_bytes_max = 1024,
        .operations_max = 8,
        .handles_max = 8,
    };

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

    /// Ticks until `sim_io` is idle, at most `ticks_max` times.
    fn drain(sim_io: *SimIo) void {
        for (0..ticks_max) |_| {
            if (sim_io.tick() == .idle) break;
        }
    }

    /// Appends `bytes` to `file` and ticks until the append completed.
    fn append(sim_io: *SimIo, file: io.Handle, bytes: []const u8) ?io.Error!void {
        var waiter: Waiter = .{ .completion = undefined, .result = null };
        sim_io.startAppend(&waiter.completion, file, bytes, Waiter.onDone);
        drain(sim_io);
        return waiter.result;
    }
};

// Claim: after a power loss, an append that a flush covered is kept, and one after the flush is cut to a prefix.
test "a power loss keeps what a flush made last" {
    var sim_io: SimIo = undefined;
    try sim_io.init(testing.allocator, &fixtures.options);
    defer sim_io.deinit(testing.allocator);

    const directory = try sim_io.openDirectory("d", .create);
    const file = try sim_io.openFile(directory, "f");
    try sim_io.flush(directory);
    const appended_first = fixtures.append(&sim_io, file, "first\n");
    try sim_io.flush(file);
    const appended_second = fixtures.append(&sim_io, file, "second\n");
    sim_io.crash(.power_loss_prefix);
    const after = try sim_io.openDirectory("d", .existing);
    var target: [64]u8 = undefined;
    const length = try sim_io.readFile(after, "f", &target);

    // TODO(assert): both appends succeeded. `length` is at least 6 and at most 13, and the first 6
    // bytes of `target` are "first\n". Pin the length that seed 7 gives.
    fixtures.unasserted(.{ appended_first, appended_second, length, target });
    return error.TodoWriteAssertions;
}

// Claim: after a power loss, a file made since its directory's last flush is gone, though its bytes were flushed.
test "a name lasts only after a flush of its directory" {
    var sim_io: SimIo = undefined;
    try sim_io.init(testing.allocator, &fixtures.options);
    defer sim_io.deinit(testing.allocator);

    const directory = try sim_io.openDirectory("d", .create);
    const file = try sim_io.openFile(directory, "new");
    _ = fixtures.append(&sim_io, file, "bytes\n");
    try sim_io.flush(file);
    sim_io.crash(.power_loss_prefix);
    const after = try sim_io.openDirectory("d", .existing);
    const size = try sim_io.fileSize(after, "new");

    // TODO(assert): `size` is null.
    fixtures.unasserted(.{size});
    return error.TodoWriteAssertions;
}

// Claim: a process crash keeps every completed append, flushed or not, and runs no callback of one in flight.
test "a process crash keeps what completed" {
    var sim_io: SimIo = undefined;
    try sim_io.init(testing.allocator, &fixtures.options);
    defer sim_io.deinit(testing.allocator);

    const directory = try sim_io.openDirectory("d", .create);
    const file = try sim_io.openFile(directory, "f");
    _ = fixtures.append(&sim_io, file, "kept\n");
    var waiter: fixtures.Waiter = .{ .completion = undefined, .result = null };
    sim_io.startAppend(&waiter.completion, file, "in flight\n", fixtures.Waiter.onDone);
    sim_io.crash(.process);
    const in_flight = sim_io.operationsInFlight();
    const after = try sim_io.openDirectory("d", .existing);
    var target: [64]u8 = undefined;
    const length = try sim_io.readFile(after, "f", &target);

    // TODO(assert): `waiter.result` is null and `in_flight` is 0. The first 5 bytes of `target` are
    // "kept\n", and `length` is between 5 and 15.
    fixtures.unasserted(.{ waiter.result, in_flight, length, target });
    return error.TodoWriteAssertions;
}

// Claim: no callback runs inside the call that starts an operation, only inside a tick.
test "callbacks run only inside tick" {
    var sim_io: SimIo = undefined;
    try sim_io.init(testing.allocator, &fixtures.options);
    defer sim_io.deinit(testing.allocator);

    const directory = try sim_io.openDirectory("d", .create);
    const file = try sim_io.openFile(directory, "f");
    var waiter: fixtures.Waiter = .{ .completion = undefined, .result = null };
    sim_io.startFlush(&waiter.completion, file, fixtures.Waiter.onDone);
    const result_at_start = waiter.result;
    const ticked = sim_io.tick();
    const result_after_tick = waiter.result;
    const ticked_idle = sim_io.tick();

    // TODO(assert): `result_at_start` is null. `ticked` is `completed`, and `result_after_tick`
    // succeeded. `ticked_idle` is `idle`.
    fixtures.unasserted(.{ result_at_start, ticked, result_after_tick, ticked_idle });
    return error.TodoWriteAssertions;
}

// Claim: failNext(.append, 1) fails exactly the next append with IoFailed, and the one after it succeeds.
test "an injected failure fails one operation" {
    var sim_io: SimIo = undefined;
    try sim_io.init(testing.allocator, &fixtures.options);
    defer sim_io.deinit(testing.allocator);

    const directory = try sim_io.openDirectory("d", .create);
    const file = try sim_io.openFile(directory, "f");
    sim_io.failNext(.append, 1);
    const failed = fixtures.append(&sim_io, file, "lost\n");
    const succeeded = fixtures.append(&sim_io, file, "kept\n");

    // TODO(assert): `failed` is error.IoFailed and `succeeded` succeeded. Decide whether the failed
    // append may leave a prefix, as the contract allows, and what the file holds then.
    fixtures.unasserted(.{ failed, succeeded });
    return error.TodoWriteAssertions;
}
