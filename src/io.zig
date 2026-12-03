//! io: the file operations that a JSONL log asks for, and the types that every `Io` shares.
//!
//! Responsibility: state the `Io` contract once, and define its shared types. LinuxIo.zig meets the
//! contract on Linux. SimIo.zig meets it on a simulated file system that a test can fail and crash.
//! jsonl_log.zig is generic over it.
//!
//! The contract. An `Io` type declares these, with the meaning stated here. A name is a file name inside
//! a directory, with no `/`. A handle names an open file or directory of that `Io`.
//!
//! Types, each its own for each `Io`, because the completion holds that `Io`'s private state:
//! - `Completion`: the state of one operation in flight. The caller owns it.
//! - `Callback`, `*const fn (completion: *Completion, result: Error!void) void`.
//! - `OpenCallback`, `*const fn (completion: *Completion, result: Error!Handle) void`.
//!
//! Control plane. Each call blocks the calling thread until it is done. Only a log's `init` and `deinit`
//! call them, so a slow disk stalls an open and never a commit:
//! - `openDirectory(io, path, mode) Error!Handle` opens a directory (`DirectoryMode`).
//! - `listFiles(io, directory, comptime keep, name_bytes, names) ListError!u32` gives the names of the
//!   regular files that `keep` accepts, in no order, as slices of `name_bytes`.
//! - `readFile(io, directory, name, target) ReadError!?u32` reads a whole file into `target` and gives
//!   its length, or null when no file has that name.
//! - `fileSize(io, directory, name) Error!?u64` gives the length of a file, or null when it is missing.
//! - `truncateFile(io, directory, name, length) Error!void` cuts a file to `length` bytes.
//! - `writeFile(io, directory, name, bytes, durability) Error!void` makes the file hold exactly `bytes`,
//!   creating it when it is missing. With `power_loss`, the bytes last when it returns. The name lasts
//!   only after a flush of the directory.
//! - `renameFile(io, directory, from, to) Error!void` gives the file `from` the name `to`, replacing the
//!   file that had it, as one step for every reader.
//! - `removeFile(io, directory, name) Error!void` removes a file. A missing file is not an error.
//! - `openFile(io, directory, name) Error!Handle` opens a file for appending, creating it when it is
//!   missing.
//! - `flush(io, handle) Error!void` makes what the file or directory holds last through a power loss.
//! - `close(io, handle) void` ends a handle.
//!
//! Data plane. Each call starts one operation and returns at once. A commit calls them:
//! - `startOpen(io, completion, directory, name, callback: OpenCallback) void` is `openFile` in flight.
//! - `startAppend(io, completion, file, bytes, callback: Callback) void` writes all of `bytes` at the
//!   end of the file.
//! - `startFlush(io, completion, handle, callback: Callback) void` is `flush` in flight.
//! - `startClose(io, completion, file, callback: Callback) void` is `close` in flight. Its result is
//!   always success.
//!
//! Settlement. One rule for every operation that a data-plane call starts:
//! - It completes exactly once, through its callback, inside a later `tick` of the same `Io`, and never
//!   inside the call that started it.
//! - Until its callback runs, the caller keeps `completion` at one address and leaves the bytes and the
//!   name that it passed unchanged.
//! - A transient failure (an interrupted call, a short write, a full queue) is not a result. The `Io`
//!   retries it, and an operation that makes no progress in `retries_max` attempts in a row fails.
//! - A failed operation changes nothing that the next one depends on, except an append, which may have
//!   written a prefix of its bytes. A caller that gets a failure stops using what the file holds.
//!
//! Invariants:
//! - A failure is `error.IoFailed`, whatever the system said. Every failure of a file is fatal to the log
//!   that sees it, so no caller branches on the cause. `ReadError` and `ListError` add the bounds of the
//!   caller's buffers, which are capacities and not failures of the file system.
//!   ASSUMPTION: one error. A log that must tell a full disk from a broken one needs a second.
//! - A close reports nothing.
//!   ASSUMPTION: on Linux a close error does not undo a write that completed, and a write that must
//!   last is flushed before the close.
//! - One thread uses an `Io`.
//!
//! Non-goals: reading through the data plane (only an open reads), directories inside the storage
//! directory, and cancellation.

/// An open file or directory of one `Io`.
pub const Handle = enum(u32) { _ };

/// What a write must survive before the caller counts it as done, as pi's `fsync: false` and `fsync: true`.
pub const Durability = enum {
    /// A killed process. The operating system still holds what the process wrote.
    process_crash,
    /// A power loss. Only what a flush made last survives.
    power_loss,
};

/// How `openDirectory` treats a directory that is missing.
pub const DirectoryMode = enum {
    /// Opens a directory that exists. A missing one is `error.IoFailed`, as pi's read-only open fails.
    existing,
    /// Creates the directory and every missing parent.
    create,
    /// Creates them as `create` does, and flushes the parent of each directory that it made, so the
    /// names last through a power loss, as pi's open with `fsync` does.
    create_durable,
};

/// Every failure of a file operation.
pub const Error = error{IoFailed};

/// Why `readFile` gave no bytes.
pub const ReadError = error{
    IoFailed,
    /// The file is longer than the caller's `target`.
    FileTooLarge,
};

/// Why `listFiles` gave no names.
pub const ListError = error{
    IoFailed,
    /// The names that `keep` accepts do not fit `names` or `name_bytes`.
    TooManyFiles,
};
