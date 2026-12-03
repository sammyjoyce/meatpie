//! jsonl: pi's JSONL file format (spec section 11.3), as pure functions over bytes.
//!
//! Responsibility: name pi's files, write the lines of a batch, and read and check lines. Decide by
//! pi's rules which batches an open recovers from a directory's files, and what a writable open
//! repairs (parity/.oracle/pi/packages/durable/src/storage/jsonl/storage.ts at the pin).
//!
//! Ownership: nothing here does I/O or allocates. Every result is a slice of the caller's bytes or of a
//! buffer that the caller gives. jsonl_log.zig does the I/O.
//!
//! The format:
//! - `main.jsonl` holds one marker for each stored batch,
//!   `{"format":1,"type":"commit","seq":S,"writes":[...]}`. Seqs rise strictly down the file. A marker's
//!   operations are `conversation`, `entry` and `submission` with the record as `value`, `task` with a
//!   terminal task's record as `value`, `document.retire` with `id`, `task.sidecar` with `id` and
//!   `ordinal`, `document.create` with `record` and `ordinal`, and `document.change` with `id` and
//!   `ordinal`. A copy is written as the create that it became.
//! - `task-<id>.jsonl` holds the records of a live task. `doc-<id>.jsonl` holds the content of one
//!   document. A line is `{"format":1,"type":"record","seq":S,"ordinal":N,"payload":P}`, with P
//!   `{"type":"task","value":R}` or `{"type":"document","id":I,"content":C}`, and C
//!   `{"kind":"base","version":V,"value":O}` or `{"kind":"delta","version":V,"ops":[...]}`.
//! - Ordinals number the sidecar records of one batch from 0, in write order. Inside one file,
//!   (seq, ordinal) rises strictly.
//! - A line ends at byte 0x0A. A sidecar name with `.reclaim` appended is a replacement that an open did
//!   not finish. pi ignores every other name.
//! - A document keeps current content only when its scope is not a conversation or its `history` is
//!   `latest`. This is pi's rule for files, and for every record that pi's types allow it gives the same
//!   answer as `storage.Retention`.
//!
//! Reading follows pi, with two limits of this port:
//! - ASSUMPTION: a line is canonical JSON (json.zig), as pi's JSON.stringify writes it. A line that only
//!   a hand edit makes is `error.Corrupt` here, though pi reads it. Such a line has whitespace between
//!   tokens, a byte-order mark, or `1.0` or a negative number where pi wants a safe integer. A sidecar
//!   name whose ID passes 2^53 - 1 is the same.
//! - A value nested deeper than `json.depth_max`, or a marker with more operations than the caller's
//!   buffer, is `error.StorageFull`. pi has neither bound, so this is a capacity and not corruption.
//!
//! Invariants:
//! - Every text that a parse function returns passes `json.validate` with `json.depth_max`, so storage
//!   can take it under its PRECONDITION.
//! - A line that a write function writes parses back to the writes that made it (pair assertion).
//! - The envelope's keys come in pi's order. Records and values go into a line as the bytes that storage
//!   keeps, and come out of a line as the same bytes.
//!
//! Non-goals: I/O, the order of I/O, and anything that holds state across opens.

const std = @import("std");
const testing = std.testing;

const json = @import("json.zig");
const storage = @import("storage.zig");

/// The `format` of every line.
pub const format_version = 1;

/// The name of the file of markers.
pub const main_name = "main.jsonl";

/// Attempts of a read-only open in all, while a writer changes `main.jsonl` (pi's
/// `READ_ONLY_OPEN_ATTEMPTS`).
pub const read_only_open_attempts_max = 5;

/// The deepest nesting of a line. A value sits at most 3 levels inside its line (a marker's `writes`,
/// its operation and the record), so a value at `json.depth_max` fits.
pub const line_depth_max = json.depth_max + 3;

/// The longest name of a sidecar or its replacement, `task-9007199254740991.jsonl.reclaim`.
pub const name_bytes_max = 35;

/// The base that pi gives a create whose base a reclamation removed.
pub const base_reclaimed: storage.Base = .{ .version = 1, .value = "{}" };

/// The two kinds of sidecar.
pub const SidecarKind = enum { doc, task };

/// One sidecar file, named by its kind and the ID of its task or document.
pub const Sidecar = struct { kind: SidecarKind, id: storage.Id };

/// What a name in the directory is to pi.
pub const Name = union(enum) {
    main,
    sidecar: Sidecar,
    /// A replacement of a sidecar that an open did not finish.
    reclaim: Sidecar,
    /// A sidecar or replacement name whose ID passes 2^53 - 1. pi reads it. This port cannot name it.
    sidecar_id_unsafe,
    /// Every other name. pi ignores it.
    other,
};

/// Which of a sidecar's two names to write.
pub const NameForm = enum { sidecar, reclaim };

/// Why bytes from a file cannot be taken.
pub const ParseError = error{
    /// The bytes break pi's format, or a rule of pi's recovery.
    Corrupt,
    /// The bytes are pi's and pass a bound of this port (file header, "Reading").
    StorageFull,
};

/// One complete line of a file, without its 0x0A.
pub const Line = struct {
    text: []const u8,
    /// Where the line starts in the file.
    offset: u32,
};

/// A walk over the complete lines of a file, in order. A torn final line is never yielded.
pub const Lines = struct {
    // Fields: yours.

    /// The next complete line, or null after the last one.
    pub fn next(iterator: *Lines) ?Line {
        // SUBGOAL: Yield each line that ends with 0x0A once, in file order.
        // POSTCONDITION: Bytes after the last 0x0A are never yielded. After null, every later call
        // returns null.
        _ = iterator;
        @panic("TODO: implement jsonl.Lines.next");
    }
};

/// One operation of a marker.
pub const Operation = union(enum) {
    conversation: []const u8,
    entry: []const u8,
    submission: []const u8,
    /// A terminal task's record.
    task: []const u8,
    task_sidecar: TaskSidecar,
    document_create: DocumentCreate,
    document_change: DocumentChange,
    document_retire: storage.DocumentId,

    pub const TaskSidecar = struct { id: storage.TaskId, ordinal: u53 };
    pub const DocumentCreate = struct {
        id: storage.DocumentId,
        record: []const u8,
        /// By pi's rule for files (file header, "The format").
        retention: storage.Retention,
        ordinal: u53,
    };
    pub const DocumentChange = struct { id: storage.DocumentId, ordinal: u53 };
};

/// One marker of `main.jsonl`.
pub const Marker = struct {
    seq: storage.Seq,
    /// A slice of the caller's buffer.
    operations: []const Operation,
};

/// One record of a sidecar.
pub const Record = struct {
    seq: storage.Seq,
    ordinal: u53,
    payload: Payload,

    pub const Payload = union(enum) {
        /// A live task's record.
        task: Task,
        document: Document,
    };
    pub const Task = struct { id: storage.TaskId, record: []const u8 };
    pub const Document = struct { id: storage.DocumentId, content: storage.Content };
};

/// What the files of one directory hold, decided by pi's rules before anything applies or changes.
pub const Plan = struct {
    // Fields: yours. They live in the caller's `scratch`.

    /// One sidecar that the open read.
    pub const File = struct { sidecar: Sidecar, bytes: []const u8 };

    /// One recovered batch. Its texts are slices of the files' bytes.
    pub const Batch = struct { seq: storage.Seq, writes: []const storage.Write };

    /// What a writable open does to one sidecar so that it holds what pi's open leaves.
    pub const Repair = union(enum) {
        keep,
        /// Cut the file to this many bytes, dropping a torn final line and an unconfirmed tail.
        truncate: u32,
        /// Replace the file with its bytes from `start` to `end`, the lines that pi's reclamation keeps.
        replace: Range,
        /// Remove the file, because no read can reach a record in it.
        remove,
    };

    /// A run of bytes of one file, `start` included and `end` excluded.
    pub const Range = struct { start: u32, end: u32 };

    /// Reads every file, and decides what each record is, as pi's `recover` does.
    pub fn init(
        plan: *Plan,
        scratch: []u8,
        main: []const u8,
        sidecars: []const File,
        writes_max: u32,
    ) ParseError!void {
        // SUBGOAL: Read every complete line of `main` and of each sidecar, as pi's `readLines`,
        // `parseMainMarker` and `parseSidecarRecord` read them (`parseMarker`, `parseRecord`).
        // PRECONDITION: No two files name one sidecar. Each file's bytes are at most 2^32 - 1.
        // INVARIANT: A torn final line is ignored, never read.
        // FAILURE: error.Corrupt when seqs do not rise strictly down `main`, or (seq, ordinal) does not
        // rise strictly inside a sidecar. error.StorageFull when the tables do not fit `scratch`, or a
        // marker has more than `writes_max` operations.

        // SUBGOAL: Decide which records are optional, from the whole of `main`, as pi decides.
        // INVARIANT: A record is optional exactly when a later marker made it unreachable. That covers
        // every record of a current-only document that a marker retires, every record of a current-only
        // document before its latest base, and every record of a task whose final operation in `main`
        // is `task`. The latest base is the base record with the highest (seq, ordinal) that a create or
        // change of that document names and that is present.

        // SUBGOAL: Confirm each sidecar record that a marker names, as pi's `confirmRecord` does.
        // FAILURE: error.Corrupt when a record is confirmed twice, a record that is not optional is
        // missing, a present record's kind or ID differs from its operation's, a create's present
        // record holds a delta (also when it is optional), or a confirmed record follows an
        // unconfirmed one in its file.
        // POSTCONDITION: A present record is confirmed whether or not it is optional. A missing
        // optional record is not.
        _ = plan;
        _ = scratch;
        _ = main;
        _ = sidecars;
        _ = writes_max;
        @panic("TODO: implement jsonl.Plan.init");
    }

    /// The next recovered batch in seq order, or null after the last.
    pub fn nextBatch(plan: *Plan, operations: []Operation, writes: []storage.Write) ?Batch {
        // SUBGOAL: Build each marker's writes as pi's recovery builds them.
        // PRECONDITION: `operations` and `writes` each hold `writes_max` items.
        // POSTCONDITION: One batch for each marker, with the marker's seq, also when no write is left.
        // Each operation gives at most one write, in the marker's order. `conversation`, `entry`,
        // `submission`, `task` and `document.retire` give themselves. `task.sidecar` gives its record
        // as a task, and nothing when the record is optional. `document.create` gives a create with
        // its record's base, and `base_reclaimed` when the record is optional or missing.
        // `document.change` gives its record's content, and nothing when the record is optional or
        // missing.

        // SUBGOAL: Hand storage texts that it may take.
        // POSTCONDITION: Every text is a slice of the files' bytes and passes `json.validate` with
        // `json.depth_max`. No write is a copy. `writes` and `operations` are used again by the next
        // call.
        _ = plan;
        _ = operations;
        _ = writes;
        @panic("TODO: implement jsonl.Plan.nextBatch");
    }

    /// What a writable open does to the sidecar at `index` of the `sidecars` that `init` got.
    pub fn repairOf(plan: *const Plan, index: u32) Repair {
        // SUBGOAL: Answer what pi's writable open leaves in this file, as one action.
        // POSTCONDITION: `remove` for the sidecar of a task whose final operation is `task`, and of a
        // retired current-only document, whatever the file holds. `replace` for a current-only
        // document with a latest base, when a confirmed line comes before that base. Its range runs
        // from the base's line to the end of the confirmed lines, which are contiguous. `truncate` when
        // the file has a torn final line or an unconfirmed tail. `keep` otherwise.
        // INVARIANT: No action drops a record that a recovered batch took.
        _ = plan;
        _ = index;
        @panic("TODO: implement jsonl.Plan.repairOf");
    }
};

/// What `name` is to pi.
pub fn classifyName(name: []const u8) Name {
    // SUBGOAL: Match pi's patterns, `^(?:doc|task)-(?:0|[1-9]\d*)\.jsonl$` and the same with `.reclaim`.
    // POSTCONDITION: An ID with a leading zero, a sign or no digit is `other`, as pi's patterns decide.
    // An ID with pi's digits above 2^53 - 1 is `sidecar_id_unsafe`.
    _ = name;
    @panic("TODO: implement jsonl.classifyName");
}

/// Whether an open must see `name` in a listing. It sees sidecars, replacements and the names it refuses.
pub fn keepName(name: []const u8) bool {
    // SUBGOAL: Keep only the names that an open acts on, so that other files cost no buffer.
    // POSTCONDITION: True exactly when `classifyName` answers `sidecar`, `reclaim` or
    // `sidecar_id_unsafe`. `main.jsonl` is read by its name.
    _ = name;
    @panic("TODO: implement jsonl.keepName");
}

/// Writes the name of `sidecar` in the form `form` into `target`.
pub fn writeName(target: *[name_bytes_max]u8, sidecar: Sidecar, form: NameForm) []const u8 {
    // SUBGOAL: Spell the name as pi spells it.
    // POSTCONDITION: The result is a slice of `target`, and `classifyName` reads it back as `sidecar`.
    _ = target;
    _ = sidecar;
    _ = form;
    @panic("TODO: implement jsonl.writeName");
}

/// The sidecar that the record of `write` goes to, or null when the write lives in its marker only.
pub fn sidecarOf(write: *const storage.LogWrite) ?Sidecar {
    // SUBGOAL: Place each write as pi's `encodeCommit` places it.
    // POSTCONDITION: A task that is not terminal goes to its task sidecar. A create and a change go to
    // their document's sidecar. Every other write, a terminal task included, is null.
    _ = write;
    @panic("TODO: implement jsonl.sidecarOf");
}

/// An upper bound on the bytes of the markers and sidecar records of one commit.
pub fn linesBytesMax(text_bytes: u32, write_count: u32) u64 {
    // SUBGOAL: Bound the lines of every commit whose texts total `text_bytes` bytes in `write_count`
    // writes, where each batch holds at least one write.
    // POSTCONDITION: Every commit that storage keeps inside `commit_bytes_max` and `commit_writes_max`
    // fits a buffer of `linesBytesMax(commit_bytes_max, commit_writes_max)` bytes.
    _ = text_bytes;
    _ = write_count;
    @panic("TODO: implement jsonl.linesBytesMax");
}

/// Writes the marker of one batch into `target`, its 0x0A included, and answers its length.
pub fn writeMarker(target: []u8, seq: storage.Seq, writes: []const storage.LogWrite) u32 {
    // SUBGOAL: Write one operation for each write, in write order, as pi's `encodeCommit` does.
    // PRECONDITION: `target` holds the line. A buffer sized by `linesBytesMax` for the commit does.
    // POSTCONDITION: A write with a sidecar (`sidecarOf`) names its record by an ordinal. Ordinals
    // count those writes from 0 in write order.

    // SUBGOAL: Leave a line that every reader of pi's format reads back.
    // POSTCONDITION: Without its 0x0A, the line passes `json.validate` with `line_depth_max`, and
    // `parseMarker` reads `seq` and an operation for each write.
    _ = target;
    _ = seq;
    _ = writes;
    @panic("TODO: implement jsonl.writeMarker");
}

/// Writes the sidecar record of `write` into `target`, its 0x0A included, and answers its length.
pub fn writeRecord(target: []u8, seq: storage.Seq, ordinal: u53, write: *const storage.LogWrite) u32 {
    // SUBGOAL: Write the record that pi's `encodeCommit` writes for this write.
    // PRECONDITION: `sidecarOf(write)` is not null. `ordinal` is the one that `writeMarker` gave it.
    // `target` holds the line.
    // POSTCONDITION: A live task's payload holds its record. A create's payload holds its base, and a
    // change's holds its base or delta, with the version.

    // SUBGOAL: Leave a line that every reader of pi's format reads back.
    // POSTCONDITION: Without its 0x0A, the line passes `json.validate` with `line_depth_max`, and
    // `parseRecord` reads `seq`, `ordinal` and the same payload.
    _ = target;
    _ = seq;
    _ = ordinal;
    _ = write;
    @panic("TODO: implement jsonl.writeRecord");
}

/// Starts a walk over the complete lines of `bytes`.
pub fn lines(bytes: []const u8) Lines {
    // SUBGOAL: Prepare a walk that holds no memory other than its own fields.
    // PRECONDITION: `bytes` is at most 2^32 - 1 bytes long.
    // POSTCONDITION: The walk is valid as long as `bytes` is unchanged.
    _ = bytes;
    @panic("TODO: implement jsonl.lines");
}

/// The length of the complete lines of `bytes`, up to and including the last 0x0A.
pub fn completeBytes(bytes: []const u8) u32 {
    // SUBGOAL: Find where a torn final line starts, as pi's `readLines` does.
    // PRECONDITION: `bytes` is at most 2^32 - 1 bytes long.
    // POSTCONDITION: The length of `bytes` when it is empty or ends with 0x0A, and 0 when it holds no
    // 0x0A.
    _ = bytes;
    @panic("TODO: implement jsonl.completeBytes");
}

/// Reads one line of `main.jsonl` as pi's `parseMainMarker` reads it, operations into `operations`.
pub fn parseMarker(line: []const u8, operations: []Operation) ParseError!Marker {
    // SUBGOAL: Check the line as bytes that nobody has checked.
    // INVARIANT: No assert depends on the bytes of `line`.
    // FAILURE: error.Corrupt unless the line passes `json.validate` with `line_depth_max`, and is an
    // object with `format` 1, `type` `commit`, a `seq` of at least 1, and an array `writes`.
    // FAILURE: error.StorageFull when the line is deeper than `line_depth_max` allows, or holds more
    // operations than `operations`.

    // SUBGOAL: Read each operation as pi's `validateMainOperation` checks it.
    // FAILURE: error.Corrupt for an operation that is not an object with a known `type`, a record
    // without an integer `id`, a `task` whose `state.status` is not `terminal`, or an `id` or
    // `ordinal` that is not an integer. An ordinal below 0 is not an integer here.
    // FAILURE: error.StorageFull for a record nested deeper than `json.depth_max`.
    // POSTCONDITION: `operations` holds the marker's operations in order, and the result's slice is
    // part of it.
    _ = line;
    _ = operations;
    @panic("TODO: implement jsonl.parseMarker");
}

/// Reads one line of a sidecar as pi's `parseSidecarRecord` reads it.
pub fn parseRecord(line: []const u8) ParseError!Record {
    // SUBGOAL: Check the line as bytes that nobody has checked.
    // INVARIANT: No assert depends on the bytes of `line`.
    // FAILURE: error.Corrupt unless the line passes `json.validate` with `line_depth_max`, and is an
    // object with `format` 1, `type` `record`, a `seq` of at least 1, an integer `ordinal`, and an
    // object `payload` with a string `type`.

    // SUBGOAL: Read the payload as pi checks it.
    // FAILURE: error.Corrupt for a task payload whose `value` has no integer `id`, no `state` object,
    // or the status `terminal`. Also for a document payload without an integer `id`, or whose
    // `content` has no `version` of at least 1, or is neither a base with an object `value` nor a
    // delta with an array `ops`. Also for any other payload type.
    // FAILURE: error.StorageFull for a value nested deeper than `json.depth_max`.
    _ = line;
    @panic("TODO: implement jsonl.parseRecord");
}

// Tests. Each test states one claim for you to challenge. The setup and the call are wired. The
// assertion is yours: every test fails with `error.TodoWriteAssertions` until you replace that line.
// Run this file alone with `zig test src/jsonl.zig`. `zig build test` runs it with the others,
// because src/root.zig names this file.
//
// The lines below are the bytes that pi's writer writes, so these tests pin pi's format. Each was
// written by hand from pi's `encodeCommit`. Check one against a directory that pi wrote before you
// trust it.
//
// Not declared, because no test in this process can exercise them:
// - A PRECONDITION of this file that does not hold. Each is a caller's mistake.
// - That a line that pi reads and this file refuses comes only from a hand edit. That is a claim
//   about pi's writer, and the cross-open check of the parity driver tests it.

/// Lines, records and helpers that the tests below share.
const fixtures = struct {
    const task_4_pending =
        \\{"id":4,"conversationId":1,"kind":"test.task","state":{"status":"pending"}}
    ;
    const task_4_terminal =
        \\{"id":4,"conversationId":1,"kind":"test.task","state":{"status":"terminal"}}
    ;
    /// The record of a document that keeps current content only.
    const document_6_record =
        \\{"id":6,"kind":"settings","scope":{"kind":"session"}}
    ;

    const marker_1_task_live =
        \\{"format":1,"type":"commit","seq":1,"writes":[{"type":"conversation","value":{"id":1}},
    ++
        \\{"type":"task.sidecar","id":4,"ordinal":0}]}
    ;
    const marker_2_task_terminal =
        \\{"format":1,"type":"commit","seq":2,"writes":[{"type":"task","value":
    ++ task_4_terminal ++ "}]}";
    const record_1_task_live =
        \\{"format":1,"type":"record","seq":1,"ordinal":0,"payload":{"type":"task","value":
    ++ task_4_pending ++ "}}";
    const record_9_task_live =
        \\{"format":1,"type":"record","seq":9,"ordinal":0,"payload":{"type":"task","value":
    ++ task_4_pending ++ "}}";

    const marker_1_create_6 =
        \\{"format":1,"type":"commit","seq":1,"writes":[{"type":"document.create","record":
    ++ document_6_record ++
        \\,"ordinal":0}]}
    ;
    const marker_2_change_6 =
        \\{"format":1,"type":"commit","seq":2,"writes":[{"type":"document.change","id":6,"ordinal":0}]}
    ;
    const marker_3_retire_6 =
        \\{"format":1,"type":"commit","seq":3,"writes":[{"type":"document.retire","id":6}]}
    ;
    const record_1_base_6 =
        \\{"format":1,"type":"record","seq":1,"ordinal":0,"payload":{"type":"document","id":6,
    ++
        \\"content":{"kind":"base","version":1,"value":{"n":1}}}}
    ;
    const record_2_base_6 =
        \\{"format":1,"type":"record","seq":2,"ordinal":0,"payload":{"type":"document","id":6,
    ++
        \\"content":{"kind":"base","version":1,"value":{"n":2}}}}
    ;

    const task_4: Sidecar = .{ .kind = .task, .id = 4 };
    const task_id_4: storage.TaskId = @fromBackingInt(@as(storage.Id, 4));
    const doc_6: Sidecar = .{ .kind = .doc, .id = 6 };

    /// Room for the tables of a small plan.
    const scratch_bytes = 4096;
    /// Room for the operations of a small marker.
    const writes_max = 8;

    /// Takes the results of a test whose assertions are not written yet, so that the test compiles.
    /// Delete the call together with the `return error.TodoWriteAssertions` line below it.
    fn unasserted(results: anytype) void {
        _ = results;
    }
};

// Claim: a batch of every write kind that writeMarker writes parses back with the same seq, kinds and ordinals.
test "a written marker parses back" {
    const writes = [_]storage.LogWrite{
        .{ .conversation = "{\"id\":1}" },
        .{ .task = .{ .id = fixtures.task_id_4, .status = .pending, .record = fixtures.task_4_pending } },
        .{ .task = .{ .id = fixtures.task_id_4, .status = .terminal, .record = fixtures.task_4_terminal } },
        .{ .document_create = .{
            .id = @fromBackingInt(@as(storage.Id, 6)),
            .record = fixtures.document_6_record,
            .content = .{ .version = 1, .value = "{\"n\":1}" },
        } },
        .{ .document_retire = @fromBackingInt(@as(storage.Id, 6)) },
    };
    var target: [1024]u8 = undefined;
    const length = writeMarker(&target, 7, &writes);
    var operations: [fixtures.writes_max]Operation = undefined;
    const marker = parseMarker(target[0 .. length - 1], &operations);

    // TODO(assert): `marker` has seq 7 and five operations. In order they are conversation,
    // task_sidecar with ordinal 0, task, document_create with ordinal 1 and retention `current_only`,
    // and document_retire. The last byte of `target` is 0x0A.
    fixtures.unasserted(.{ length, marker });
    return error.TodoWriteAssertions;
}

// Claim: a live task's record goes to task-4.jsonl and a terminal task's stays in its marker, as pi places them.
test "a terminal task lives in main and a live task in its sidecar" {
    const live: storage.LogWrite = .{
        .task = .{ .id = fixtures.task_id_4, .status = .running, .record = fixtures.task_4_pending },
    };
    const terminal: storage.LogWrite = .{
        .task = .{ .id = fixtures.task_id_4, .status = .terminal, .record = fixtures.task_4_terminal },
    };
    const sidecar_live = sidecarOf(&live);
    const sidecar_terminal = sidecarOf(&terminal);

    // TODO(assert): `sidecar_live` is `fixtures.task_4`, and `sidecar_terminal` is null.
    fixtures.unasserted(.{ sidecar_live, sidecar_terminal });
    return error.TodoWriteAssertions;
}

// Claim: bytes after the last 0x0A are never a line, and completeBytes ends at that 0x0A.
test "a torn final line is not a line" {
    const bytes = "{\"a\":1}\n{\"b\":2}\n{\"c\":";
    var walk = lines(bytes);
    const first = walk.next();
    const second = walk.next();
    const third = walk.next();
    const complete = completeBytes(bytes);

    // TODO(assert): `first` and `second` are the two objects at offsets 0 and 8. `third` is null.
    // `complete` is 16.
    fixtures.unasserted(.{ first, second, third, complete });
    return error.TodoWriteAssertions;
}

// Claim: names classify as pi's patterns do, and an ID past 2^53 - 1 is unsafe rather than ignored.
test "names are pi's sidecars, replacements and the rest" {
    const sidecar = classifyName("doc-12.jsonl");
    const reclaim = classifyName("task-4.jsonl.reclaim");
    const leading_zero = classifyName("doc-012.jsonl");
    const unsafe = classifyName("doc-9007199254740992.jsonl");
    const main = classifyName(main_name);
    const lock = classifyName("main.jsonl.lock");
    var target: [name_bytes_max]u8 = undefined;
    const written = writeName(&target, fixtures.task_4, .reclaim);

    // TODO(assert): `sidecar` is doc 12, `reclaim` is task 4, `leading_zero` and `lock` are `other`,
    // `unsafe` is `sidecar_id_unsafe`, and `main` is `main`. `written` is "task-4.jsonl.reclaim".
    fixtures.unasserted(.{ sidecar, reclaim, leading_zero, unsafe, main, lock, written });
    return error.TodoWriteAssertions;
}

// Claim: a marker with a space between tokens is Corrupt here, though pi's JSON.parse reads it.
test "a line that only a hand edit makes is corrupt" {
    const spaced =
        \\{"format":1, "type":"commit","seq":1,"writes":[]}
    ;
    const fraction =
        \\{"format":1,"type":"commit","seq":1.0,"writes":[]}
    ;
    var operations: [fixtures.writes_max]Operation = undefined;
    const marker_spaced = parseMarker(spaced, &operations);
    const marker_fraction = parseMarker(fraction, &operations);

    // TODO(assert): both are error.Corrupt. Each is the cost of the ASSUMPTION in the file header.
    fixtures.unasserted(.{ marker_spaced, marker_fraction });
    return error.TodoWriteAssertions;
}

// Claim: a record nested deeper than json.depth_max inside a valid marker is StorageFull, not Corrupt.
test "a value past this port's depth is a capacity, not corruption" {
    const open: [json.depth_max]u8 = @splat('[');
    const close: [json.depth_max]u8 = @splat(']');
    const deep =
        \\{"format":1,"type":"commit","seq":1,"writes":[{"type":"entry","value":{"id":2,"x":
    ++ open ++ close ++ "}}]}";
    var operations: [fixtures.writes_max]Operation = undefined;
    const marker = parseMarker(deep, &operations);

    // TODO(assert): `marker` is error.StorageFull. The record nests `json.depth_max + 1` deep.
    fixtures.unasserted(.{marker});
    return error.TodoWriteAssertions;
}

// Claim: a sidecar line that no marker confirms is a tail to cut, and a confirmed line after it is Corrupt.
test "an unconfirmed tail is cut, and a confirmed record after one is corrupt" {
    const main = fixtures.marker_1_task_live ++ "\n";
    const tail = fixtures.record_1_task_live ++ "\n" ++ fixtures.record_9_task_live ++ "\n";
    const out_of_order = fixtures.record_9_task_live ++ "\n" ++ fixtures.record_1_task_live ++ "\n";
    var scratch: [fixtures.scratch_bytes]u8 = undefined;
    var plan_tail: Plan = undefined;
    const tail_planned = plan_tail.init(
        &scratch,
        main,
        &.{.{ .sidecar = fixtures.task_4, .bytes = tail }},
        fixtures.writes_max,
    );
    const repair = if (tail_planned) |_| plan_tail.repairOf(0) else |_| null;
    var plan_order: Plan = undefined;
    const order_planned = plan_order.init(
        &scratch,
        main,
        &.{.{ .sidecar = fixtures.task_4, .bytes = out_of_order }},
        fixtures.writes_max,
    );

    // TODO(assert): `tail_planned` succeeds and `repair` is `truncate` to the length of the first
    // record's line. `order_planned` is error.Corrupt, because (seq, ordinal) falls inside the file.
    fixtures.unasserted(.{ tail_planned, repair, order_planned });
    return error.TodoWriteAssertions;
}

// Claim: a marker that confirms a live task's record that no sidecar holds fails the plan as Corrupt.
test "a missing required record is corrupt" {
    const main = fixtures.marker_1_task_live ++ "\n";
    var scratch: [fixtures.scratch_bytes]u8 = undefined;
    var plan: Plan = undefined;
    const planned = plan.init(&scratch, main, &.{}, fixtures.writes_max);

    // TODO(assert): `planned` is error.Corrupt.
    fixtures.unasserted(.{planned});
    return error.TodoWriteAssertions;
}

// Claim: when a task's final operation is terminal, its sidecar record is not applied, and the sidecar is removed.
test "a terminal task's sidecar is reclaimed whole" {
    const main = fixtures.marker_1_task_live ++ "\n" ++ fixtures.marker_2_task_terminal ++ "\n";
    const sidecar = fixtures.record_1_task_live ++ "\n";
    var scratch: [fixtures.scratch_bytes]u8 = undefined;
    var plan: Plan = undefined;
    try plan.init(&scratch, main, &.{.{ .sidecar = fixtures.task_4, .bytes = sidecar }}, fixtures.writes_max);
    var operations: [fixtures.writes_max]Operation = undefined;
    var writes_first: [fixtures.writes_max]storage.Write = undefined;
    const first = plan.nextBatch(&operations, &writes_first);
    const repair = plan.repairOf(0);

    // TODO(assert): `first` has seq 1 and one write, the conversation. The task's live record is not
    // applied, because the terminal record of seq 2 replaces it. `repair` is `remove`.
    fixtures.unasserted(.{ first, repair });
    return error.TodoWriteAssertions;
}

// Claim: a create whose base record a reclamation removed recovers with pi's empty base at version 1.
test "a create whose base was reclaimed gets the empty base" {
    const main = fixtures.marker_1_create_6 ++ "\n" ++ fixtures.marker_2_change_6 ++ "\n";
    // pi's reclamation kept only the latest base, the record of seq 2.
    const sidecar = fixtures.record_2_base_6 ++ "\n";
    var scratch: [fixtures.scratch_bytes]u8 = undefined;
    var plan: Plan = undefined;
    try plan.init(&scratch, main, &.{.{ .sidecar = fixtures.doc_6, .bytes = sidecar }}, fixtures.writes_max);
    var operations: [fixtures.writes_max]Operation = undefined;
    var writes_first: [fixtures.writes_max]storage.Write = undefined;
    const first = plan.nextBatch(&operations, &writes_first);
    var writes_second: [fixtures.writes_max]storage.Write = undefined;
    const second = plan.nextBatch(&operations, &writes_second);

    // TODO(assert): `first` creates document 6 with `base_reclaimed`. `second` changes it to the
    // base `{"n":2}`. Read `first` before the second call, because they share `operations`.
    fixtures.unasserted(.{ first, second });
    return error.TodoWriteAssertions;
}

// Claim: a current-only document's sidecar keeps the lines from its latest base on, as one contiguous range.
test "a current-only document keeps its latest base" {
    const main = fixtures.marker_1_create_6 ++ "\n" ++ fixtures.marker_2_change_6 ++ "\n";
    const first_line = fixtures.record_1_base_6 ++ "\n";
    const sidecar = first_line ++ fixtures.record_2_base_6 ++ "\n";
    var scratch: [fixtures.scratch_bytes]u8 = undefined;
    var plan: Plan = undefined;
    try plan.init(&scratch, main, &.{.{ .sidecar = fixtures.doc_6, .bytes = sidecar }}, fixtures.writes_max);
    const repair = plan.repairOf(0);

    // TODO(assert): `repair` is `replace` from `first_line.len` to `sidecar.len`.
    fixtures.unasserted(.{repair});
    return error.TodoWriteAssertions;
}

// Claim: a retired current-only document's sidecar is removed, and its create recovers with the empty base.
test "a retired current-only document is reclaimed whole" {
    const main = fixtures.marker_1_create_6 ++ "\n" ++ fixtures.marker_3_retire_6 ++ "\n";
    const sidecar = fixtures.record_1_base_6 ++ "\n";
    var scratch: [fixtures.scratch_bytes]u8 = undefined;
    var plan: Plan = undefined;
    try plan.init(&scratch, main, &.{.{ .sidecar = fixtures.doc_6, .bytes = sidecar }}, fixtures.writes_max);
    var operations: [fixtures.writes_max]Operation = undefined;
    var writes: [fixtures.writes_max]storage.Write = undefined;
    const first = plan.nextBatch(&operations, &writes);
    const repair = plan.repairOf(0);

    // TODO(assert): `first` creates document 6 with `base_reclaimed`, although its base is present,
    // as pi's recovery does. `repair` is `remove`.
    fixtures.unasserted(.{ first, repair });
    return error.TodoWriteAssertions;
}

// Claim: one marker that names the record (task-4, seq 1, ordinal 0) twice fails the plan as Corrupt.
test "a record confirmed twice is corrupt" {
    const marker_twice =
        \\{"format":1,"type":"commit","seq":1,"writes":[{"type":"task.sidecar","id":4,"ordinal":0},
    ++
        \\{"type":"task.sidecar","id":4,"ordinal":0}]}
    ;
    const main = marker_twice ++ "\n";
    const sidecar = fixtures.record_1_task_live ++ "\n";
    var scratch: [fixtures.scratch_bytes]u8 = undefined;
    var plan: Plan = undefined;
    const planned = plan.init(
        &scratch,
        main,
        &.{.{ .sidecar = fixtures.task_4, .bytes = sidecar }},
        fixtures.writes_max,
    );

    // TODO(assert): `planned` is error.Corrupt, as pi's `confirmRecord` fails.
    fixtures.unasserted(.{planned});
    return error.TodoWriteAssertions;
}

// Claim: a marker whose seq is not above the one before it fails the plan as Corrupt.
test "seqs that do not rise are corrupt" {
    const main = fixtures.marker_1_task_live ++ "\n" ++ fixtures.marker_1_task_live ++ "\n";
    const sidecar = fixtures.record_1_task_live ++ "\n";
    var scratch: [fixtures.scratch_bytes]u8 = undefined;
    var plan: Plan = undefined;
    const planned = plan.init(
        &scratch,
        main,
        &.{.{ .sidecar = fixtures.task_4, .bytes = sidecar }},
        fixtures.writes_max,
    );

    // TODO(assert): `planned` is error.Corrupt.
    fixtures.unasserted(.{planned});
    return error.TodoWriteAssertions;
}
