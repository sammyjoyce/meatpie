//! JSON text in the one form that storage keeps.
//!
//! Responsibility: decide whether bytes are one JSON value in canonical form, and read parts of such
//! text without a copy and without decoding a string.
//!
//! Ownership: every result is a slice of the input. This file allocates nothing and keeps no state.
//!
//! Canonical form. `validate` accepts a text when all of these hold, and rejects every other text:
//! - It is exactly one value of the RFC 8259 grammar, with no byte before or after it.
//! - A string is valid UTF-8 and uses the escaping that JavaScript's JSON.stringify writes:
//!   - `\"` and `\\` for the quote and the backslash.
//!   - `\b`, `\t`, `\n`, `\f` and `\r` for U+0008, U+0009, U+000A, U+000C and U+000D.
//!   - `\u00xx` with lowercase hex digits for every other code point below U+0020.
//!   - `\udxxx` with lowercase hex digits for one half of a surrogate pair. A first half directly
//!     before a second half is a whole character, so that sequence is never two escapes.
//!   - Every other code point is its UTF-8 bytes. This includes `/`, U+007F, U+2028 and U+2029.
//!     A character above U+FFFF is four UTF-8 bytes.
//!   So two strings are equal exactly when their bytes are equal.
//! - No whitespace stands between tokens.
//!   ASSUMPTION: the design requires JSON.stringify's escaping and does not mention whitespace.
//!   pi's file layout is one JSON object on each line, so a line feed between tokens, in bytes that
//!   storage later writes unchanged, would break a line.
//! - Containers nest at most as deep as the caller allows (`ValidateOptions.depth_max`). A value that
//!   storage keeps is checked with `depth_max`. A JSONL line is checked with more, so that its
//!   envelope does not count against the value inside it (jsonl.zig).
//! - A number follows the RFC 8259 grammar and is kept as written.
//!   ASSUMPTION: number text need not be what JSON.stringify writes, so `1.0` and `1` both pass.
//!   Number text is outside the parity contract (parity/SCOPE.md).
//! - An object may name a key more than once. The last one counts, as in JavaScript's JSON.parse.
//!   ASSUMPTION: the design does not say. A rule against a second key would make `validate` compare
//!   all keys of every object.
//! - A text is at most `text_bytes_max` bytes, so that an offset fits `u32`.
//!
//! Failures: `validate` is the only function that takes unchecked bytes, and it answers with an
//! error. Every other function has a PRECONDITION that its text is canonical.
//! ASSUMPTION: a PRECONDITION that does not hold is a caller's mistake and is asserted, as the
//! design decides for storage.
//!
//! Non-goals: decoding a string to text, the value of a number that is not a record ID or a count,
//! writing JSON, and reading JSON in any other form.

const std = @import("std");
const testing = std.testing;

/// The deepest nesting of arrays and objects in a value that storage keeps.
/// ASSUMPTION: 64. pi has no limit. The parity scripts need 44.
pub const depth_max = 64;

/// The largest `ValidateOptions.depth_max`. It bounds the memory that tracks nesting, and leaves room
/// for the envelope of a JSONL line around a value at `depth_max`.
/// ASSUMPTION: 8 levels of room. A JSONL envelope takes 3 (jsonl.zig, `line_depth_max`).
pub const depth_option_max = depth_max + 8;

/// The longest text that `validate` accepts.
pub const text_bytes_max = std.math.maxInt(u32);

/// What a JSON value is, read from how its text starts.
pub const Kind = enum { null, true, false, number, string, array, object };

/// The rule of the canonical form that a text breaks.
pub const Problem = enum {
    /// The bytes do not follow the JSON grammar, or the text ends early.
    grammar,
    /// A byte follows the value.
    trailing_bytes,
    /// Whitespace stands between tokens.
    whitespace,
    /// A string holds bytes that are not UTF-8.
    utf8,
    /// A string uses an escape that the canonical form does not, or leaves out one that it requires.
    escape,
    /// Containers nest deeper than `ValidateOptions.depth_max`.
    depth,
    /// The text is longer than `text_bytes_max`.
    length,
};

/// Where and why `validate` rejected a text. The caller owns it.
pub const Diagnostics = struct {
    /// The offset of the first byte that breaks the form.
    offset: u32,
    problem: Problem,
};

pub const ValidateOptions = struct {
    /// Receives the place of a syntax error. Null when the caller does not need it.
    diagnostics: ?*Diagnostics,
    /// The deepest nesting that the text may have. A value that storage keeps uses `depth_max`.
    depth_max: u32,
};

/// One member of an object: the name between its quotes, and its value.
pub const Member = struct {
    key: []const u8,
    value: []const u8,
};

/// A walk over the direct elements of an array, in order.
pub const Elements = struct {
    // Fields: yours.

    /// The next element, or null after the last one.
    pub fn next(iterator: *Elements) ?[]const u8 {
        // SUBGOAL: Yield every direct element once, in the order of the text.
        // TODO(you): assert that the iterator length is not null. `Elements` has no fields yet.
        // POSTCONDITION: A result is a slice of the array's text and is itself a canonical value. A
        // nested array or object is one element, whole.
        // POSTCONDITION: After null, every later call returns null.
        _ = iterator;
        @panic("TODO: implement json.Elements.next");
    }
};

/// A walk over the direct members of an object, in order.
pub const Members = struct {
    // Fields: yours.

    /// The next member, or null after the last one.
    pub fn next(iterator: *Members) ?Member {
        // SUBGOAL: Yield every direct member once, in the order of the text.
        // INVARIANT: A key that the object names twice is yielded twice. The caller decides which
        // one counts. Only `member` applies the last-one-counts rule.
        // POSTCONDITION: `key` and `value` are slices of the object's text. `key` excludes its quotes.
        // POSTCONDITION: After null, every later call returns null.
        _ = iterator;
        @panic("TODO: implement json.Members.next");
    }
};

/// Checks that `text` is exactly one JSON value in the canonical form of the file header.
pub fn validate(text: []const u8, options: ValidateOptions) error{SyntaxError}!void {
    // SUBGOAL: Accept exactly the texts of the canonical form, and no other text.
    // INVARIANT: Work and memory are bounded for every input. Nesting is counted up to
    // `options.depth_max`, and no call depth grows with the input (Tiger Style forbids recursion).
    // PRECONDITION: `options.depth_max` is above zero and at most `depth_option_max`.
    // INVARIANT: This is the boundary for bytes that nobody has checked: a wire now, a file later.
    // No assert may depend on the bytes of `text`.

    // SUBGOAL: Name the first byte that breaks the form, for a caller that asks.
    // POSTCONDITION: On success, `options.diagnostics` is unchanged.
    // FAILURE: error.SyntaxError for every other text. A caller that passed diagnostics gets the
    // offset of the first byte that breaks the form, and the rule. A text that ends early, also
    // inside a string or an escape, names its length and the problem `grammar`. Otherwise a bad
    // escape names the offset of its backslash.
    _ = text;
    _ = options;
    @panic("TODO: implement json.validate");
}

/// What kind of value `value` is.
pub fn kind(value: []const u8) Kind {
    // SUBGOAL: Name the kind without a pass over the value.
    // PRECONDITION: `value` passed `validate`, or is a slice that a function of this file returned.
    // POSTCONDITION: The answer depends only on how the text starts.
    _ = value;
    @panic("TODO: implement json.kind");
}

/// The value of the member of `object` whose name is `key`, or null when no member has that name.
pub fn member(object: []const u8, key: []const u8) ?[]const u8 {
    // SUBGOAL: Find a direct member by the bytes of its name.
    // PRECONDITION: `object` is canonical and its kind is object. `key` is a name as it stands
    // between the quotes, in canonical escaping.
    // INVARIANT: Names are compared as bytes. Nothing is decoded.
    // INVARIANT: Only direct members count. A name inside a nested value or inside a string is not
    // a match.

    // SUBGOAL: Agree with JSON.parse about an object that names the key more than once.
    // POSTCONDITION: The result is a slice of `object`. For a repeated key it is the last value.
    _ = object;
    _ = key;
    @panic("TODO: implement json.member");
}

/// The integer that `value` writes, or null when `value` is not a whole number in plain digits.
pub fn integer(value: []const u8) ?u53 {
    // SUBGOAL: Read a record ID, a seq, an index or a count.
    // PRECONDITION: `value` is canonical.
    // INVARIANT: Only plain decimal digits count: no sign, no fraction and no exponent.
    // ASSUMPTION: `1.0` and `1e0` are not IDs, though JavaScript reads both as 1. JSON.stringify
    // writes a whole number below 1e21 as plain digits, so pi never writes the other forms.
    // POSTCONDITION: Null for every other value, and for a number above 2^53 - 1.
    _ = value;
    @panic("TODO: implement json.integer");
}

/// The bytes between the quotes of the string `value`, still escaped.
pub fn stringBody(value: []const u8) []const u8 {
    // SUBGOAL: Give the text that string comparison uses everywhere in this project.
    // PRECONDITION: `value` is canonical and its kind is string.
    // POSTCONDITION: The result is a slice of `value`. Two strings are equal exactly when these
    // bytes are equal.
    _ = value;
    @panic("TODO: implement json.stringBody");
}

/// Starts a walk over the direct elements of `array`.
pub fn elements(array: []const u8) Elements {
    // SUBGOAL: Prepare a walk that holds no memory other than its own fields.
    // PRECONDITION: `array` is canonical and its kind is array.
    // POSTCONDITION: The walk is valid as long as the bytes of `array` are unchanged.
    _ = array;
    @panic("TODO: implement json.elements");
}

/// Starts a walk over the direct members of `object`.
pub fn members(object: []const u8) Members {
    // SUBGOAL: Prepare a walk that holds no memory other than its own fields.
    // PRECONDITION: `object` is canonical and its kind is object.
    // POSTCONDITION: The walk is valid as long as the bytes of `object` are unchanged.
    _ = object;
    @panic("TODO: implement json.members");
}

// Tests. Each test states one claim for you to challenge. The setup and the call are wired. The
// assertion is yours: every test fails with `error.TodoWriteAssertions` until you replace that line.
// Run this file alone with `zig test src/json.zig`. `zig build test` runs it with the others,
// because src/root.zig names this file.
//
// Not declared, because no test in this process can exercise them:
// - A PRECONDITION of `kind`, `member`, `integer`, `stringBody`, `elements` or `members` that does
//   not hold. Those are caller's mistakes, and an assert stops the process.
// - That no call depth grows with the input. A test sees only that deep input is answered.

/// Takes the results of a test whose assertions are not written yet, so that the test compiles.
/// Delete the call together with the `return error.TodoWriteAssertions` line below it.
fn unasserted(results: anytype) void {
    _ = results;
}

/// The diagnostics of a rejected text, or null when `validate` accepts it.
fn rejection(text: []const u8) ?Diagnostics {
    var diagnostics: Diagnostics = .{ .offset = 0, .problem = .grammar };
    validate(text, .{ .diagnostics = &diagnostics, .depth_max = depth_max }) catch return diagnostics;
    return null;
}

// Claim: a character above U+FFFF passes as four UTF-8 bytes and fails as two \u escapes.
test "a character above U+FFFF has one spelling" {
    const as_bytes = rejection("\"\xf0\x9f\x98\x80\"");
    const as_escapes = rejection(
        \\"\ud83d\ude00"
    );

    // TODO(assert): `as_bytes` is null. `as_escapes` names the problem `escape`. Decide which offset
    // it names: the first backslash, or the second.
    unasserted(.{ as_bytes, as_escapes });
    return error.TodoWriteAssertions;
}

// Claim: half of a surrogate pair passes as a lowercase \u escape and fails as the bytes ED A0 BD.
test "half a surrogate pair is an escape, never bytes" {
    const as_escape = rejection(
        \\"half \ud83d pair"
    );
    const as_bytes = rejection("\"half \xed\xa0\xbd pair\"");
    const second_then_first = rejection(
        \\"\ude00\ud83d"
    );

    // TODO(assert): `as_escape` is null. `as_bytes` names the problem `utf8`. `second_then_first` is
    // null, because a second half before a first half is two halves and not a character.
    unasserted(.{ as_escape, as_bytes, second_then_first });
    return error.TodoWriteAssertions;
}

// Claim: an escape that JSON.stringify never writes fails at the offset of its backslash.
test "an escape outside the canonical set is rejected" {
    const slash = rejection(
        \\"a\/b"
    );
    const letter = rejection(
        \\"a\u0041"
    );
    const uppercase_hex = rejection(
        \\"a\u001F"
    );
    const lowercase_hex = rejection(
        \\"a\u001f"
    );

    // TODO(assert): the first three name the problem `escape` at offset 2. `lowercase_hex` is null.
    unasserted(.{ slash, letter, uppercase_hex, lowercase_hex });
    return error.TodoWriteAssertions;
}

// Claim: a line feed in a string fails as a raw byte and as \u000a, and passes only as \n.
test "a control character has one spelling" {
    const raw = rejection("\"a\nb\"");
    const long_escape = rejection(
        \\"a\u000ab"
    );
    const short_escape = rejection(
        \\"a\nb"
    );

    // TODO(assert): `raw` and `long_escape` are rejected, and `short_escape` is null. Decide which
    // problem a raw control byte is: `grammar`, because RFC 8259 forbids it, or `escape`.
    unasserted(.{ raw, long_escape, short_escape });
    return error.TodoWriteAssertions;
}

// Claim: a space or a line feed between two tokens fails, so no accepted text can break a JSONL line.
test "whitespace between tokens is rejected" {
    const compact = rejection(
        \\{"a":[1,2]}
    );
    const spaced = rejection(
        \\{"a": [1,2]}
    );
    const broken_line = rejection("{\"a\":[1,\n2]}");
    const trailing = rejection("{\"a\":[1,2]}\n");

    // TODO(assert): `compact` is null. `spaced` and `broken_line` name the problem `whitespace` at
    // the offset of the whitespace byte. Decide whether `trailing` is `whitespace` or
    // `trailing_bytes`.
    unasserted(.{ compact, spaced, broken_line, trailing });
    return error.TodoWriteAssertions;
}

// Claim: nesting of exactly depth_max passes, and depth_max + 1 fails with the problem `depth`.
test "nesting is limited at depth_max" {
    var text: [2 * (depth_max + 1)]u8 = undefined;
    @memset(text[0 .. depth_max + 1], '[');
    @memset(text[depth_max + 1 ..], ']');
    const at_limit = rejection(text[1 .. text.len - 1]);
    const past_limit = rejection(&text);

    // TODO(assert): `at_limit` is null. `past_limit` names the problem `depth`, at the offset of the
    // bracket that passes the limit.
    unasserted(.{ at_limit, past_limit });
    return error.TodoWriteAssertions;
}

// Claim: a caller's depth_max of 2 accepts a text nested 2 deep and rejects 3, whatever depth_max says.
test "the caller's depth limit counts" {
    var diagnostics: Diagnostics = .{ .offset = 0, .problem = .grammar };
    const at_limit = validate("[[1]]", .{ .diagnostics = &diagnostics, .depth_max = 2 });
    const past_limit = validate("[[[1]]]", .{ .diagnostics = &diagnostics, .depth_max = 2 });

    // TODO(assert): `at_limit` succeeds. `past_limit` is error.SyntaxError, and `diagnostics` names
    // the problem `depth` at offset 2.
    unasserted(.{ at_limit, past_limit, diagnostics });
    return error.TodoWriteAssertions;
}

// Claim: every proper prefix of a valid text is rejected and none stops the process.
test "a text that ends early is a syntax error at its end" {
    const text =
        \\{"a":[1,"x\n",{"b":null}],"c":-1.5e3}
    ;
    var rejected_count: u32 = 0;
    var offset_at_end_count: u32 = 0;
    for (0..text.len) |length| {
        const diagnostics = rejection(text[0..length]) orelse continue;
        rejected_count += 1;
        if (diagnostics.offset == length) offset_at_end_count += 1;
    }

    // TODO(assert): both counts equal `text.len`. This test proves the claim only when it finishes:
    // an assert that depends on input bytes stops it before this line. The prefix that ends right
    // after the backslash of `\n` is one of these prefixes. It names its own length and the problem
    // `grammar`, not `escape`.
    unasserted(.{ rejected_count, offset_at_end_count });
    return error.TodoWriteAssertions;
}

// Claim: when an object names a key twice, member gives the last value, as JSON.parse does.
test "member takes the last of a repeated key" {
    const object =
        \\{"id":1,"other":true,"id":2}
    ;
    const value = member(object, "id");

    // TODO(assert): `value` is the text `2`, and it is a slice of `object`, not a copy.
    unasserted(.{value});
    return error.TodoWriteAssertions;
}

// Claim: member matches direct members only, not a name in a nested object or in a string value.
test "member does not look inside values" {
    const object =
        \\{"a":{"id":1},"b":"\"id\":2","id":3}
    ;
    const direct = member(object, "id");
    const absent = member(object, "i");

    // TODO(assert): `direct` is the text `3`. `absent` is null: a name that is a prefix of another
    // name is not a match.
    unasserted(.{ direct, absent });
    return error.TodoWriteAssertions;
}

// Claim: integer gives null for 1.0, 1e0, -1 and 2^53, and gives 2^53 - 1 for its plain digits.
test "integer reads plain digits up to 2^53 - 1" {
    const fraction = integer("1.0");
    const exponent = integer("1e0");
    const negative = integer("-1");
    const past_limit = integer("9007199254740992");
    const at_limit = integer("9007199254740991");
    const not_a_number = integer("\"1\"");

    // TODO(assert): the first four and `not_a_number` are null. `at_limit` is 9007199254740991.
    unasserted(.{ fraction, exponent, negative, past_limit, at_limit, not_a_number });
    return error.TodoWriteAssertions;
}

// Claim: elements gives each direct element once, in order, as a slice of the input, nested ones whole.
test "elements walks direct elements" {
    const array =
        \\[1,[2,[3]],{"a":[4]},"5,6"]
    ;
    var found: [8][]const u8 = undefined;
    var found_count: u32 = 0;
    var iterator = elements(array);
    while (iterator.next()) |element| {
        found[found_count] = element;
        found_count += 1;
    }
    const after_end = iterator.next();

    // TODO(assert): four elements: `1`, `[2,[3]]`, `{"a":[4]}` and `"5,6"`. Each is a slice of
    // `array`. `after_end` is null.
    unasserted(.{ found, found_count, after_end });
    return error.TodoWriteAssertions;
}

// Claim: members gives a repeated key twice, in text order, with each key still escaped.
test "members walks direct members without choosing" {
    const object =
        \\{"a\n":1,"b":{"a\n":2},"a\n":3}
    ;
    var found: [8]Member = undefined;
    var found_count: u32 = 0;
    var iterator = members(object);
    while (iterator.next()) |found_member| {
        found[found_count] = found_member;
        found_count += 1;
    }

    // TODO(assert): three members. The first and third have the key `a\n` as three bytes (`a`, a
    // backslash and `n`) and the values `1` and `3`. The second value is the whole nested object.
    unasserted(.{ found, found_count });
    return error.TodoWriteAssertions;
}
