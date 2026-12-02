//! One rebuild of one document value: pi's document operations, applied to canonical JSON text.
//!
//! Responsibility: rebuild one document value from a base and the delta batches after it, with the
//! result that pi's applier gives (parity/.oracle/pi/packages/chord/src/delta/index.ts at the pin).
//!
//! Ownership: a `Replay` keeps its working form in the scratch memory that the caller gives it, and
//! nowhere else. It may also keep slices of the base and of every operations text, so those bytes
//! stay unchanged while the replay is in use. The result of `write` is in the caller's buffer.
//!
//! Operations. A batch is the canonical text of a JSON array of operations. Each operation is an
//! array that starts with a one-letter verb:
//! - `["r", value]`: the whole value becomes `value`. `value` may be any JSON value.
//! - `["s", path, value]`: sets the place that `path` names. In an object, the member is added or
//!   replaced, and the object still names that key once. In an array, the index is at most the
//!   array's length, and an index equal to the length adds one element at the end.
//! - `["d", path]`: removes the place that `path` names. In an object, an absent member changes
//!   nothing. In an array, the index is below the length, and later elements move down by one.
//! - `["a", path, text]`: the place holds a string, and `text` is added at its end.
//! - `["t", path, count]`: the place holds a string, and its first `count` UTF-16 code units are
//!   removed. A count above the string's length leaves the empty string.
//! - `["p", path, start, remove, items]`: the place holds an array. `remove` elements from `start`
//!   are replaced by `items`. Both numbers are limited to the array as JavaScript's `splice` limits
//!   them: a start past the end means the end, and a remove count past the end means up to the end.
//! - `["m", path, permutation]`: the place holds an array of the permutation's length, and the new
//!   element `i` is the old element `permutation[i]`. The permutation holds every index once.
//!
//! Paths. A path is an array of segments, read from the whole value inward:
//! - `s`, `d`, `a` and `t` need at least one segment. `p` and `m` accept an empty path, which names
//!   the whole value.
//! - A string segment names a member of an object. On an array it is invalid.
//! - A number segment is a whole number that is not negative. On an array it is an index. On an
//!   object it names the member whose key is the number's decimal text. This is JavaScript's
//!   behavior, measured on the oracle.
//! - Every segment before the last one names a place that exists and holds an array or an object.
//! - The segments `__proto__`, `constructor` and `prototype` are invalid anywhere in a path, also
//!   when the object has such a member. pi refuses them, so a file that holds one cannot be read
//!   by pi.
//!
//! Strings. A string stays in its canonical escaped form (json.zig) through every operation:
//! - A UTF-16 code unit is one of: a character up to U+FFFF, an escape, or one half of a character
//!   above U+FFFF. So `t` can cut such a character in two. The half that stays is written as its
//!   `\udxxx` escape.
//! - When `a` puts a second half directly after a first half, the two become one character, written
//!   as its four UTF-8 bytes.
//!
//! Invariants:
//! - The text that `write` gives passes `json.validate`.
//! - A PRECONDITION that does not hold is a caller's mistake and is asserted. An operation that
//!   cannot apply is not one: it is an error (see `Error`).
//! - Key order and number text are outside the parity contract (parity/SCOPE.md). Members may come
//!   out in any order, and a number comes out as it went in.
//! - Work and memory are bounded by the scratch memory. Nothing recurses in proportion to the depth
//!   of a value (Tiger Style).
//! - The scratch memory bounds the working form, not the text. `textBytes` gives the text's length,
//!   so a caller that bounds the text checks it before `write`.
//!
//! Non-goals: producing operations from two values (pi's tracker), pi's wire form of operations
//! (path IDs and short forms), and checking an operation before a replay reaches it.

// Fields: yours. They go here, above the declarations: this project puts a struct's fields first.

const std = @import("std");
const testing = std.testing;

/// Why a replay stopped. Both are properties of stored content, not of the caller.
/// ASSUMPTION: these are errors and not asserts. A commit does not replay a delta, so a bad
/// operation shows only at a later read, and at the JSONL slice the operations come from a file.
pub const Error = error{
    /// An operation has a shape that the file header does not list, or names a place that the value
    /// does not have, or a place of the wrong kind.
    OperationInvalid,
    /// The working form of the value does not fit the scratch memory.
    ValueTooLarge,
};

const Replay = @This();

/// Starts a replay at `base`.
pub fn init(replay: *Replay, scratch: []u8, base: []const u8) error{ValueTooLarge}!void {
    // SUBGOAL: Take `base` as the value that later operations change.
    // PRECONDITION: `base` passed `json.validate`.
    // PRECONDITION: `scratch` and `base` stay valid and unchanged while the replay is in use.
    // INVARIANT: The replay writes inside `scratch` only. It keeps no other memory.

    // SUBGOAL: Bound the working form by the scratch memory.
    // FAILURE: error.ValueTooLarge when the working form of `base` does not fit `scratch`. The length
    // of the text does not decide this. The replay is then unusable. pi has no such bound.
    _ = replay;
    _ = scratch;
    _ = base;
    @panic("TODO: implement Replay.init");
}

/// Applies one batch of operations, in order.
pub fn apply(replay: *Replay, operations: []const u8) Error!void {
    // SUBGOAL: Give every operation of the batch the meaning that the file header states, in
    // the order of the batch, each on the value that the one before it left.
    // PRECONDITION: `operations` passed `json.validate`, and stays unchanged while the replay
    // is in use.
    // INVARIANT: An empty batch changes nothing.

    // SUBGOAL: Keep every string canonical when `a` or `t` changes it.
    // INVARIANT: Lengths and cuts count UTF-16 code units, never bytes or code points.
    // POSTCONDITION: No string holds a first half directly before a second half as two escapes.

    // SUBGOAL: Refuse an operation that pi's applier refuses, and no other.
    // FAILURE: error.OperationInvalid. Operations before it in the batch may have taken effect,
    // so the replay holds no usable value and the caller drops it.
    // FAILURE: error.ValueTooLarge when the working form does not fit the scratch memory after any
    // operation of the batch, also when a later operation would shrink the value again. The length
    // of the text does not decide this. The same rule holds. pi has no such bound.
    _ = replay;
    _ = operations;
    @panic("TODO: implement Replay.apply");
}

/// The length of the text that `write` gives for the current value.
pub fn textBytes(replay: *const Replay) u32 {
    // SUBGOAL: Let a caller learn how large a target the value needs before it writes, so that a
    // value too large for the caller is an answer and not an assert.
    // POSTCONDITION: Equals the length of the slice that `write` returns for the same value.
    // POSTCONDITION: The replay is unchanged.
    _ = replay;
    @panic("TODO: implement Replay.textBytes");
}

/// Writes the current value as canonical JSON text into `target`.
pub fn write(replay: *const Replay, target: []u8) []const u8 {
    // SUBGOAL: Give the value in the form that storage keeps and that a reader gets.
    // PRECONDITION: `target.len` is at least `textBytes()`. A smaller target is the caller's
    // mistake, not an error.
    // PRECONDITION: `target` does not overlap `scratch`, the base, or an operations text.
    // POSTCONDITION: The result is a slice of `target`, passes `json.validate`, and parses to
    // the value that pi holds after the same base and batches.
    // POSTCONDITION: The replay is unchanged. It can take more batches and can write again.
    _ = replay;
    _ = target;
    @panic("TODO: implement Replay.write");
}

// Tests. Each test states one claim for you to challenge. The setup and the call are wired. The
// assertion is yours: every test fails with `error.TodoWriteAssertions` until you replace that line.
// Run this file alone with `zig test src/Replay.zig`. `zig build test` runs it with the others,
// because src/root.zig names this file.
//
// These tests aim at what the parity driver never sends: operations that pi refuses, the limits of
// `splice`, and strings that change at a surrogate half. The driver compares the seven kinds of
// operation in their plain form once the probe exists.
//
// Not declared, because no test in this process can exercise them:
// - A `target` that is too small for `write`. That is a caller's mistake, and an assert stops the
//   process.
// - That a replay writes inside its scratch memory only.

/// Helpers that the tests below share.
const fixtures = struct {
    /// Takes the results of a test whose assertions are not written yet, so that the test compiles.
    /// Delete the call together with the `return error.TodoWriteAssertions` line below it.
    fn unasserted(results: anytype) void {
        _ = results;
    }

    /// The value of `base` after `batches`, as text in `target`.
    fn replayed(
        scratch: []u8,
        target: []u8,
        base: []const u8,
        batches: []const []const u8,
    ) Error![]const u8 {
        var replay: Replay = undefined;
        try replay.init(scratch, base);
        for (batches) |operations| try replay.apply(operations);
        return replay.write(target);
    }
};

// Claim: a `t` that cuts a character above U+FFFF in two leaves its second half as a \u escape.
test "truncation inside a surrogate pair keeps the second half" {
    var scratch: [4096]u8 = undefined;
    var target: [256]u8 = undefined;
    const value = fixtures.replayed(&scratch, &target,
        \\{"text":"a😀b"}
    , &.{
        \\[["t",["text"],2]]
    });

    // TODO(assert): `value` is `{"text":"\ude00b"}` with a lowercase escape, and it passes
    // `json.validate`. pi gives this result (measured on the oracle).
    fixtures.unasserted(.{value});
    return error.TodoWriteAssertions;
}

// Claim: an `a` that puts a second half after a first half writes one four-byte character.
test "append joins two surrogate halves" {
    var scratch: [4096]u8 = undefined;
    var target: [256]u8 = undefined;
    const value = fixtures.replayed(&scratch, &target,
        \\{"text":"x\ud83d"}
    , &.{
        \\[["a",["text"],"\ude00y"]]
    });

    // TODO(assert): `value` is `{"text":"x😀y"}`, where the character is four UTF-8 bytes and no
    // backslash remains.
    fixtures.unasserted(.{value});
    return error.TodoWriteAssertions;
}

// Claim: `t` counts a two-byte character and an escape as one unit each, and a four-byte one as two.
test "truncation counts UTF-16 code units" {
    var scratch: [4096]u8 = undefined;
    var target: [256]u8 = undefined;
    const value = fixtures.replayed(&scratch, &target,
        \\{"text":"é\n😀\u0001z"}
    , &.{
        \\[["t",["text"],5]]
    });

    // TODO(assert): the string is 6 units long (1 + 1 + 2 + 1 + 1), so 5 leaves `{"text":"z"}`.
    fixtures.unasserted(.{value});
    return error.TodoWriteAssertions;
}

// Claim: a `t` whose count is above the string's length leaves the empty string, not an error.
test "truncation past the end empties the string" {
    var scratch: [4096]u8 = undefined;
    var target: [256]u8 = undefined;
    const value = fixtures.replayed(&scratch, &target,
        \\{"text":"abc"}
    , &.{
        \\[["t",["text"],9]]
    });

    // TODO(assert): `value` is `{"text":""}`.
    fixtures.unasserted(.{value});
    return error.TodoWriteAssertions;
}

// Claim: `p` with a start past the end inserts at the end, and a remove count past the end stops there.
test "splice limits its numbers to the array" {
    var scratch: [4096]u8 = undefined;
    var target: [256]u8 = undefined;
    const value = fixtures.replayed(&scratch, &target,
        \\{"a":[1,2],"b":[1,2,3]}
    , &.{
        \\[["p",["a"],5,0,[9]],["p",["b"],1,9,[]]]
    });

    // TODO(assert): `a` is `[1,2,9]` and `b` is `[1]`. pi gives this result (measured on the oracle).
    fixtures.unasserted(.{value});
    return error.TodoWriteAssertions;
}

// Claim: `s` at an index equal to the array's length adds an element, and one above it is invalid.
test "set on an array reaches one past the end and no further" {
    var scratch: [4096]u8 = undefined;
    var target: [256]u8 = undefined;
    const at_length = fixtures.replayed(&scratch, &target,
        \\{"a":[1]}
    , &.{
        \\[["s",["a",1],2]]
    });
    var target_past: [256]u8 = undefined;
    const past_length = fixtures.replayed(&scratch, &target_past,
        \\{"a":[1]}
    , &.{
        \\[["s",["a",3],2]]
    });

    // TODO(assert): `at_length` is `{"a":[1,2]}`. `past_length` is error.OperationInvalid.
    fixtures.unasserted(.{ at_length, past_length });
    return error.TodoWriteAssertions;
}

// Claim: `d` of an absent member changes nothing, and `d` at the array's length is invalid.
test "delete is lenient on objects and strict on arrays" {
    var scratch: [4096]u8 = undefined;
    var target: [256]u8 = undefined;
    const absent_member = fixtures.replayed(&scratch, &target,
        \\{"a":1}
    , &.{
        \\[["d",["b"]]]
    });
    var target_array: [256]u8 = undefined;
    const at_length = fixtures.replayed(&scratch, &target_array,
        \\{"a":[1]}
    , &.{
        \\[["d",["a",1]]]
    });

    // TODO(assert): `absent_member` is `{"a":1}`. `at_length` is error.OperationInvalid.
    fixtures.unasserted(.{ absent_member, at_length });
    return error.TodoWriteAssertions;
}

// Claim: a path through `constructor`, `__proto__` or `prototype` is invalid though the member exists.
test "reserved path segments are refused" {
    var scratch: [4096]u8 = undefined;
    var target: [256]u8 = undefined;
    const base =
        \\{"constructor":{"x":1},"__proto__":{"x":1},"prototype":{"x":1},"plain":{"x":1}}
    ;
    const constructor = fixtures.replayed(&scratch, &target, base, &.{
        \\[["s",["constructor","x"],2]]
    });
    const proto = fixtures.replayed(&scratch, &target, base, &.{
        \\[["d",["__proto__"]]]
    });
    const prototype = fixtures.replayed(&scratch, &target, base, &.{
        \\[["s",["plain","prototype"],2]]
    });

    // TODO(assert): all three are error.OperationInvalid. The last one shows that the rule holds
    // for the final segment too, where the member does not exist yet.
    fixtures.unasserted(.{ constructor, proto, prototype });
    return error.TodoWriteAssertions;
}

// Claim: an `m` whose permutation repeats an index, or has another length than the array, is invalid.
test "a permutation must name every index once" {
    var scratch: [4096]u8 = undefined;
    var target: [256]u8 = undefined;
    const base =
        \\{"a":[1,2,3]}
    ;
    const valid = fixtures.replayed(&scratch, &target, base, &.{
        \\[["m",["a"],[2,0,1]]]
    });
    var target_invalid: [256]u8 = undefined;
    const repeated = fixtures.replayed(&scratch, &target_invalid, base, &.{
        \\[["m",["a"],[0,0,1]]]
    });
    const short = fixtures.replayed(&scratch, &target_invalid, base, &.{
        \\[["m",["a"],[1,0]]]
    });

    // TODO(assert): `valid` is `{"a":[3,1,2]}`: new element `i` is old element `permutation[i]`.
    // `repeated` and `short` are error.OperationInvalid.
    fixtures.unasserted(.{ valid, repeated, short });
    return error.TodoWriteAssertions;
}

// Claim: a number segment on an object names the member whose key is the number's decimal text.
test "a number segment on an object is a key" {
    var scratch: [4096]u8 = undefined;
    var target: [256]u8 = undefined;
    const value = fixtures.replayed(&scratch, &target,
        \\{"a":{"0":1}}
    , &.{
        \\[["s",["a",0],2],["s",["a",7],3]]
    });

    // TODO(assert): `a` holds the key `0` once, with the value 2, and the key `7` with the value 3.
    // pi gives this result (measured on the oracle). Key order is not part of the contract.
    fixtures.unasserted(.{value});
    return error.TodoWriteAssertions;
}

// Claim: an `s` that replaces a member leaves the object with that key once, in any later text.
test "set replaces and never repeats a key" {
    var scratch: [4096]u8 = undefined;
    var target: [256]u8 = undefined;
    const value = fixtures.replayed(&scratch, &target,
        \\{"n":1,"n":2,"m":0}
    , &.{
        \\[["s",["n"],3]]
    });

    // TODO(assert): the text names `n` once, with the value 3. The base names it twice, which the
    // canonical form allows. Decide what `write` gives for a base like this when no operation
    // touches `n`: one member or two.
    fixtures.unasserted(.{value});
    return error.TodoWriteAssertions;
}

// Claim: after an `r`, the later operations of the same batch and of later batches act on the new value.
test "a replacement is the value for what follows" {
    var scratch: [4096]u8 = undefined;
    var target: [256]u8 = undefined;
    const value = fixtures.replayed(&scratch, &target,
        \\{"old":true}
    , &.{
        \\[["r",{"list":[]}],["p",["list"],0,0,["first"]]]
        ,
        \\[["a",["list",0],"!"]]
    });

    // TODO(assert): `value` is `{"list":["first!"]}`, and `old` is gone.
    fixtures.unasserted(.{value});
    return error.TodoWriteAssertions;
}

// Claim: a string segment on an array, and a step through a missing member, are both invalid.
test "a path must resolve through containers that exist" {
    var scratch: [4096]u8 = undefined;
    var target: [256]u8 = undefined;
    const base =
        \\{"a":[1],"s":"text"}
    ;
    const key_on_array = fixtures.replayed(&scratch, &target, base, &.{
        \\[["s",["a","x"],1]]
    });
    const missing_parent = fixtures.replayed(&scratch, &target, base, &.{
        \\[["s",["b","c"],1]]
    });
    const through_string = fixtures.replayed(&scratch, &target, base, &.{
        \\[["s",["s",0],"z"]]
    });
    const append_to_absent = fixtures.replayed(&scratch, &target, base, &.{
        \\[["a",["b"],"x"]]
    });

    // TODO(assert): all four are error.OperationInvalid. pi refuses each (measured on the oracle).
    fixtures.unasserted(.{ key_on_array, missing_parent, through_string, append_to_absent });
    return error.TodoWriteAssertions;
}

// Claim: a base that does not fit the scratch memory fails `init` with ValueTooLarge.
test "the scratch memory bounds a replay" {
    var scratch: [8]u8 = undefined;
    var target: [256]u8 = undefined;
    const value = fixtures.replayed(&scratch, &target,
        \\{"rows":[{"n":1},{"n":2},{"n":3},{"n":4},{"n":5},{"n":6},{"n":7},{"n":8}]}
    , &.{});

    // TODO(assert): `value` is error.ValueTooLarge. Decide the smallest scratch that must hold this
    // base, and add a case on each side of it.
    fixtures.unasserted(.{value});
    return error.TodoWriteAssertions;
}

// Claim: `textBytes` equals the length of the text that `write` gives, after a batch that changes the length.
test "textBytes gives the length of the written text" {
    var scratch: [4096]u8 = undefined;
    var target: [256]u8 = undefined;
    var replay: Replay = undefined;
    try replay.init(&scratch,
        \\{"text":"a","gone":true}
    );
    try replay.apply(
        \\[["a",["text"],"xyz"],["d",["gone"]]]
    );
    const length = replay.textBytes();
    const value = replay.write(&target);

    // TODO(assert): `length` equals `value.len`, and `value` is `{"text":"axyz"}`.
    fixtures.unasserted(.{ length, value });
    return error.TodoWriteAssertions;
}
