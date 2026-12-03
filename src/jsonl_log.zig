//! jsonl_log: the log that keeps pi's JSONL directory, generic over the `Io` that does its file
//! operations (io.zig).
//!
//! Responsibility: at open, read the directory, hand storage the batches that it holds by pi's rules
//! (jsonl.zig, `Plan`), and repair it as pi's writable open does. At each publish, write the staged
//! batches to pi's files in pi's order, and report once they are written. The format and the rules of
//! recovery are in jsonl.zig. This file orders the I/O.
//!
//! Ownership:
//! - `init` allocates once. It takes the buffer of staged lines (`jsonl.linesBytesMax` of the storage's
//!   commit bounds), a completion and a name buffer for each sidecar that one commit can touch
//!   (`commit_writes_max`), and the set of sidecar names that last. `deinit` frees them.
//! - The open also allocates the buffers of recovery (`recovery_file_bytes_max`, `recovery_files_max`,
//!   `recovery_plan_bytes_max`), and frees them before `init` returns. No other call allocates.
//! - The caller owns the `Io`, ticks it, and keeps it alive until after `deinit`.
//! - The log holds the directory and `main.jsonl` open from `init` to `deinit`. A publish holds each
//!   sidecar that it touches open until it reports.
//! - `Options.directory` is read during `init` only.
//!
//! Publish order, pi's `append` (spec section 11.3):
//! - Every sidecar record of every staged batch reaches its file before any marker of the publish is
//!   written. Inside one file, records come in (seq, ordinal) order.
//! - With `power_loss`, every sidecar that the publish touched is flushed, and then the directory is
//!   flushed when the name of such a sidecar has not lasted yet, before any marker is written.
//! - The markers of the staged batches reach `main.jsonl` in seq order.
//! - With `power_loss`, `main.jsonl` is flushed before the callback. pi does not flush it here, so a
//!   pi writer can lose a commit that it reported, and this log cannot restore it. Operator decision of
//!   2026-12-02.
//! - The callback runs after every operation of the publish completed and every sidecar is closed.
//!
//! Open, pi's `open` and `recover`:
//! - A writable open makes the directory when it is missing. A read-only open creates nothing and
//!   writes nothing.
//! - It reads `main.jsonl` before it lists and reads the sidecars, so while no writer reclaims, every
//!   record that the markers it read confirm is in the sidecars it reads.
//! - Storage gets each recovered batch at its seq, through `storage.Recovery`.
//! - A read-only open whose recovery fails as corrupt while `main.jsonl` changed size starts over, up
//!   to `jsonl.read_only_open_attempts_max` attempts in all.
//! - A writable open changes no file before its recovery succeeds. Then it leaves the directory as
//!   pi's open leaves it. No line is torn, no tail is unconfirmed, no `.reclaim` file remains, and each
//!   sidecar is as `jsonl.Plan.repairOf` says.
//!
//! Guarantees:
//! - `process_crash`: a batch that a callback reported stored survives a killed process, for this log
//!   and for pi. A kill during a publish leaves a directory that both recover to a prefix of its batches.
//! - `power_loss`: the same through a power loss after the callback. A power loss during a publish can
//!   leave an append that was not flushed with damage inside the file. pi and this log then both refuse
//!   the directory as corrupt, because pi's format has no check that tells damage from data.
//! - A viewer, pi's or this log's, sees a state that was stored, or starts over by pi's rule. That rule
//!   compares only the size of `main.jsonl`. A writable open that cuts a torn line and then appends a
//!   marker of the same length between a viewer's reads can make the viewer fail as corrupt. This log
//!   keeps pi's rule.
//!
//! Non-goals: reclamation during a commit (pi reclaims after each commit, and this log only at a
//! writable open, so sidecars grow until the next one, by operator decision of 2026-12-02), locks between
//! processes (pi takes none and ignores other names), compaction of `main.jsonl`, and directories
//! inside the storage directory.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const io = @import("io.zig");
const jsonl = @import("jsonl.zig");
const storage = @import("storage.zig");
const SimIo = @import("SimIo.zig");

/// Whether an open may write, as pi's `readOnly: false` and `readOnly: true`.
pub const Access = enum {
    /// Creates, repairs and commits.
    read_write,
    /// Reads the state that was stored at open. A commit is a caller's mistake.
    read_only,
};

/// The log over the `Io` type `Io` (io.zig, "The contract").
pub fn JsonlLogType(comptime Io: type) type {
    return struct {
        // Fields: yours. They go here, above the declarations: this project puts a struct's fields first.

        /// How to open the directory, and the bounds of recovery.
        pub const Options = struct {
            /// Owned by the caller, alive until after `deinit`.
            io: *Io,
            /// The path of the storage directory. Read during `init` only.
            directory: []const u8,
            access: Access,
            durability: io.Durability,
            /// Bytes of `main.jsonl` and every sidecar together that one open reads.
            recovery_file_bytes_max: u32,
            /// Names that one open lists, counting sidecars, replacements and refused names.
            recovery_files_max: u32,
            /// Bytes of the tables of `jsonl.Plan` for one open.
            recovery_plan_bytes_max: u32,
        };

        /// Why an open fails. Nothing stays allocated and no handle stays open.
        pub const OpenError = error{
            OutOfMemory,
            /// The files break pi's format, or a rule of pi's recovery.
            Corrupt,
            /// The files are pi's and pass a bound of this port or of storage.
            StorageFull,
            /// A file operation failed.
            IoFailed,
        };

        /// The state of one publish while it is in flight. The caller keeps it at one address until the
        /// callback runs.
        pub const Publish = struct {
            // Fields: yours.
        };

        /// Runs once for each publish, from inside the caller's `tick` of the `Io`.
        pub const PublishCallback = *const fn (publish: *Publish, result: io.Error!void) void;

        /// ziglint rule Z022 names the `@This()` of a type that a function returns `Self`.
        const Self = @This();

        /// Opens the directory and hands storage every batch that it holds.
        pub fn init(
            log: *Self,
            gpa: Allocator,
            options: *const Options,
            storage_options: *const storage.Options,
            recovery: storage.Recovery,
        ) OpenError!void {
            // SUBGOAL: Take every byte that the log will use after the open, now.
            // PRECONDITION: Every bound in `options` is above zero.
            // INVARIANT: The staged lines of every commit that storage keeps inside its commit bounds
            // fit, so `stage` cannot fail.
            // FAILURE: error.OutOfMemory leaves nothing allocated.

            // SUBGOAL: Open the directory as `access` and `durability` ask.
            // POSTCONDITION: A writable open has made a missing directory, with `create_durable` for
            // `power_loss`. A read-only open of a missing directory fails with error.IoFailed, as pi's.

            // SUBGOAL: Recover the directory (`recover`), which also repairs a writable one.
            // POSTCONDITION: Storage holds every batch that pi's open of this directory recovers.

            // SUBGOAL: Be ready to publish.
            // POSTCONDITION: A writable log holds `main.jsonl` open for appending, made when it was
            // missing. A read-only log holds no file open.
            // FAILURE: Any error leaves nothing allocated and no handle open. What storage got from
            // `recovery` is storage's to free.
            _ = log;
            _ = gpa;
            _ = options;
            _ = storage_options;
            _ = recovery;
            @panic("TODO: implement JsonlLogType.init");
        }

        /// Closes the directory and `main.jsonl`, and frees what `init` allocated.
        pub fn deinit(log: *Self, gpa: Allocator) void {
            // SUBGOAL: Release every handle and every byte, and make a later use fail loudly in a safe
            // build.
            // PRECONDITION: No publish is in flight. A publish that reported `IoFailed` is not.
            _ = log;
            _ = gpa;
            @panic("TODO: implement JsonlLogType.deinit");
        }

        /// Copies the lines of one applied batch, to write at the next publish.
        pub fn stage(log: *Self, seq: storage.Seq, writes: []const storage.LogWrite) void {
            // SUBGOAL: Keep the batch's marker and sidecar records as pi writes them
            // (`jsonl.writeMarker`, `jsonl.writeRecord`).
            // PRECONDITION: The log is writable, no publish is in flight, and no publish failed.
            // PRECONDITION: `seq` is above the seq of every batch staged before. The batches staged
            // since the last publish stay inside the storage's commit bounds.
            // POSTCONDITION: Nothing of `writes` is kept. Nothing is written to a file yet.
            _ = log;
            _ = seq;
            _ = writes;
            @panic("TODO: implement JsonlLogType.stage");
        }

        /// Writes every staged batch to pi's files in pi's order, and reports through `callback`.
        pub fn publish(log: *Self, completion: *Publish, callback: PublishCallback) void {
            // SUBGOAL: Put every sidecar record where pi puts it before any marker.
            // PRECONDITION: A batch is staged and no publish is in flight.
            // INVARIANT: The order of the file header, "Publish order". At most one operation for each
            // touched sidecar, and one for the directory or `main.jsonl`, is in flight at once.

            // SUBGOAL: With `power_loss`, make the sidecars and their names last before any marker.

            // SUBGOAL: Append the markers in seq order, and with `power_loss` make them last.
            // POSTCONDITION: A torn append of the markers leaves a prefix of whole markers and a torn
            // final line, which every reader drops.

            // SUBGOAL: Report once, after every operation completed and every sidecar is closed.
            // POSTCONDITION: `callback` runs once, inside a `tick` of the `Io`, never before this
            // returns. On success, nothing stays staged.
            // FAILURE: An operation that fails starts no later operation of this publish. The callback
            // gets error.IoFailed once every operation in flight completed. Only `deinit` is legal on
            // the log from then on.
            _ = log;
            _ = completion;
            _ = callback;
            @panic("TODO: implement JsonlLogType.publish");
        }

        /// Reads the files and hands storage each batch that they hold.
        fn recover(log: *Self, gpa: Allocator, recovery: storage.Recovery) OpenError!void {
            // SUBGOAL: Read `main.jsonl`, then list and read the sidecars, inside the bounds of
            // recovery.
            // POSTCONDITION: A missing `main.jsonl` reads as empty, as pi's does.
            // FAILURE: error.StorageFull when the files pass `recovery_file_bytes_max` or the names
            // pass `recovery_files_max`. error.Corrupt for a `sidecar_id_unsafe` name.

            // SUBGOAL: Plan by pi's rules, and hand storage each batch in seq order.
            // FAILURE: The errors of `jsonl.Plan.init` and of `recovery.apply_batch`.

            // SUBGOAL: Start over when a read-only open raced a writer.
            // INVARIANT: Only a read-only open starts over, only after error.Corrupt, only when the size
            // of `main.jsonl` differs from what it read, and at most
            // `jsonl.read_only_open_attempts_max` attempts in all. `recovery.reset` comes before each
            // new attempt.

            // SUBGOAL: Repair a writable directory (`repair`) while the bytes that it read are held.
            // INVARIANT: A replacement is a range of the sidecar as the open read it (`jsonl.Plan`).
            // POSTCONDITION: The buffers of recovery are freed when this returns.
            _ = log;
            _ = gpa;
            _ = recovery;
            @panic("TODO: implement JsonlLogType.recover");
        }

        /// Leaves a writable directory as pi's open leaves it.
        fn repair(
            log: *Self,
            plan: *const jsonl.Plan,
            main: []const u8,
            sidecars: []const jsonl.Plan.File,
        ) OpenError!void {
            // SUBGOAL: Remove every `.reclaim` file, cut the torn final line of `main`, and give each
            // file of `sidecars` the action of `plan.repairOf`.
            // PRECONDITION: The log is writable, recovery succeeded, and `main` and `sidecars` are the
            // bytes that `plan` was made from.

            // SUBGOAL: With `power_loss`, give the directory a state that lasts before anything is
            // destroyed.
            // INVARIANT: Before the first record is removed or replaced, every sidecar that the open
            // keeps, `main.jsonl` and the directory are flushed. So the markers that allow a
            // reclamation last before it, and so does what an earlier writer left unflushed. pi
            // flushes only `main.jsonl` and the directory.
            // INVARIANT: A replacement's bytes last before its rename. The directory is flushed after
            // the last name changes.
            // POSTCONDITION: Every name in the directory lasts, so a later publish flushes the
            // directory only for a new sidecar.

            // SUBGOAL: Leave a directory that opens at every point of the repair.
            // FAILURE: error.IoFailed fails the open. Each step leaves a directory that pi and this log
            // recover to the same state, because each step only drops what no marker needs.
            _ = log;
            _ = plan;
            _ = main;
            _ = sidecars;
            @panic("TODO: implement JsonlLogType.repair");
        }
    };
}

// Tests. Each test states one claim for you to challenge. The setup and the call are wired. The
// assertion is yours: every test fails with `error.TodoWriteAssertions` until you replace that line.
// Run this file alone with `zig test src/jsonl_log.zig`. `zig build test` runs it with the others,
// because src/root.zig names this file.
//
// Every test runs over SimIo, so a crash is a call and the result does not depend on the disk. A
// simulated process holds its storage in an arena, so a crash that drops the storage leaks nothing.
//
// Not declared, because no test in this process can exercise them:
// - That pi opens what this log wrote, and this log opens what pi wrote. The parity driver's
//   cross-open check tests that. `SimIo.exportDirectory` and `SimIo.importDirectory` move a
//   directory between the simulation and the disk for a check that needs pi.
// - A PRECONDITION that does not hold, such as a commit on a read-only open. Each is a caller's
//   mistake.

/// Options, records and helpers that the tests below share.
const fixtures = struct {
    const JsonlLog = JsonlLogType(SimIo);
    const JsonlStorage = storage.StorageType(JsonlLog);

    /// The path of the storage directory inside the simulation.
    const directory = "storage";

    const sim_options: SimIo.Options = .{
        .seed = 42,
        .directories_max = 2,
        .files_max = 16,
        .file_bytes_max = 16 * 1024,
        .operations_max = 32,
        .handles_max = 32,
    };

    const storage_options: storage.Options = .{
        .record_count_max = 16,
        .revision_count_max = 16,
        .content_bytes_max = 4096,
        .document_bytes_max = 256,
        .replay_scratch_bytes_max = 4096,
        .commit_writes_max = 16,
        .commit_bytes_max = 4096,
    };

    /// Ticks enough for every publish of these tests.
    const ticks_max = 1024;

    const conversation_root =
        \\{"id":1}
    ;
    const entry_2 =
        \\{"id":2,"conversationId":1,"kind":"note","data":{"text":"two"}}
    ;
    const entry_3 =
        \\{"id":3,"conversationId":1,"kind":"note","data":{"text":"three"}}
    ;
    const task_4_pending =
        \\{"id":4,"conversationId":1,"kind":"test.task","state":{"status":"pending"},"background":false,
    ++
        \\"abortRequested":false}
    ;
    const document_6_record =
        \\{"id":6,"kind":"settings","scope":{"kind":"session"}}
    ;
    const value_first =
        \\{"n":1}
    ;

    const entry_id_2: storage.EntryId = @fromBackingInt(@as(storage.Id, 2));
    const entry_id_3: storage.EntryId = @fromBackingInt(@as(storage.Id, 3));
    const task_id_4: storage.TaskId = @fromBackingInt(@as(storage.Id, 4));

    /// A directory that pi left. It has a terminal task whose sidecar a reclamation did not remove yet,
    /// a replacement that an open did not finish, and a torn final line in `main.jsonl`.
    const main_unrepaired =
        \\{"format":1,"type":"commit","seq":1,"writes":[{"type":"conversation","value":{"id":1}},
    ++
        \\{"type":"task.sidecar","id":4,"ordinal":0}]}
    ++ "\n" ++
        \\{"format":1,"type":"commit","seq":2,"writes":[{"type":"task","value":{"id":4,"conversationId":1,
    ++
        \\"kind":"test.task","state":{"status":"terminal"},"background":false,"abortRequested":false}}]}
    ++ "\n" ++
        \\{"format":1,"type":"commit","seq":3,"wri
    ;
    const sidecar_task_4 =
        \\{"format":1,"type":"record","seq":1,"ordinal":0,"payload":{"type":"task","value":
    ++ task_4_pending ++ "}}\n";

    /// One simulated process. Its storage lives in an arena that a crash can drop.
    const Process = struct {
        arena: std.heap.ArenaAllocator,
        storage: JsonlStorage,

        /// Opens the directory as a new process.
        fn start(process: *Process, sim_io: *SimIo, access: Access, durability: io.Durability) !void {
            process.arena = .init(testing.allocator);
            errdefer process.arena.deinit();
            const log_options: JsonlLog.Options = .{
                .io = sim_io,
                .directory = directory,
                .access = access,
                .durability = durability,
                .recovery_file_bytes_max = 64 * 1024,
                .recovery_files_max = 16,
                .recovery_plan_bytes_max = 64 * 1024,
            };
            try process.storage.init(process.arena.allocator(), &storage_options, &log_options);
        }

        /// Ends the process as its owner ends it.
        fn stop(process: *Process) void {
            process.storage.deinit(process.arena.allocator());
            process.arena.deinit();
        }

        /// Ends the process without `deinit`, as a crash ends it. Call `SimIo.crash` first.
        fn drop(process: *Process) void {
            process.arena.deinit();
        }
    };

    /// Keeps the outcome of one commit for the test that started it.
    const Waiter = struct {
        completion: JsonlStorage.Commit,
        outcome: ?storage.Outcome,

        fn onCommit(completion: *JsonlStorage.Commit, outcome: storage.Outcome) void {
            // `Commit` has no fields yet, so its alignment is lower than `Waiter`'s and needs `@alignCast`.
            const waiter: *Waiter = @alignCast(@fieldParentPtr("completion", completion));
            waiter.outcome = outcome;
        }
    };

    /// Takes the results of a test whose assertions are not written yet, so that the test compiles.
    /// Delete the call together with the `return error.TodoWriteAssertions` line below it.
    fn unasserted(results: anytype) void {
        _ = results;
    }

    /// Ticks `sim_io` until `waiter` holds an outcome, at most `ticks_max` times.
    fn wait(sim_io: *SimIo, waiter: *const Waiter) void {
        for (0..ticks_max) |_| {
            if (waiter.outcome != null) break;
            _ = sim_io.tick();
        }
    }

    /// Commits `batches` and ticks until the outcome, or `ticks_max` ticks.
    fn commitAndWait(process: *Process, sim_io: *SimIo, batches: []const []const storage.Write) ?storage.Outcome {
        var waiter: Waiter = .{ .completion = undefined, .outcome = null };
        process.storage.commit(&waiter.completion, batches, Waiter.onCommit);
        wait(sim_io, &waiter);
        return waiter.outcome;
    }

    /// The first batch of most tests. It writes the root, an entry, a live task and a document.
    fn batchFirst() [4]storage.Write {
        return .{
            .{ .conversation = conversation_root },
            .{ .entry = entry_2 },
            .{ .task = task_4_pending },
            .{ .document_create = .{
                .record = document_6_record,
                .content = .{ .version = 1, .value = value_first },
            } },
        };
    }
};

// Claim: a writable reopen holds every batch that a callback reported stored, with its seq.
test "a reopen recovers every stored batch" {
    var sim_io: SimIo = undefined;
    try sim_io.init(testing.allocator, &fixtures.sim_options);
    defer sim_io.deinit(testing.allocator);

    var first: fixtures.Process = undefined;
    try first.start(&sim_io, .read_write, .process_crash);
    const batch_first = fixtures.batchFirst();
    const batch_second = [_]storage.Write{.{ .entry = fixtures.entry_3 }};
    const stored = fixtures.commitAndWait(&first, &sim_io, &.{ &batch_first, &batch_second });
    first.stop();
    var second: fixtures.Process = undefined;
    try second.start(&sim_io, .read_write, .process_crash);
    defer second.stop();
    const entry_3 = second.storage.entry(fixtures.entry_id_3);
    const task_4 = second.storage.task(fixtures.task_id_4);
    var target: [fixtures.storage_options.document_bytes_max]u8 = undefined;
    const document_6 = try second.storage.document(@fromBackingInt(@as(storage.Id, 6)), .current, &target);

    // TODO(assert): `stored` is `stored` with seq 1 first and a count of 2. `entry_3` has commit seq
    // 2. `task_4` equals `fixtures.task_4_pending`. `document_6` holds `fixtures.value_first`.
    fixtures.unasserted(.{ stored, entry_3, task_4, document_6 });
    return error.TodoWriteAssertions;
}

// Claim: before the files hold a commit, reads answer its batches and the callback has not run.
test "memory runs ahead of the files, and the callback waits for them" {
    var sim_io: SimIo = undefined;
    try sim_io.init(testing.allocator, &fixtures.sim_options);
    defer sim_io.deinit(testing.allocator);

    var process: fixtures.Process = undefined;
    try process.start(&sim_io, .read_write, .process_crash);
    defer process.stop();
    var waiter: fixtures.Waiter = .{ .completion = undefined, .outcome = null };
    const batch_first = fixtures.batchFirst();
    process.storage.commit(&waiter.completion, &.{&batch_first}, fixtures.Waiter.onCommit);
    const outcome_at_return = waiter.outcome;
    const entry_at_return = process.storage.entry(fixtures.entry_id_2);
    const minted_at_return = try process.storage.mintId();
    fixtures.wait(&sim_io, &waiter);

    // TODO(assert): `outcome_at_return` is null. `entry_at_return` holds `fixtures.entry_2` at seq 1.
    // `minted_at_return` is above 6, every ID that the batch stored. `waiter.outcome` is `stored`.
    fixtures.unasserted(.{ outcome_at_return, entry_at_return, minted_at_return, waiter.outcome });
    return error.TodoWriteAssertions;
}

// Claim: a kill after any number of completed operations of a publish recovers a prefix of its batches.
test "a kill at every point of a publish recovers a prefix" {
    const points_max = 16;
    // The seqs of the two entries after the reopen. A record would not outlive its process.
    var entry_2_found: [points_max]?storage.Seq = @splat(null);
    var entry_3_found: [points_max]?storage.Seq = @splat(null);
    for (0..points_max) |point| {
        var sim_io: SimIo = undefined;
        try sim_io.init(testing.allocator, &fixtures.sim_options);
        defer sim_io.deinit(testing.allocator);

        var writer: fixtures.Process = undefined;
        try writer.start(&sim_io, .read_write, .process_crash);
        var waiter: fixtures.Waiter = .{ .completion = undefined, .outcome = null };
        const batch_first = fixtures.batchFirst();
        const batch_second = [_]storage.Write{.{ .entry = fixtures.entry_3 }};
        writer.storage.commit(&waiter.completion, &.{ &batch_first, &batch_second }, fixtures.Waiter.onCommit);
        for (0..point) |_| _ = sim_io.tick();
        sim_io.crash(.process);
        writer.drop();
        var reader: fixtures.Process = undefined;
        try reader.start(&sim_io, .read_write, .process_crash);
        defer reader.stop();
        if (reader.storage.entry(fixtures.entry_id_2)) |found| entry_2_found[point] = found.commit_seq;
        if (reader.storage.entry(fixtures.entry_id_3)) |found| entry_3_found[point] = found.commit_seq;
    }

    // TODO(assert): at every point, entry 3 is found only where entry 2 is found. Once a point reaches
    // the callback, both are found at every later point. Count the operations of this publish and
    // decide the first point where each must be found.
    fixtures.unasserted(.{ entry_2_found, entry_3_found });
    return error.TodoWriteAssertions;
}

// Claim: with power_loss, a batch that a callback reported stored survives a power loss.
test "power_loss keeps a reported batch through a power loss" {
    var sim_io: SimIo = undefined;
    try sim_io.init(testing.allocator, &fixtures.sim_options);
    defer sim_io.deinit(testing.allocator);

    var writer: fixtures.Process = undefined;
    try writer.start(&sim_io, .read_write, .power_loss);
    const batch_first = fixtures.batchFirst();
    const stored = fixtures.commitAndWait(&writer, &sim_io, &.{&batch_first});
    sim_io.crash(.power_loss_torn);
    writer.drop();
    var reader: fixtures.Process = undefined;
    try reader.start(&sim_io, .read_write, .power_loss);
    defer reader.stop();
    const entry_2 = reader.storage.entry(fixtures.entry_id_2);
    const task_4 = reader.storage.task(fixtures.task_id_4);

    // TODO(assert): `stored` is `stored`. `entry_2` and `task_4` are found after the power loss.
    fixtures.unasserted(.{ stored, entry_2, task_4 });
    return error.TodoWriteAssertions;
}

// Claim: with process_crash, a power loss after the callback may lose the batch, and the reopen still succeeds.
test "process_crash promises nothing through a power loss" {
    var sim_io: SimIo = undefined;
    try sim_io.init(testing.allocator, &fixtures.sim_options);
    defer sim_io.deinit(testing.allocator);

    var writer: fixtures.Process = undefined;
    try writer.start(&sim_io, .read_write, .process_crash);
    const batch_first = fixtures.batchFirst();
    const stored = fixtures.commitAndWait(&writer, &sim_io, &.{&batch_first});
    sim_io.crash(.power_loss_prefix);
    writer.drop();
    var reader: fixtures.Process = undefined;
    const reopened = reader.start(&sim_io, .read_write, .process_crash);
    defer {
        if (reopened) |_| reader.stop() else |_| {}
    }
    const entry_2 = if (reopened) |_| reader.storage.entry(fixtures.entry_id_2) else |_| null;

    // TODO(assert): `stored` is `stored`, `reopened` succeeds, and `entry_2` is null. Decide whether
    // a prefix model can also keep the batch with this seed, and pin the seed that loses it.
    fixtures.unasserted(.{ stored, reopened, entry_2 });
    return error.TodoWriteAssertions;
}

// Claim: an append that fails reports io_failed once, after every operation of the publish completed.
test "a failed append reports io_failed" {
    var sim_io: SimIo = undefined;
    try sim_io.init(testing.allocator, &fixtures.sim_options);
    defer sim_io.deinit(testing.allocator);

    var process: fixtures.Process = undefined;
    try process.start(&sim_io, .read_write, .process_crash);
    sim_io.failNext(.append, 1);
    const batch_first = fixtures.batchFirst();
    const failed = fixtures.commitAndWait(&process, &sim_io, &.{&batch_first});
    const in_flight = sim_io.operationsInFlight();
    process.stop();

    // TODO(assert): `failed` is `io_failed`, and `in_flight` is 0, so `stop` met the PRECONDITION of
    // `deinit`.
    fixtures.unasserted(.{ failed, in_flight });
    return error.TodoWriteAssertions;
}

// Claim: a read-only open of pi's unrepaired directory recovers its state and changes no byte of any file.
test "a read-only open writes nothing" {
    var sim_io: SimIo = undefined;
    try sim_io.init(testing.allocator, &fixtures.sim_options);
    defer sim_io.deinit(testing.allocator);

    const directory = try sim_io.openDirectory(fixtures.directory, .create);
    try sim_io.writeFile(directory, jsonl.main_name, fixtures.main_unrepaired, .process_crash);
    try sim_io.writeFile(directory, "task-4.jsonl", fixtures.sidecar_task_4, .process_crash);
    try sim_io.writeFile(directory, "task-4.jsonl.reclaim", "", .process_crash);
    sim_io.close(directory);
    var viewer: fixtures.Process = undefined;
    try viewer.start(&sim_io, .read_only, .process_crash);
    defer viewer.stop();
    const task_4 = viewer.storage.task(fixtures.task_id_4);
    const after = try sim_io.openDirectory(fixtures.directory, .existing);
    defer sim_io.close(after);
    const main_size = try sim_io.fileSize(after, jsonl.main_name);
    const sidecar_size = try sim_io.fileSize(after, "task-4.jsonl");
    const reclaim_size = try sim_io.fileSize(after, "task-4.jsonl.reclaim");

    // TODO(assert): `task_4` holds the terminal record of seq 2. `main_size` is
    // `fixtures.main_unrepaired.len`, `sidecar_size` is `fixtures.sidecar_task_4.len`, and
    // `reclaim_size` is 0, not null.
    fixtures.unasserted(.{ task_4, main_size, sidecar_size, reclaim_size });
    return error.TodoWriteAssertions;
}

// Claim: a writable open of pi's unrepaired directory cuts the torn line and removes the leftovers, as pi's open.
test "a writable open repairs as pi's open does" {
    var sim_io: SimIo = undefined;
    try sim_io.init(testing.allocator, &fixtures.sim_options);
    defer sim_io.deinit(testing.allocator);

    const directory = try sim_io.openDirectory(fixtures.directory, .create);
    try sim_io.writeFile(directory, jsonl.main_name, fixtures.main_unrepaired, .process_crash);
    try sim_io.writeFile(directory, "task-4.jsonl", fixtures.sidecar_task_4, .process_crash);
    try sim_io.writeFile(directory, "task-4.jsonl.reclaim", "", .process_crash);
    sim_io.close(directory);
    var writer: fixtures.Process = undefined;
    try writer.start(&sim_io, .read_write, .process_crash);
    writer.stop();
    const after = try sim_io.openDirectory(fixtures.directory, .existing);
    defer sim_io.close(after);
    const main_size = try sim_io.fileSize(after, jsonl.main_name);
    const sidecar_size = try sim_io.fileSize(after, "task-4.jsonl");
    const reclaim_size = try sim_io.fileSize(after, "task-4.jsonl.reclaim");

    // TODO(assert): `main_size` is `jsonl.completeBytes(fixtures.main_unrepaired)`. `sidecar_size`
    // and `reclaim_size` are null.
    fixtures.unasserted(.{ main_size, sidecar_size, reclaim_size });
    return error.TodoWriteAssertions;
}

/// The hook of the race test below. It plays a pi writer between a viewer's reads.
const race = struct {
    /// pi's writer appends a terminal task after the viewer read `main.jsonl`, and reclaims its sidecar.
    fn afterRead(context: *anyopaque, sim_io: *SimIo, name: []const u8) void {
        const fired: *bool = @ptrCast(context);
        if (fired.*) return;
        if (!std.mem.eql(u8, name, jsonl.main_name)) return;
        fired.* = true;
        const directory = sim_io.openDirectory(fixtures.directory, .existing) catch @panic("race: open");
        defer sim_io.close(directory);
        sim_io.writeFile(directory, jsonl.main_name, race.main_after, .process_crash) catch @panic("race: write");
        sim_io.removeFile(directory, "task-4.jsonl") catch @panic("race: remove");
    }

    const main_before =
        \\{"format":1,"type":"commit","seq":1,"writes":[{"type":"conversation","value":{"id":1}},
    ++
        \\{"type":"task.sidecar","id":4,"ordinal":0}]}
    ++ "\n";
    const main_after = main_before ++
        \\{"format":1,"type":"commit","seq":2,"writes":[{"type":"task","value":{"id":4,"conversationId":1,
    ++
        \\"kind":"test.task","state":{"status":"terminal"},"background":false,"abortRequested":false}}]}
    ++ "\n";
};

// Claim: a viewer that read main.jsonl before a writer reclaimed a sidecar starts over and opens the newer state.
test "a read-only open starts over while main.jsonl grows" {
    var sim_io: SimIo = undefined;
    try sim_io.init(testing.allocator, &fixtures.sim_options);
    defer sim_io.deinit(testing.allocator);

    const directory = try sim_io.openDirectory(fixtures.directory, .create);
    try sim_io.writeFile(directory, jsonl.main_name, race.main_before, .process_crash);
    try sim_io.writeFile(directory, "task-4.jsonl", fixtures.sidecar_task_4, .process_crash);
    sim_io.close(directory);
    var fired = false;
    sim_io.setHook(.{ .context = &fired, .after_read = race.afterRead });
    var viewer: fixtures.Process = undefined;
    const opened = viewer.start(&sim_io, .read_only, .process_crash);
    defer {
        if (opened) |_| viewer.stop() else |_| {}
    }
    const task_4 = if (opened) |_| viewer.storage.task(fixtures.task_id_4) else |_| null;

    // TODO(assert): `fired` is true, `opened` succeeds, and `task_4` holds the terminal record of
    // seq 2: the first attempt failed as corrupt, and the second read the grown `main.jsonl`.
    fixtures.unasserted(.{ fired, opened, task_4 });
    return error.TodoWriteAssertions;
}
