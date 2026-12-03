//! ContentStore: the bytes of the memory storage, record text and document content, in a fixed capacity.
//!
//! Responsibility: hold bytes that Storage copies in, give them back by handle, and reclaim the bytes
//! that Storage releases, by moving the live bytes together when room runs out.
//!
//! Ownership:
//! - `init` allocates all memory, once. `deinit` frees it. No other call allocates.
//! - A slice from `get` is borrowed until the next `reserve`, because a reserve may move bytes.
//!   Storage's rule "valid until the next commit" follows from this, because a commit reserves.
//!
//! Policy is not here. Storage decides which bytes no read can reach and releases them (Storage.zig,
//! "Capacity"). This file is the mechanism.
//!
//! Invariants:
//! - Live bytes, put and not released, never pass `bytes_max`.
//! - A handle reads the same bytes from `put` until `release`, across every move.
//!   ASSUMPTION: handles stay valid when bytes move, so the tables that hold handles never learn that
//!   bytes moved. The other choice is offsets that every table updates after a move. The design says
//!   only that every stored offset changes.
//! - A put inside a reservation cannot fail, so a batch that reserved room cannot fail halfway.
//! - A reserve counts the bytes of the handles that the caller is about to replace as free, so a full
//!   store takes a replacement of equal size.
//!
//! Non-goals: deciding what a read can reach, counting records, and files.

// Fields: yours. They go here, above the declarations: this project puts a struct's fields first.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

/// Names the bytes of one `put` until its `release`. It stays the same when the bytes move.
pub const Handle = enum(u32) { _ };

/// The fixed capacities of one store.
pub const Options = struct {
    /// Live bytes, put and not released, that the store holds at once.
    bytes_max: u32,
    /// Handles that are live at once.
    /// ASSUMPTION: Storage passes `record_count_max + revision_count_max`, because each live record
    /// and each live revision holds one handle. The sum holds during a commit because Storage names the
    /// handles of a replaced task or submission, and of a current-only document's base and the deltas
    /// after it, in the `reserve` before it puts the replacement, and that reserve ends them.
    handle_count_max: u32,
};

const ContentStore = @This();

/// Makes `store` an empty store with fixed capacities.
pub fn init(store: *ContentStore, gpa: Allocator, options: Options) error{OutOfMemory}!void {
    // SUBGOAL: Take every byte that this store will ever use, now.
    // PRECONDITION: `options.bytes_max` and `options.handle_count_max` are above zero.
    // INVARIANT: No later call allocates.
    // FAILURE: error.OutOfMemory leaves nothing allocated.

    // SUBGOAL: Start empty.
    // POSTCONDITION: No bytes are live and no reservation is open.
    _ = store;
    _ = gpa;
    _ = options;
    @panic("TODO: implement ContentStore.init");
}

/// Frees what `init` allocated. `gpa` is the allocator that `init` got.
pub fn deinit(store: *ContentStore, gpa: Allocator) void {
    // SUBGOAL: Release everything, and make a later use of `store` fail loudly in a safe build.
    // ziglint reports rule Z030 on this stub until the body does that.
    // POSTCONDITION: Every handle and every slice from `get` is invalid.
    _ = store;
    _ = gpa;
    @panic("TODO: implement ContentStore.deinit");
}

/// Makes room for `bytes_count` more bytes before any of them is put, and ends the handles of
/// `releasing` when the room is there.
pub fn reserve(store: *ContentStore, bytes_count: u32, releasing: []const Handle) error{StorageFull}!void {
    // SUBGOAL: Make room for `bytes_count` bytes beside the live bytes that stay live.
    // PRECONDITION: Every handle in `releasing` is live, and none is named twice.
    // INVARIANT: Released bytes, and the bytes of `releasing`, are reclaimed before the store reports
    // full.
    // POSTCONDITION: A reservation replaces what is left of an earlier one.
    // FAILURE: error.StorageFull when the live bytes outside `releasing` and `bytes_count` together
    // pass `bytes_max`. No handle changes what it reads, and every handle in `releasing` stays live.
    // ASSUMPTION: a failed reserve leaves no reservation, so a put after it is a caller's mistake.

    // SUBGOAL: End the handles of `releasing`, and keep what every other handle reads when bytes move.
    // POSTCONDITION: After a success, every handle in `releasing` is invalid, as after `release`.
    // POSTCONDITION: Every other handle reads the bytes that it read before. Every slice from `get` is
    // invalid, also after a failure.
    _ = store;
    _ = bytes_count;
    _ = releasing;
    @panic("TODO: implement ContentStore.reserve");
}

/// Copies `bytes` into the store and answers the handle that reads them.
pub fn put(store: *ContentStore, bytes: []const u8) Handle {
    // SUBGOAL: Keep a copy of `bytes` inside the reservation.
    // PRECONDITION: What is left of the reservation covers `bytes.len`.
    // PRECONDITION: Fewer than `handle_count_max` handles are live.
    // POSTCONDITION: The store keeps a copy, so the caller may change its bytes after the return.
    // POSTCONDITION: The reservation shrinks by `bytes.len`.
    _ = store;
    _ = bytes;
    @panic("TODO: implement ContentStore.put");
}

/// The bytes that `handle` reads.
pub fn get(store: *const ContentStore, handle: Handle) []const u8 {
    // SUBGOAL: Give back the bytes of one put without a copy.
    // PRECONDITION: The handle is live.
    // POSTCONDITION: The result equals the bytes that `put` got for this handle. It is borrowed
    // until the next `reserve`.
    _ = store;
    _ = handle;
    @panic("TODO: implement ContentStore.get");
}

/// Ends `handle`, so that a later `reserve` may reclaim its bytes.
pub fn release(store: *ContentStore, handle: Handle) void {
    // SUBGOAL: Give the bytes of one put back to the free room.
    // PRECONDITION: The handle is live.
    // POSTCONDITION: The handle is invalid, and its bytes count as free for the next `reserve`. No
    // bytes move now.
    _ = store;
    _ = handle;
    @panic("TODO: implement ContentStore.release");
}

// Tests. Each test states one claim for you to challenge. The setup and the call are wired. The
// assertion is yours: every test fails with `error.TodoWriteAssertions` until you replace that line.
// Run this file alone with `zig test src/ContentStore.zig`. `zig build test` runs it with the others,
// because src/root.zig names this file.
//
// Not declared, because no test in this process can exercise them:
// - A put outside a reservation, or past what is left of one. That is a caller's mistake, and an
//   assert stops the process.
// - A handle that is not live, passed to `get` or `release`. That is a caller's mistake too.

/// Capacities and helpers that the tests below share.
const fixtures = struct {
    /// Small capacities, so that a test reaches them in a few puts.
    const options_small: Options = .{ .bytes_max = 64, .handle_count_max = 4 };

    /// How many rounds of a test loop succeeded, and the error that stopped the loop.
    const Progress = struct {
        round_count: u32,
        stopped_by: ?anyerror,
    };

    /// Takes the results of a test whose assertions are not written yet, so that the test compiles.
    /// Delete the call together with the `return error.TodoWriteAssertions` line below it.
    fn unasserted(results: anytype) void {
        _ = results;
    }

    /// Fills `target` with bytes that depend on `seed`, so that two seeds give two different values.
    fn pattern(target: []u8, seed: u8) void {
        for (target, 0..) |*byte, index| {
            byte.* = seed +% @as(u8, @truncate(index));
        }
    }
};

// Claim: puts and releases pass more than `bytes_max` while live bytes fit, and the newest handle reads its bytes.
test "more bytes than bytes_max pass through the store" {
    var store: ContentStore = undefined;
    try store.init(testing.allocator, fixtures.options_small);
    defer store.deinit(testing.allocator);

    var progress: fixtures.Progress = .{ .round_count = 0, .stopped_by = null };
    var value: [24]u8 = undefined;
    var handle_newest: ?Handle = null;
    for (0..16) |round| {
        store.reserve(value.len, &.{}) catch |failure| {
            progress.stopped_by = failure;
            break;
        };
        fixtures.pattern(&value, @intCast(round));
        const handle = store.put(&value);
        if (handle_newest) |handle_before| store.release(handle_before);
        handle_newest = handle;
        progress.round_count += 1;
    }
    const newest = if (handle_newest) |handle| store.get(handle) else null;

    // TODO(assert): 16 rounds and no error, so 384 bytes passed through a capacity of 64. `newest`
    // equals `value`, which holds the bytes of the last round.
    fixtures.unasserted(.{ progress, newest, value });
    return error.TodoWriteAssertions;
}

// Claim: a handle reads its bytes after a reserve that had to reclaim released bytes.
test "a reserve that reclaims keeps every handle" {
    var store: ContentStore = undefined;
    try store.init(testing.allocator, fixtures.options_small);
    defer store.deinit(testing.allocator);

    var value_a: [16]u8 = undefined;
    var value_b: [16]u8 = undefined;
    var value_c: [16]u8 = undefined;
    fixtures.pattern(&value_a, 'a');
    fixtures.pattern(&value_b, 'b');
    fixtures.pattern(&value_c, 'c');
    try store.reserve(48, &.{});
    const handle_a = store.put(&value_a);
    const handle_b = store.put(&value_b);
    const handle_c = store.put(&value_c);
    store.release(handle_b);
    // 32 bytes fit beside A and C only when the bytes of B are reclaimed.
    const reserved = store.reserve(32, &.{});
    const read_a = store.get(handle_a);
    const read_c = store.get(handle_c);

    // TODO(assert): `reserved` succeeds. `read_a` equals `value_a` and `read_c` equals `value_c`.
    fixtures.unasserted(.{ reserved, read_a, read_c });
    return error.TodoWriteAssertions;
}

// Claim: reserving the exact bytes no handle holds succeeds, one byte more is StorageFull, and no handle changes.
test "a reserve fits the free bytes exactly" {
    var store: ContentStore = undefined;
    try store.init(testing.allocator, fixtures.options_small);
    defer store.deinit(testing.allocator);

    var value: [40]u8 = undefined;
    fixtures.pattern(&value, 0);
    try store.reserve(value.len, &.{});
    const handle = store.put(&value);
    const exact = store.reserve(24, &.{});
    const past = store.reserve(25, &.{});
    const read = store.get(handle);

    // TODO(assert): `exact` succeeds, `past` is error.StorageFull, and `read` equals `value`.
    fixtures.unasserted(.{ exact, past, read });
    return error.TodoWriteAssertions;
}

// Claim: at exact capacity, a reserve of equal size that names the old handle in `releasing` succeeds.
test "a full store takes a replacement of equal size" {
    var store: ContentStore = undefined;
    try store.init(testing.allocator, fixtures.options_small);
    defer store.deinit(testing.allocator);

    var value_old: [fixtures.options_small.bytes_max]u8 = undefined;
    var value_new: [fixtures.options_small.bytes_max]u8 = undefined;
    fixtures.pattern(&value_old, 'o');
    fixtures.pattern(&value_new, 'n');
    try store.reserve(value_old.len, &.{});
    const handle_old = store.put(&value_old);
    const reserved = store.reserve(value_new.len, &.{handle_old});
    const read_new: ?[]const u8 = if (reserved) |_| store.get(store.put(&value_new)) else |_| null;

    // TODO(assert): `reserved` succeeds, and `read_new` equals `value_new`. Without `releasing`, the
    // same reserve fails with error.StorageFull.
    fixtures.unasserted(.{ reserved, read_new });
    return error.TodoWriteAssertions;
}

// Claim: a reserve that fails leaves every handle in `releasing` live and reading its bytes.
test "a failed reserve ends no handle" {
    var store: ContentStore = undefined;
    try store.init(testing.allocator, fixtures.options_small);
    defer store.deinit(testing.allocator);

    var value: [40]u8 = undefined;
    fixtures.pattern(&value, 0);
    try store.reserve(value.len, &.{});
    const handle = store.put(&value);
    const past = store.reserve(fixtures.options_small.bytes_max + 1, &.{handle});
    const read = store.get(handle);

    // TODO(assert): `past` is error.StorageFull, and `read` equals `value`.
    fixtures.unasserted(.{ past, read });
    return error.TodoWriteAssertions;
}
