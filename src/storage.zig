//! storage: pi-durable's storage, generic over the log that makes it last.
//!
//! Responsibility: keep conversations, entries, tasks, submissions and documents in memory, store commits
//! batch by batch, and answer reads and ordered scans, with the behavior of pi-durable's storage at the pin
//! (parity/SCOPE.md; parity/.oracle/pi/packages/durable/src/storage/memory.ts and jsonl/storage.ts).
//! `StorageType(Log)` holds all state. `Log` is a compile-time parameter that keeps the state past the
//! process. `MemoryLog` keeps nothing, as pi's MemoryStorage. `JsonlLogType(Io)` (jsonl_log.zig) keeps
//! pi's JSONL directory, as pi's JsonlStorage.
//!
//! Ownership:
//! - `init` allocates all memory from `Options`, once, and the log's `init` recovers what the log keeps,
//!   once. `deinit` frees it. No other call allocates.
//! - A commit copies what it keeps. The caller may change or free its bytes when `commit` returns, also
//!   before the callback runs.
//! - A record that a read returns is borrowed from storage and is valid until the next `commit` call.
//!   Every `commit` call ends every borrow, whatever its outcome, because it may reclaim and move bytes.
//! - A document value is written into a buffer that the caller supplies.
//! - A rebuild uses scratch memory that `init` allocates (`Options.replay_scratch_bytes_max`). So
//!   `document` takes `*Self`. It changes nothing that a read can observe.
//!   ASSUMPTION: the design says only that the caller supplies the buffer of a value.
//! - `init` also allocates a buffer of `document_bytes_max` bytes that holds the text of a copy's
//!   base, between its rebuild and its `put` into ContentStore. `Replay.write` writes into a target
//!   that does not overlap the scratch, and ContentStore takes bytes only through `put`.
//!   ASSUMPTION: this buffer. The design says only that the caller supplies the buffer of a value
//!   that a read returns.
//! - A replay that reads stored content ends before the next `ContentStore.reserve`, because a
//!   reserve moves the bytes that the replay keeps slices of (Replay.zig, "Ownership";
//!   ContentStore.zig, `reserve`).
//! - The log copies what it stages before `stage` returns, so no byte that storage holds is pinned while
//!   the log writes.
//!
//! Records are canonical JSON text (json.zig), kept as given. Storage reads these index fields and
//! nothing else, so a layer above can add fields with no change here:
//! - conversation: `id`, and when present `parent.conversationId`, `parent.at`,
//!   `owner.conversationId`, `owner.taskId`.
//! - entry: `id`, `conversationId`, and when present `head`.
//! - task: `id`, `conversationId`, `kind`, `state.status`, `abortRequested`, `background`.
//! - submission: `id`, `conversationId`, `status`, and when present `requestId`.
//! - document record: `id`, `kind`, `scope.kind` with `scope.conversationId` or `scope.taskId`, and
//!   when present `key`, `history`, `fork`.
//! Strings in these fields are compared as their escaped bytes (`json.stringBody`).
//!
//! Commit rules. Each batch is judged against the state that the batches before it leave:
//! - C1. A conversation, entry, document_create or document_copy names an ID that no stored record
//!   of any table has, and that no earlier write of the batch names.
//! - C2. A task or submission names an ID that no stored record of another table has, and that no
//!   earlier write of the batch names for another table. A second write of one task or one
//!   submission in a batch replaces the first.
//! - C3. A document has at most one content write in a batch (create, copy or change), and at most
//!   one retire.
//! - C4. A change names a stored document that is not retired. A retire names such a document, or
//!   one that the same batch creates or copies.
//! - C5. A delta has the version of the document's newest content.
//! - C6. After the batch, no address (kind, scope and key) has two current documents.
//! - C7. A copy's source is stored, and no write of the batch creates, copies to, changes or
//!   retires it. The source is alive at the copy's point, and when the point is a seq the source
//!   keeps history. Source and new record are both in conversation scope, and agree in kind, key,
//!   history and fork. The source's value at the copy's point can be rebuilt, meaning that `document`
//!   would not answer `DocumentCorrupt`. pi refuses a copy whose source it cannot rebuild. A source
//!   whose value passes a bound of this storage breaks no rule ("Capacity").
//!
//! What a write does, where document writes act the same in any order inside their batch:
//! - conversation, entry: stored for good. An entry remembers the seq of its batch.
//! - task, submission: stored in place of the record with that ID.
//! - document_create: a new document whose lifetime starts at the batch's seq, holding the base.
//! - document_copy: the same, holding a base with the value and version that the source had at the
//!   copy's point, in the state before the batch. Later changes to the source do not reach it.
//! - document_change: the base or delta becomes the document's newest content at the batch's seq.
//! - document_retire: the lifetime ends at the batch's seq. A document is alive at seq `s` when
//!   `created_at <= s` and `s < retired_at`, so a create and a retire in one batch give no lifetime.
//!
//! History. A document keeps history when its scope is a conversation and its `history` is
//! `rewindable`. Every other document keeps current content only.
//!
//! Capacity. Storage is full only when what a read can still reach does not fit beside the batch.
//! Bytes that no read can reach are reclaimed first. No read can reach:
//! - a task or submission record that a later write replaced;
//! - content of a document that keeps current content only, older than its newest base;
//! - all content of such a document once it is retired.
//! Entries, conversations, document records and the content of a document that keeps history are
//! never reclaimed. ContentStore.zig holds the bytes and reclaims what Storage releases. This file
//! decides what no read can reach.
//! A batch also does not fit when the commit's texts or writes would pass `commit_bytes_max` or
//! `commit_writes_max`, or when a copy's source has a value that `document` would answer with
//! `DocumentTooLarge`. pi has none of these bounds and stores such a batch.
//!
//! Commit order. A commit judges, applies and stages each batch before it judges the next one:
//! - A batch applies when `commit` reaches it. From then on reads and `mintId` answer the state after
//!   it, also while the log writes it.
//! - The first batch that is refused or does not fit ends the commit. It and every later batch change
//!   nothing and use no seq. The batches before it stay applied, as in pi.
//! - The callback runs once, after the log holds every applied batch, and names them.
//! Memory runs ahead of the log, as in pi's JsonlStorage. pi also makes a read wait until the log holds
//! what memory holds, and this storage answers at once. pi's Session cannot see the difference. A
//! Session read waits for the publication of every commit that writes what it reads (spec section 4),
//! and pi's answer after the wait is the same memory (parity/SCOPE.md, "JSONL slice").
//!
//! The log contract. `Log` declares what `MemoryLog` declares, with the same meaning:
//! - `Options`, `OpenError`, `Publish` and `PublishCallback`.
//! - `init` makes the log and hands every batch that it recovers to a `Recovery`, in seq order.
//! - `stage` copies one applied batch. It cannot fail, because storage keeps each commit inside
//!   `commit_bytes_max` and `commit_writes_max`, and the log sizes its buffers from them.
//! - `publish` makes every staged batch last, and calls back once. A log that does I/O calls back from
//!   its loop, never before `publish` returns. `MemoryLog` calls back before it returns.
//! - `deinit` frees the log. No publish is in flight.
//!
//! Invariants:
//! - IDs come from one namespace across the five tables, from 0 to 2^53 - 1. The first `mintId` of a
//!   new storage answers 2, because ID 1 is the root conversation's.
//! - The first stored batch of a new storage has seq 1. Each stored batch has the seq after the one
//!   before it. After a recovery the next seq follows the last recovered seq, and pi's files may hold
//!   gaps.
//! - Caller's mistakes are asserted and have no error. Every PRECONDITION in this file is one. The
//!   parity probe answers pi's failure for each of them before it calls storage. A broken commit
//!   rule is the exception. `commit` answers those as `refused`, in pi's order. `conversation` and
//!   `documentRecord` give what the probe needs for the read failures.
//! - Only fatal failures are errors. They are `IdSpaceExhausted`, `DocumentCorrupt`, `DocumentTooLarge`
//!   and the errors of `init`. `commit` has no error. Its outcome says what it stored.
//!   ASSUMPTION: `DocumentCorrupt` and `DocumentTooLarge`. The design names only `StorageFull`, which
//!   is now an outcome. Neither is a rule that the caller of the failing call broke.
//! - After the outcome `io_failed` the only legal call is `deinit`. pi poisons its storage the same way.
//! - One thread uses a storage. At most one commit is in flight, and none when `deinit` runs.
//!
//! Non-goals: the SQLite backend, and use from more than one thread.
//! Not in this slice: a closed state (a call after `deinit` is a caller's mistake), and cancellation.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

/// A record ID of any table.
pub const Id = u53;

/// The number of one stored batch.
pub const Seq = u53;

/// ASSUMPTION: one distinct type for each table's IDs, so that a call cannot swap a conversation ID
/// and an entry ID. pi has that mistake as two overloads of one method.
pub const ConversationId = enum(u53) { root = 1, _ };
pub const EntryId = enum(u53) { _ };
pub const TaskId = enum(u53) { _ };
pub const SubmissionId = enum(u53) { _ };
pub const DocumentId = enum(u53) { _ };

/// The fixed capacities of one storage.
/// ASSUMPTION: these seven. The design says only that capacities are fixed and come from here. Add or
/// split them when your layout needs another bound.
pub const Options = struct {
    /// Records of all five tables together. A replaced task or submission counts once.
    record_count_max: u32,
    /// Bases and deltas of all documents together, as far as a read can still reach them.
    revision_count_max: u32,
    /// Bytes of record text and document content, as far as a read can still reach them.
    content_bytes_max: u32,
    /// Bytes of the largest document value. A base is at most this long, and a buffer of this size
    /// holds every value that `document` writes.
    document_bytes_max: u32,
    /// Bytes of scratch memory for one rebuild of a document value (Replay.zig). It bounds the working
    /// form, which is not the text. A value whose working form does not fit fails its read with
    /// `DocumentTooLarge`.
    replay_scratch_bytes_max: u32,
    /// Writes of all batches of one commit together. A log sizes its buffers from it, and a recovered
    /// batch has at most this many writes.
    commit_writes_max: u32,
    /// Bytes of text of all batches of one commit together. They count records, base values and
    /// operations, a copy's base included. A log sizes its buffers from it.
    commit_bytes_max: u32,
};

/// A complete document value. `value` is the canonical text of the value, a JSON object.
pub const Base = struct {
    /// pi's version is a safe integer above zero.
    version: u53,
    value: []const u8,
};

/// A change to a document value. `operations` is the canonical text of an array of operations
/// (Replay.zig).
pub const Delta = struct {
    version: u53,
    operations: []const u8,
};

pub const Content = union(enum) { base: Base, delta: Delta };

/// The moment a document read looks at: the present, or the state that the batch with a seq left.
pub const DocumentPoint = union(enum) { current, seq: Seq };

/// One write of a batch. Each text is the canonical JSON of pi's record of that name.
/// ASSUMPTION: the envelope is a Zig union and only records and content are JSON text.
pub const Write = union(enum) {
    conversation: []const u8,
    entry: []const u8,
    task: []const u8,
    submission: []const u8,
    document_create: DocumentCreate,
    document_copy: DocumentCopy,
    document_change: DocumentChange,
    document_retire: DocumentId,

    pub const DocumentCreate = struct { record: []const u8, content: Base };
    pub const DocumentCopy = struct { record: []const u8, source_id: DocumentId, source_at: DocumentPoint };
    pub const DocumentChange = struct { id: DocumentId, content: Content };
};

/// Where a document lives.
pub const Scope = union(enum) { session, conversation: ConversationId, task: TaskId };

/// The logical identity of a document. `kind` and `key` are string bodies in canonical escaping. A
/// null key names the singleton, not every member of a family.
pub const DocumentAddress = struct { kind: []const u8, scope: Scope, key: ?[]const u8 };

pub const TaskStatus = enum { pending, running, waiting, sleeping, completing, terminal };
pub const SubmissionStatus = enum { queued, placed, done, unanswered };

/// Filters are joined by "and". A null filter matches every record.
pub const ConversationQuery = struct { owner_conversation_id: ?ConversationId, owner_task_id: ?TaskId };
pub const EntryQuery = struct {
    conversation_id: ConversationId,
    /// Both bounds include their ID.
    entry_id_min: ?EntryId,
    entry_id_max: ?EntryId,
};
pub const TaskQuery = struct {
    conversation_id: ?ConversationId,
    /// A string body in canonical escaping.
    kind: ?[]const u8,
    status: ?TaskStatus,
    abort_requested: ?bool,
    background: ?bool,
};
pub const SubmissionQuery = struct { conversation_id: ?ConversationId, status: ?SubmissionStatus };
pub const DocumentQuery = struct {
    scope: Scope,
    at: DocumentPoint,
    /// A string body in canonical escaping.
    kind: ?[]const u8,
};

/// ID order: `ascending` is oldest first.
pub const ScanOrder = enum { ascending, descending };

/// Where the next page of a scan starts. It carries the scan's order, so a scan cannot continue in the
/// other order. Storage makes the cursors that it returns. A host layer that carries one across a
/// boundary rebuilds it from its own form and checks it there.
/// A cursor belongs to the scan function and the query that made it. Storage cannot tell when a
/// caller uses it with another, and the page then has no meaning. pi has the same rule.
pub const Cursor = struct { after: Id, order: ScanOrder };

/// How a scan starts: at the first record in an order, or after the last record of the page before.
pub const ScanFrom = union(enum) { start: ScanOrder, cursor: Cursor };

/// What a scan wrote into the caller's `items`.
pub const Page = struct {
    count: u32,
    /// Null exactly when no later record matches.
    next: ?Cursor,
};

/// The five tables. IDs come from one namespace across them.
pub const Table = enum { conversation, entry, task, submission, document };

/// Why pi refuses a batch. Each tag is a refusal code of the wire protocol (parity/PROTOCOL.md, table
/// "Failures"), and its payload holds the members of that code.
/// Two refusal codes of that table are absent. `document_exists` is absent because rule C1 refuses
/// that write first as `id_taken`, as pi does. `document_delta_without_base` is absent because a
/// create carries a base by type, and every stored document that is not retired holds content. A
/// layer that parses pi's wire form answers it there.
pub const Refusal = union(enum) {
    /// The ID belongs to a record that this write cannot replace.
    id_taken: IdTaken,
    /// One batch writes an ID a second time, and the second write is a conversation, an entry or a
    /// document.
    id_written_twice: Id,
    /// One batch writes an ID a second time as another record type, and the second write is a task
    /// or a submission.
    id_two_types: Id,
    /// One batch gives a document more than one creation or change.
    document_content_twice: DocumentId,
    /// One batch retires a document twice.
    document_retired_twice: DocumentId,
    /// A change or a retirement names a document that does not exist.
    document_unknown: DocumentId,
    /// A change or a retirement names a retired document.
    document_retired: DocumentId,
    /// A delta carries another version than the stored content.
    document_version_needs_base: DocumentId,
    /// The batch would leave two current documents at one kind, scope and key.
    document_address_occupied,
    /// A copy's source is missing, is changed by the same batch, cannot be rebuilt, or does not match
    /// the new record. The ID is the new document's.
    document_copy_rejected: DocumentId,

    pub const IdTaken = struct {
        id: Id,
        /// The table of the record that holds the ID.
        table: Table,
    };
};

/// What one commit stored, reported once to its callback.
pub const Outcome = union(enum) {
    /// Every batch is stored.
    stored: Stored,
    /// The batches of `stored` are stored. The batch after them broke a rule, and no later batch was
    /// judged. pi answers the same, with the same refusal.
    refused: Refused,
    /// The batches of `stored` are stored. The batch after them did not fit (file header, "Capacity").
    /// pi has no such answer.
    storage_full: Stored,
    /// The log failed. Every batch of the commit was applied to memory, and which of them the log holds
    /// is unknown. Only `deinit` is legal from now on.
    io_failed,

    /// The first batches of one commit, all stored. Batch `i` has seq `seq_first + i`, for `i` below
    /// `count`. With a count of 0, `seq_first` is the seq that the next stored batch gets.
    pub const Stored = struct { seq_first: Seq, count: u32 };

    pub const Refused = struct { stored: Stored, refusal: Refusal };
};

/// One applied write, as storage hands it to its log. A copy has become a create that holds the
/// source's value. IDs and the task status come from the index fields, so a log need not read a
/// record to place it.
pub const LogWrite = union(enum) {
    conversation: []const u8,
    entry: []const u8,
    submission: []const u8,
    task: Task,
    document_create: DocumentCreate,
    document_change: Write.DocumentChange,
    document_retire: DocumentId,

    pub const Task = struct { id: TaskId, status: TaskStatus, record: []const u8 };
    pub const DocumentCreate = struct { id: DocumentId, record: []const u8, content: Base };
};

/// What a log's `init` hands each batch that it recovers to. Storage makes it, and it is valid only
/// while the log's `init` runs.
/// ASSUMPTION: a context pointer and two function pointers. A log type that names the storage type
/// would make the two generic types depend on each other.
pub const Recovery = struct {
    context: *anyopaque,
    /// Applies one recovered batch at its stored seq, as pi's recovery replays a marker.
    apply_batch: *const fn (context: *anyopaque, seq: Seq, writes: []const Write) RecoveryError!void,
    /// Returns storage to the state of a new storage, for a read-only open that starts over.
    reset: *const fn (context: *anyopaque) void,
};

/// Why a recovered batch cannot be applied.
pub const RecoveryError = error{
    /// The batch breaks a commit rule at its seq, or a text lacks an index field of its record. pi
    /// fails its open as corrupt for the first.
    Corrupt,
    /// The batch does not fit a capacity of this storage. pi has no such failure.
    StorageFull,
};

/// What a document keeps. A document keeps history when its scope is a conversation and its
/// `history` is `rewindable`. Every other document keeps current content only (file header,
/// "History").
pub const Retention = enum { history, current_only };

pub const StoredEntry = struct {
    record: []const u8,
    /// The seq of the batch that stored the entry.
    commit_seq: Seq,
};

/// One document from its creation to its retirement. A document that is made again at the same
/// address is a new one with a new ID.
pub const DocumentRecord = struct {
    /// The record text as committed. It has no `createdAt` and no `retiredAt`.
    record: []const u8,
    created_at: Seq,
    /// Null while the document is current.
    retired_at: ?Seq,
    /// What the document keeps (file header, "History").
    retention: Retention,
};

pub const StoredDocument = struct {
    record: DocumentRecord,
    /// The version of the base that the value was rebuilt from.
    version: u53,
    /// A slice of the caller's buffer.
    value: []const u8,
    /// How many deltas followed that base, up to the point of the read.
    deltas_since_base: u32,
};

/// The storage of pi's MemoryStorage. No state outlives the process.
pub const MemoryStorage = StorageType(MemoryLog);

/// The storage `Options`, under a name that `MemoryLog` can reach past its own `Options`.
const StorageOptions = Options;

/// The log of a storage that keeps nothing past its process. It holds every batch as soon as storage
/// stages it.
pub const MemoryLog = struct {
    // Fields: yours. They go here, above the declarations: this project puts a struct's fields first.

    /// A memory log has nothing to configure.
    pub const Options = struct {};

    /// A memory log cannot fail to open.
    pub const OpenError = error{};

    /// The state of one publish while it is in flight. The caller keeps it at one address until the
    /// callback runs.
    pub const Publish = struct {
        // Fields: yours.
    };

    /// Runs once for each publish. A memory log never fails.
    pub const PublishCallback = *const fn (publish: *Publish, result: error{IoFailed}!void) void;

    /// Makes an empty log. It recovers nothing.
    pub fn init(
        log: *MemoryLog,
        gpa: Allocator,
        options: *const MemoryLog.Options,
        storage_options: *const StorageOptions,
        recovery: Recovery,
    ) OpenError!void {
        // SUBGOAL: Start with no batch, as pi's MemoryStorage starts.
        // POSTCONDITION: `recovery` is never called, so storage stays as `StorageType.init` made it.
        // INVARIANT: Nothing is allocated.
        _ = log;
        _ = gpa;
        _ = options;
        _ = storage_options;
        _ = recovery;
        @panic("TODO: implement MemoryLog.init");
    }

    /// Ends the log.
    pub fn deinit(log: *MemoryLog, gpa: Allocator) void {
        // SUBGOAL: End the log, and make a later use fail loudly in a safe build.
        // PRECONDITION: No publish is in flight. A memory publish completes before it returns, so this
        // holds by construction.
        _ = log;
        _ = gpa;
        @panic("TODO: implement MemoryLog.deinit");
    }

    /// Takes one applied batch. A memory log keeps no copy, because memory already holds it.
    pub fn stage(log: *MemoryLog, seq: Seq, writes: []const LogWrite) void {
        // SUBGOAL: Accept the batch with the effects of a log that holds it at once.
        // PRECONDITION: `seq` is above the seq of every batch staged before.
        // POSTCONDITION: Nothing of `writes` is kept.
        _ = log;
        _ = seq;
        _ = writes;
        @panic("TODO: implement MemoryLog.stage");
    }

    /// Reports every staged batch as held.
    pub fn publish(log: *MemoryLog, completion: *Publish, callback: PublishCallback) void {
        // SUBGOAL: Report success once.
        // PRECONDITION: A batch is staged and no publish is in flight.
        // POSTCONDITION: `callback` ran once, with success, before this returns.
        // ASSUMPTION: before it returns. A memory log has no loop to run it later, so a commit over
        // this log reports before `commit` returns.
        _ = log;
        _ = completion;
        _ = callback;
        @panic("TODO: implement MemoryLog.publish");
    }
};

/// The storage over the log `Log` (file header, "The log contract").
pub fn StorageType(comptime Log: type) type {
    return struct {
        // Fields: yours. They go here, above the declarations: this project puts a struct's fields first.

        /// The state of one commit while it is in flight. The caller keeps it at one address until the
        /// callback runs, and finds its own state from it with `@fieldParentPtr`.
        pub const Commit = struct {
            // Fields: yours. It holds the log's `Log.Publish`, so a commit needs no memory of its own.
        };

        /// Runs once for each commit, with what it stored.
        pub const Callback = *const fn (completion: *Commit, outcome: Outcome) void;

        /// ziglint rule Z022 names the `@This()` of a type that a function returns `Self`.
        const Self = @This();

        comptime {
            // The log contract (file header). A missing declaration fails the build here.
            _ = Log.Options;
            _ = Log.OpenError;
            _ = Log.Publish;
            _ = Log.PublishCallback;
            _ = &Log.init;
            _ = &Log.deinit;
            _ = &Log.stage;
            _ = &Log.publish;
        }

        /// Makes `storage` a storage with fixed capacities, holding what the log recovers.
        pub fn init(
            storage: *Self,
            gpa: Allocator,
            options: *const Options,
            log_options: *const Log.Options,
        ) (error{OutOfMemory} || Log.OpenError)!void {
            // SUBGOAL: Take every byte that this storage will ever use, now.
            // PRECONDITION: Every capacity in `options` is above zero.
            // INVARIANT: No later call allocates, so no later call fails for lack of system memory.

            // SUBGOAL: Start with the state of a new pi storage.
            // POSTCONDITION: No record is stored. The next `mintId` answers 2. The next seq is 1.

            // SUBGOAL: Take every batch that the log recovers, at its stored seq.
            // INVARIANT: A recovered batch passes rules C1 to C6 at its seq, as pi's recovery checks
            // (`recoverBatch`).
            // POSTCONDITION: The state equals the state that pi's open of the same log gives. The next
            // seq follows the last recovered seq. `mintId` answers above every recovered ID.
            // FAILURE: An error of the log's `init`, or error.OutOfMemory, leaves nothing allocated.
            _ = storage;
            _ = gpa;
            _ = options;
            _ = log_options;
            @panic("TODO: implement StorageType.init");
        }

        /// Frees what `init` allocated. `gpa` is the allocator that `init` got.
        pub fn deinit(storage: *Self, gpa: Allocator) void {
            // SUBGOAL: Release everything, the log included, and make a later use of `storage` fail
            // loudly in a safe build.
            // ziglint reports rule Z030 on this stub until the body does that.
            // PRECONDITION: No commit is in flight.
            // POSTCONDITION: Every borrowed result is invalid.
            _ = storage;
            _ = gpa;
            @panic("TODO: implement StorageType.deinit");
        }

        /// Applies and stages each batch of `batches` in order, until one is refused or does not fit,
        /// and reports what is stored through `callback` once the log holds it.
        pub fn commit(
            storage: *Self,
            completion: *Commit,
            batches: []const []const Write,
            callback: Callback,
        ) void {
            // SUBGOAL: Judge each batch against the state that the batches before it leave, in pi's
            // order of refusals (`checkBatch`).
            // PRECONDITION: `batches` holds a batch, and every batch holds a write.
            // PRECONDITION: Every text passes `json.validate` with `json.depth_max` and has the index
            // fields of its record. A base value is an object of at most `document_bytes_max` bytes.
            // PRECONDITION: No commit is in flight, no commit reported `io_failed`, and the log can
            // write (jsonl_log.zig, `Options.access`).
            // POSTCONDITION: A refused batch ends the commit with `refused`. It and every later batch
            // change nothing and use no seq.

            // SUBGOAL: Find room for each batch before it applies (file header, "Capacity").
            // INVARIANT: Bytes that no read can reach are reclaimed before a batch is found not to fit.
            // FAILURE: A batch that does not fit ends the commit with `storage_full`. It and every
            // later batch change nothing and use no seq.

            // SUBGOAL: Apply each batch that passed, with its own seq, and stage it in the log.
            // POSTCONDITION: Every write has the effect that the file header states. From now on reads
            // and `mintId` observe the batch, also before the callback runs.
            // POSTCONDITION: Storage and the log keep no pointer into `batches`. `mintId` answers
            // above every ID that the batch stored.

            // SUBGOAL: Report once, after the log holds every applied batch.
            // POSTCONDITION: `callback` runs once with `completion`. With no applied batch, or with a
            // log that holds a batch at once, it runs before `commit` returns.
            // FAILURE: A log that fails reports `io_failed`. Memory keeps every applied batch, and
            // only `deinit` is legal from then on.
            _ = storage;
            _ = completion;
            _ = batches;
            _ = callback;
            @panic("TODO: implement StorageType.commit");
        }

        /// Judges one batch against the state that storage holds now, and answers the refusal that pi
        /// gives, or null.
        fn checkBatch(storage: *Self, writes: []const Write) ?Refusal {
            // SUBGOAL: Judge `writes` by rules C1 to C7 against the state that storage holds now.
            // PRECONDITION: Every text passes `json.validate` and has the index fields of its record.
            // INVARIANT: Nothing that a read can observe changes, and no seq or ID is used. The check
            // allocates nothing.

            // SUBGOAL: Answer the refusal that pi answers when the batch breaks more than one rule.
            // POSTCONDITION: The order is pi's (parity/.oracle/pi/packages/durable/src/storage/memory.ts,
            // `prepareCommit`). The copies (C7) come first in write order, then IDs (C1, C2) in write
            // order, then content and retire counts (C3) in write order, then each document's state
            // (C4, C5) in the order of its first write in the batch, and the addresses (C6) last.
            // Inside one document `document_unknown` comes before `document_retired`, and that before
            // `document_version_needs_base`.
            // POSTCONDITION: Null exactly when the batch may apply as the next batch.
            // FAILURE: A copy whose source would read as `DocumentCorrupt` is `document_copy_rejected`,
            // not an error, because pi refuses it. A source that would read as `DocumentTooLarge` is
            // not a refusal. `commit` ends with `storage_full`, because pi stores that copy.
            _ = storage;
            _ = writes;
            @panic("TODO: implement StorageType.checkBatch");
        }

        /// Applies one batch that the log recovered, at its stored seq. `Recovery.apply_batch` points
        /// here, with `context` pointing at the storage.
        fn recoverBatch(context: *anyopaque, seq: Seq, writes: []const Write) RecoveryError!void {
            // SUBGOAL: Check bytes from a file before they reach a PRECONDITION of this file.
            // PRECONDITION: `seq` is above every seq stored before. No write is a copy. Every text
            // passes `json.validate`. The log checked these as it parsed its file.
            // FAILURE: error.Corrupt when a text lacks an index field of its record. Nothing applies.
            // ASSUMPTION: pi may accept a record without an index field. pi's writer never writes one.

            // SUBGOAL: Apply the batch at `seq` as a commit applies it, by the same rules and the same
            // capacity.
            // FAILURE: error.Corrupt when the batch breaks a rule at `seq`, as pi's recovery fails
            // when its check refuses a marker. error.StorageFull when the batch does not fit.
            // POSTCONDITION: The next seq follows `seq`. A batch with no write moves the seq only.
            // POSTCONDITION: Storage keeps no pointer into `writes`.
            _ = context;
            _ = seq;
            _ = writes;
            @panic("TODO: implement StorageType.recoverBatch");
        }

        /// Forgets every recovered batch. `Recovery.reset` points here.
        fn recoverReset(context: *anyopaque) void {
            // SUBGOAL: Return to the state of a new storage, so that a read-only open can start again.
            // POSTCONDITION: The state is the one that `init` starts with, and nothing is allocated.
            _ = context;
            @panic("TODO: implement StorageType.recoverReset");
        }

        /// Answers an ID that no record has and that no earlier call answered.
        pub fn mintId(storage: *Self) error{IdSpaceExhausted}!Id {
            // SUBGOAL: Hand out IDs in rising order from the one namespace.
            // POSTCONDITION: The result is above every ID that this storage minted and above every ID
            // that it stores or applied. Scans order by ID as creation order, and the layers above
            // rely on that. An ID minted and never stored may come again after a reopen, as in pi.
            // FAILURE: error.IdSpaceExhausted when the next ID would pass 2^53 - 1. Every later call
            // fails the same way. Reads and commits still work.
            _ = storage;
            @panic("TODO: implement StorageType.mintId");
        }

        /// The record of the conversation `id`, or null.
        pub fn conversation(storage: *const Self, id: ConversationId) ?[]const u8 {
            // SUBGOAL: Answer one exact lookup.
            // POSTCONDITION: The bytes are the ones that the commit gave, borrowed until the next
            // `commit` call.
            // POSTCONDITION: Null when no conversation has this ID, also when a record of another
            // table has.
            _ = storage;
            _ = id;
            @panic("TODO: implement StorageType.conversation");
        }

        /// Writes conversations that match `query` into `items`, in the order that `from` names.
        pub fn scanConversations(
            storage: *const Self,
            query: *const ConversationQuery,
            from: ScanFrom,
            items: [][]const u8,
        ) Page {
            // SUBGOAL: Give the next page of matching conversations in ID order.
            // PRECONDITION: `items` has room for a record. Its length is the page's limit.
            // INVARIANT: A page continues strictly past the ID in its cursor, so a record that a
            // commit adds between two pages cannot make a page repeat or skip a record that was
            // already there.
            // POSTCONDITION: `count` records are in `items`, borrowed until the next `commit` call.

            // SUBGOAL: Say whether the scan has more.
            // POSTCONDITION: `next` is null exactly when no later conversation matches. Otherwise it
            // continues this scan in this order.
            _ = storage;
            _ = query;
            _ = from;
            _ = items;
            @panic("TODO: implement StorageType.scanConversations");
        }

        /// The entry `id` with the seq of its batch, or null.
        pub fn entry(storage: *const Self, id: EntryId) ?StoredEntry {
            // SUBGOAL: Answer one exact lookup by the entry's ID alone.
            // POSTCONDITION: The record is borrowed until the next `commit` call. `commit_seq` is the
            // seq that a document read needs to see the state that this entry was stored with.
            _ = storage;
            _ = id;
            @panic("TODO: implement StorageType.entry");
        }

        /// The entry `id` when the conversation `conversation_id` can see it, or null.
        pub fn entryVisible(storage: *const Self, conversation_id: ConversationId, id: EntryId) ?StoredEntry {
            // SUBGOAL: Answer a lookup through one conversation's view of history.
            // PRECONDITION: The conversation is stored.
            // INVARIANT: A conversation sees its own entries, and those of every ancestor up to the
            // entry that its line forked at, that entry included. An entry that an ancestor got after
            // the fork point is not visible, also when one batch stored it together with the fork
            // point.
            // POSTCONDITION: Null for an entry that exists and is not visible here.
            _ = storage;
            _ = conversation_id;
            _ = id;
            @panic("TODO: implement StorageType.entryVisible");
        }

        /// The newest entry with a `head` field that `conversation_id` can see, or null.
        pub fn findLatestHeadMarker(
            storage: *const Self,
            conversation_id: ConversationId,
            entry_id_max: ?EntryId,
        ) ?[]const u8 {
            // SUBGOAL: Find the marker that starts the active context of a conversation.
            // PRECONDITION: The conversation is stored.
            // INVARIANT: Visibility is the same as in `entryVisible`.
            // POSTCONDITION: With `entry_id_max`, only entries up to and including that ID count. Null
            // means no upper bound.
            // POSTCONDITION: The result is the marker's record, borrowed until the next `commit` call.
            _ = storage;
            _ = conversation_id;
            _ = entry_id_max;
            @panic("TODO: implement StorageType.findLatestHeadMarker");
        }

        /// Writes entries that `query.conversation_id` can see into `items`.
        pub fn scanEntries(
            storage: *const Self,
            query: *const EntryQuery,
            from: ScanFrom,
            items: [][]const u8,
        ) Page {
            // SUBGOAL: Give the next page of visible entries inside the query's bounds.
            // PRECONDITION: The conversation is stored. `items` has room for a record.
            // INVARIANT: Visibility is the same as in `entryVisible`.
            // INVARIANT: Descending order gives the conversation's own entries first and then each
            // ancestor's. Ascending order gives the oldest ancestor's first. Inside one conversation
            // the order is by ID.

            // SUBGOAL: Say whether the scan has more.
            // POSTCONDITION: The rules of `scanConversations` for `count`, `next` and continuing hold.
            _ = storage;
            _ = query;
            _ = from;
            _ = items;
            @panic("TODO: implement StorageType.scanEntries");
        }

        /// The newest record of the task `id`, or null.
        pub fn task(storage: *const Self, id: TaskId) ?[]const u8 {
            // SUBGOAL: Answer one exact lookup.
            // POSTCONDITION: The bytes are those of the last write of this task, borrowed until the
            // next `commit` call. No earlier record of the task can be read.
            _ = storage;
            _ = id;
            @panic("TODO: implement StorageType.task");
        }

        /// Writes tasks that match `query` into `items`.
        pub fn scanTasks(storage: *const Self, query: *const TaskQuery, from: ScanFrom, items: [][]const u8) Page {
            // SUBGOAL: Give the next page of matching tasks in ID order.
            // PRECONDITION: `items` has room for a record.
            // INVARIANT: A task matches by its newest record only. A write that changes its status
            // moves it from one status's scan to the other's.

            // SUBGOAL: Say whether the scan has more.
            // POSTCONDITION: The rules of `scanConversations` for `count`, `next` and continuing hold.
            _ = storage;
            _ = query;
            _ = from;
            _ = items;
            @panic("TODO: implement StorageType.scanTasks");
        }

        /// The newest record of the submission `id`, or null.
        pub fn submission(storage: *const Self, id: SubmissionId) ?[]const u8 {
            // SUBGOAL: Answer one exact lookup.
            // POSTCONDITION: The bytes are those of the last write of this submission, borrowed until
            // the next `commit` call.
            _ = storage;
            _ = id;
            @panic("TODO: implement StorageType.submission");
        }

        /// Writes submissions that match `query` into `items`.
        pub fn scanSubmissions(
            storage: *const Self,
            query: *const SubmissionQuery,
            from: ScanFrom,
            items: [][]const u8,
        ) Page {
            // SUBGOAL: Give the next page of matching submissions in ID order.
            // PRECONDITION: `items` has room for a record.
            // INVARIANT: A submission matches by its newest record only.

            // SUBGOAL: Say whether the scan has more.
            // POSTCONDITION: The rules of `scanConversations` for `count`, `next` and continuing hold.
            _ = storage;
            _ = query;
            _ = from;
            _ = items;
            @panic("TODO: implement StorageType.scanSubmissions");
        }

        /// The submission of `conversation_id` whose newest record has the request ID `request_id`, or
        /// null.
        pub fn submissionByRequest(
            storage: *const Self,
            conversation_id: ConversationId,
            request_id: []const u8,
        ) ?[]const u8 {
            // SUBGOAL: Let a caller that repeats a request find the submission that it already made.
            // PRECONDITION: `request_id` is a string body in canonical escaping.
            // INVARIANT: Request IDs are separate for each conversation. The same one in two
            // conversations names two submissions.
            // POSTCONDITION: The result is the newest record of that submission. When a later write
            // gave the submission another request ID, the old one finds nothing.
            _ = storage;
            _ = conversation_id;
            _ = request_id;
            @panic("TODO: implement StorageType.submissionByRequest");
        }

        /// The document `id`, alive or retired, or null.
        pub fn documentRecord(storage: *const Self, id: DocumentId) ?DocumentRecord {
            // SUBGOAL: Answer one exact lookup, alive or retired.
            // POSTCONDITION: Null when no document has this ID, also when a record of another table
            // has it.
            // POSTCONDITION: `record` is borrowed until the next `commit` call.
            // POSTCONDITION: `retention` says whether a read at a seq is legal (`document`'s
            // PRECONDITION).
            _ = storage;
            _ = id;
            @panic("TODO: implement StorageType.documentRecord");
        }

        /// The document at `address` at the point `at`, or null.
        pub fn findDocument(
            storage: *const Self,
            address: *const DocumentAddress,
            at: DocumentPoint,
        ) ?DocumentRecord {
            // SUBGOAL: Turn a logical address into the one document that held it at a point.
            // INVARIANT: An address has at most one document alive at any point (rule C6).
            // POSTCONDITION: For `.current`, the document that is not retired. For a seq, the document
            // whose lifetime holds that seq. A retired document stays findable at the seqs of its
            // lifetime, whether or not it keeps history.
            // POSTCONDITION: `record` is borrowed until the next `commit` call.
            _ = storage;
            _ = address;
            _ = at;
            @panic("TODO: implement StorageType.findDocument");
        }

        /// Rebuilds the value of the document `id` at the point `at` into `target`, or answers null.
        pub fn document(
            storage: *Self,
            id: DocumentId,
            at: DocumentPoint,
            target: []u8,
        ) error{ DocumentCorrupt, DocumentTooLarge }!?StoredDocument {
            // SUBGOAL: Decide whether the document has a value at the point.
            // PRECONDITION: A point that is a seq needs a document whose `retention` is `history`
            // (`documentRecord`). This holds whether or not the document is alive at that seq.
            // POSTCONDITION: Null for an unknown ID, for `.current` on a retired document, and for a
            // seq outside the lifetime. This call never follows a newer document at the same address.

            // SUBGOAL: Rebuild the value from the newest base at or before the point and the deltas
            // after that base up to the point.
            // PRECONDITION: `target` holds the value. A buffer of `document_bytes_max` bytes always
            // does.
            // POSTCONDITION: `value` is a slice of `target`, so it outlives later commits.
            // `record.record` is borrowed until the next `commit` call.
            // FAILURE: error.DocumentCorrupt when the content cannot be rebuilt, because an operation
            // is invalid (Replay.zig) or a delta has another version than the base before it.
            // FAILURE: error.DocumentTooLarge when the rebuilt text passes `document_bytes_max`
            // (`Replay.textBytes`), or when the working form passes `replay_scratch_bytes_max` at its
            // base or after any delta, also when the final value would fit. pi has neither bound. A
            // commit cannot see the size that a delta leads to, so this shows only when a value is
            // rebuilt.
            // INVARIANT: A failed read changes nothing, and later reads and commits still work.
            _ = storage;
            _ = id;
            _ = at;
            _ = target;
            @panic("TODO: implement StorageType.document");
        }

        /// Writes the documents that are alive in exactly `query.scope` at `query.at` into `items`.
        pub fn scanDocuments(
            storage: *const Self,
            query: *const DocumentQuery,
            from: ?Cursor,
            items: []DocumentRecord,
        ) Page {
            // SUBGOAL: Give the next page of one scope's documents in ascending ID order.
            // PRECONDITION: `items` has room for a record.
            // PRECONDITION: `from` is null or the `next` of an earlier page of this scan, and its
            // order is ascending.
            // INVARIANT: Only the exact scope counts: a conversation's scan gives no document of its
            // ancestors, of its tasks or of the session.
            // POSTCONDITION: With `from`, only documents above its ID count. Null starts at the lowest.

            // SUBGOAL: Say whether the scan has more.
            // POSTCONDITION: The rules of `scanConversations` for `count`, `next` and continuing hold.
            // A `next` cursor is ascending.
            _ = storage;
            _ = query;
            _ = from;
            _ = items;
            @panic("TODO: implement StorageType.scanDocuments");
        }
    };
}

// Tests. Each test states one claim for you to challenge. The setup and the call are wired. The
// assertion is yours: every test fails with `error.TodoWriteAssertions` until you replace that line.
// Run this file alone with `zig test src/storage.zig`. `zig build test` runs it with the others,
// because src/root.zig names this file.
//
// These tests use `MemoryStorage`, whose log holds a batch at once, so every callback runs before
// `commit` returns. The tests of a log that reports later are in jsonl_log.zig.
//
// These tests aim at what the parity driver cannot see, because its wire copies every value and its
// scripts are small: who owns bytes, how long a result is valid, the fixed capacity, and what is
// reclaimed. The driver compares records, scans, documents and seqs once the probe exists.
//
// Not declared, because no test in this process can exercise them:
// - A PRECONDITION of this file that does not hold (an unknown conversation, a seq read of a document
//   that keeps current content only, a commit after `io_failed`). Each is a caller's mistake, and an
//   assert stops the process. A test for one needs a child process.
// - A borrowed record that is used after a commit. The contract gives it no meaning.
// - That no call but `init` allocates. Only `init` and `deinit` receive an allocator.
// - `recoverBatch` and `recoverReset`. Only a log reaches them, so jsonl_log.zig tests them.

/// Records, capacities and helpers that the tests below share.
const fixtures = struct {
    /// Small capacities, so that a test reaches them in a few writes.
    const options_small: Options = .{
        .record_count_max = 16,
        .revision_count_max = 16,
        .content_bytes_max = 1024,
        .document_bytes_max = 256,
        .replay_scratch_bytes_max = 4096,
        .commit_writes_max = 16,
        .commit_bytes_max = 4096,
    };

    /// The capacities of `options_small`, with room for at most two task records in one commit.
    const options_commit_small: Options = .{
        .record_count_max = 16,
        .revision_count_max = 16,
        .content_bytes_max = 1024,
        .document_bytes_max = 256,
        .replay_scratch_bytes_max = 4096,
        .commit_writes_max = 16,
        .commit_bytes_max = 400,
    };

    const log_options: MemoryLog.Options = .{};

    const conversation_root =
        \\{"id":1}
    ;
    const entry_2 =
        \\{"id":2,"conversationId":1,"kind":"note","data":{"text":"two"}}
    ;
    const entry_3 =
        \\{"id":3,"conversationId":1,"kind":"note","data":{"text":"three"}}
    ;
    const entry_last_id =
        \\{"id":9007199254740991,"conversationId":1,"kind":"note"}
    ;
    const task_4_pending =
        \\{"id":4,"conversationId":1,"kind":"test.task","version":1,"input":null,
    ++
        \\"state":{"status":"pending","checkpoint":{"phase":"ready"}},"background":false,"abortRequested":false}
    ;
    const task_4_running =
        \\{"id":4,"conversationId":1,"kind":"test.task","version":1,"input":null,
    ++
        \\"state":{"status":"running","checkpoint":{"phase":"ready"}},"background":false,"abortRequested":false}
    ;
    /// The record of a document that keeps history.
    const document_5_record =
        \\{"id":5,"kind":"notes","scope":{"kind":"conversation","conversationId":1},
    ++
        \\"history":"rewindable","fork":"asOf"}
    ;
    /// The record of a document that keeps current content only.
    const document_6_record =
        \\{"id":6,"kind":"settings","scope":{"kind":"session"}}
    ;
    /// A second conversation, so that a copy of document 5 into its scope has a free address.
    const conversation_9 =
        \\{"id":9}
    ;
    /// A copy of document 5 into conversation 9. It agrees with document 5 in kind, key, history and
    /// fork, so rule C7 holds. Its scope differs, so rule C6 holds.
    const document_7_copy_record =
        \\{"id":7,"kind":"notes","scope":{"kind":"conversation","conversationId":9},
    ++
        \\"history":"rewindable","fork":"asOf"}
    ;
    /// A document in the scope of document 5, at another address.
    const document_8_record =
        \\{"id":8,"kind":"notes","key":"b","scope":{"kind":"conversation","conversationId":1},
    ++
        \\"history":"rewindable","fork":"asOf"}
    ;
    /// Two values of 90 bytes each.
    const value_first =
        \\{"n":1,"padding":"0123456789012345678901234567890123456789012345678901234567890123456789"}
    ;
    const value_second =
        \\{"n":2,"padding":"0123456789012345678901234567890123456789012345678901234567890123456789"}
    ;

    /// Two entries of 653 bytes each. One fits `options_small.content_bytes_max` and two do not.
    const padding_600: [600]u8 = @splat('x');
    const entry_100_large = "{\"id\":100,\"conversationId\":1,\"kind\":\"note\",\"data\":\"" ++ padding_600 ++ "\"}";
    const entry_200_large = "{\"id\":200,\"conversationId\":1,\"kind\":\"note\",\"data\":\"" ++ padding_600 ++ "\"}";

    /// A batch of operations that adds 300 characters to the string at `text`.
    const padding_300: [300]u8 = @splat('y');
    const operations_grow = "[[\"a\",[\"text\"],\"" ++ padding_300 ++ "\"]]";

    const entry_id_2: EntryId = @fromBackingInt(@as(Id, 2));
    const entry_id_3: EntryId = @fromBackingInt(@as(Id, 3));
    const entry_id_200: EntryId = @fromBackingInt(@as(Id, 200));
    const task_id_4: TaskId = @fromBackingInt(@as(Id, 4));
    const document_id_5: DocumentId = @fromBackingInt(@as(Id, 5));
    const document_id_6: DocumentId = @fromBackingInt(@as(Id, 6));
    const document_id_7: DocumentId = @fromBackingInt(@as(Id, 7));
    const document_id_8: DocumentId = @fromBackingInt(@as(Id, 8));

    /// How many commits of a test loop stored their batch, and the outcome that stopped the loop.
    const Progress = struct {
        stored_count: u32,
        stopped_by: ?Outcome,
    };

    /// Keeps the outcome of one commit for the test that started it.
    const Waiter = struct {
        completion: MemoryStorage.Commit,
        outcome: ?Outcome,

        fn onCommit(completion: *MemoryStorage.Commit, outcome: Outcome) void {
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

    /// Commits `batches` and answers the outcome. The memory log reports before `commit` returns, so
    /// a missing outcome stops the test.
    fn commitBatches(storage: *MemoryStorage, batches: []const []const Write) Outcome {
        var waiter: Waiter = .{ .completion = undefined, .outcome = null };
        storage.commit(&waiter.completion, batches, Waiter.onCommit);
        return waiter.outcome.?;
    }

    /// Commits `writes` as one batch, and answers its seq when it is stored.
    fn commitBatch(storage: *MemoryStorage, writes: []const Write) error{BatchNotStored}!Seq {
        const outcome = commitBatches(storage, &.{writes});
        if (outcome == .stored) {
            return outcome.stored.seq_first;
        } else {
            return error.BatchNotStored;
        }
    }

    /// A write that creates the document of `record` with the base `value` at version 1.
    fn create(record: []const u8, value: []const u8) Write {
        return .{ .document_create = .{ .record = record, .content = .{ .version = 1, .value = value } } };
    }

    /// A write that copies the document `source_id`, as it was at `source_at`, into the document of `record`.
    fn copy(record: []const u8, source_id: DocumentId, source_at: DocumentPoint) Write {
        return .{ .document_copy = .{ .record = record, .source_id = source_id, .source_at = source_at } };
    }

    /// A write that gives the document `id` the new base `value` at version 1.
    fn changeBase(id: DocumentId, value: []const u8) Write {
        return .{ .document_change = .{ .id = id, .content = .{ .base = .{ .version = 1, .value = value } } } };
    }

    /// A write that gives the document `id` the delta `operations` at version 1.
    fn changeDelta(id: DocumentId, operations: []const u8) Write {
        const content_delta: Delta = .{ .version = 1, .operations = operations };
        return .{ .document_change = .{ .id = id, .content = .{ .delta = content_delta } } };
    }

    /// Commits `first` and `second` in turn, one batch each, `round_count` times or until a batch is not
    /// stored.
    fn commitInTurn(storage: *MemoryStorage, first: Write, second: Write, round_count: u32) Progress {
        var progress: Progress = .{ .stored_count = 0, .stopped_by = null };
        for (0..round_count) |round| {
            const write = if (round % 2 == 0) first else second;
            const outcome = commitBatches(storage, &.{&.{write}});
            if (outcome == .stored) {
                progress.stored_count += 1;
            } else {
                progress.stopped_by = outcome;
                break;
            }
        }
        return progress;
    }
};

// Claim: bytes that the caller overwrites after commit returns do not change what a later read gives.
test "a commit copies the bytes that it keeps" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    var text: [fixtures.entry_2.len]u8 = undefined;
    @memcpy(&text, fixtures.entry_2);
    _ = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .entry = &text },
    });
    @memset(&text, 'x');
    const stored = storage.entry(fixtures.entry_id_2);

    // TODO(assert): `stored.record` equals `fixtures.entry_2`, and its bytes are not inside `text`.
    fixtures.unasserted(.{stored});
    return error.TodoWriteAssertions;
}

// Claim: a record borrowed from a read is unchanged after a scan and a document rebuild, with no commit.
test "only a commit ends a borrow" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    _ = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .entry = fixtures.entry_2 },
        .{ .task = fixtures.task_4_pending },
        fixtures.create(fixtures.document_5_record, fixtures.value_first),
    });
    const borrowed = storage.entry(fixtures.entry_id_2);
    var items: [4][]const u8 = undefined;
    var target: [fixtures.options_small.document_bytes_max]u8 = undefined;
    const page = storage.scanTasks(
        &.{ .conversation_id = null, .kind = null, .status = null, .abort_requested = null, .background = null },
        .{ .start = .ascending },
        &items,
    );
    const rebuilt = try storage.document(fixtures.document_id_5, .current, &target);

    // TODO(assert): `borrowed.record` still equals `fixtures.entry_2`. The page holds one task. The value of
    // `rebuilt` is inside `target`, and its record is still readable.
    fixtures.unasserted(.{ borrowed, page, rebuilt });
    return error.TodoWriteAssertions;
}

// Claim: a batch that does not fit ends its commit as storage_full with a count of 0, uses no seq and moves no ID.
test "a full storage stores nothing of the batch that does not fit" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    const seq_first = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .entry = fixtures.entry_100_large },
    });
    const minted_before = try storage.mintId();
    const full = fixtures.commitBatches(&storage, &.{&.{.{ .entry = fixtures.entry_200_large }}});
    const minted_after = try storage.mintId();
    const refused_entry = storage.entry(fixtures.entry_id_200);
    const seq_next = try fixtures.commitBatch(&storage, &.{.{ .entry = fixtures.entry_2 }});

    // TODO(assert): `full` is `storage_full` with a count of 0 and `seq_first + 1` as its first seq.
    // `minted_after` is `minted_before + 1` and not 201. `refused_entry` is null. `seq_next` is
    // `seq_first + 1`.
    fixtures.unasserted(.{ seq_first, minted_before, full, minted_after, refused_entry, seq_next });
    return error.TodoWriteAssertions;
}

// Claim: when the second batch of a commit does not fit, the first stays stored and readable, as pi keeps it.
test "a commit keeps the batches before one that does not fit" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    const seq_first = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .entry = fixtures.entry_100_large },
    });
    const batch_small = [_]Write{.{ .entry = fixtures.entry_2 }};
    const batch_large = [_]Write{.{ .entry = fixtures.entry_200_large }};
    const batch_after = [_]Write{.{ .entry = fixtures.entry_3 }};
    const batches = [_][]const Write{ &batch_small, &batch_large, &batch_after };
    const full = fixtures.commitBatches(&storage, &batches);
    const entry_of_first_batch = storage.entry(fixtures.entry_id_2);
    const entry_of_last_batch = storage.entry(fixtures.entry_id_3);

    // TODO(assert): `full` is `storage_full` with a count of 1 and `seq_first + 1` as its first seq.
    // `entry_of_first_batch` holds `fixtures.entry_2` at seq `seq_first + 1`. `entry_of_last_batch`
    // is null, because the batch after the full one is not judged.
    fixtures.unasserted(.{ seq_first, full, entry_of_first_batch, entry_of_last_batch });
    return error.TodoWriteAssertions;
}

// Claim: a refused batch ends the commit with pi's refusal, keeps the batches before it, and judges none after.
test "a refused batch keeps the batches before it" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    const batch_root = [_]Write{.{ .conversation = fixtures.conversation_root }};
    const batch_2 = [_]Write{.{ .entry = fixtures.entry_2 }};
    const batch_2_again = [_]Write{.{ .entry = fixtures.entry_2 }};
    const batch_3 = [_]Write{.{ .entry = fixtures.entry_3 }};
    const batches = [_][]const Write{ &batch_root, &batch_2, &batch_2_again, &batch_3 };
    const refused = fixtures.commitBatches(&storage, &batches);
    const stored_2 = storage.entry(fixtures.entry_id_2);
    const stored_3 = storage.entry(fixtures.entry_id_3);
    const seq_next = try fixtures.commitBatch(&storage, &.{.{ .entry = fixtures.entry_3 }});

    // TODO(assert): `refused` is `refused` with a count of 2 from seq 1, and the refusal `id_taken`
    // with the ID 2 and the table `entry`. `stored_2` is at seq 2. `stored_3` is null. `seq_next` is
    // 3, because a refused batch uses no seq.
    fixtures.unasserted(.{ refused, stored_2, stored_3, seq_next });
    return error.TodoWriteAssertions;
}

// Claim: batch i of one commit gets the seq of batch 0 plus i, and the next commit follows the last.
test "seqs rise by one for each stored batch" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    const batch_root = [_]Write{.{ .conversation = fixtures.conversation_root }};
    const batch_2 = [_]Write{.{ .entry = fixtures.entry_2 }};
    const batch_3 = [_]Write{.{ .entry = fixtures.entry_3 }};
    const batches = [_][]const Write{ &batch_root, &batch_2, &batch_3 };
    const stored = fixtures.commitBatches(&storage, &batches);
    const stored_2 = storage.entry(fixtures.entry_id_2);
    const stored_3 = storage.entry(fixtures.entry_id_3);
    const seq_next = try fixtures.commitBatch(&storage, &.{.{ .task = fixtures.task_4_pending }});

    // TODO(assert): `stored` is `stored` with seq 1 first and a count of 3. The commit seqs of the
    // two entries are 2 and 3. `seq_next` is 4.
    fixtures.unasserted(.{ stored, stored_2, stored_3, seq_next });
    return error.TodoWriteAssertions;
}

// Claim: a later batch of one commit can change a document that an earlier batch of it created.
test "a batch is judged against the batches before it" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    const batch_create = [_]Write{
        .{ .conversation = fixtures.conversation_root },
        fixtures.create(fixtures.document_5_record, fixtures.value_first),
    };
    const batch_change = [_]Write{fixtures.changeDelta(fixtures.document_id_5,
        \\[["s",["n"],7]]
    )};
    const batches = [_][]const Write{ &batch_create, &batch_change };
    const stored = fixtures.commitBatches(&storage, &batches);
    var target_created: [fixtures.options_small.document_bytes_max]u8 = undefined;
    var target_current: [fixtures.options_small.document_bytes_max]u8 = undefined;
    const created = try storage.document(fixtures.document_id_5, .{ .seq = 1 }, &target_created);
    const current = try storage.document(fixtures.document_id_5, .current, &target_current);

    // TODO(assert): `stored` holds both batches. `created` holds `n` 1 with 0 deltas since its base.
    // `current` holds `n` 7 with 1.
    fixtures.unasserted(.{ stored, created, current });
    return error.TodoWriteAssertions;
}

// Claim: a document value in the caller's buffer is unchanged by a later commit and a later rebuild.
test "a document value belongs to the caller's buffer" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    _ = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        fixtures.create(fixtures.document_5_record, fixtures.value_first),
    });
    var target_before: [fixtures.options_small.document_bytes_max]u8 = undefined;
    var target_after: [fixtures.options_small.document_bytes_max]u8 = undefined;
    const before = try storage.document(fixtures.document_id_5, .current, &target_before);
    _ = try fixtures.commitBatch(&storage, &.{fixtures.changeBase(fixtures.document_id_5, fixtures.value_second)});
    const after = try storage.document(fixtures.document_id_5, .current, &target_after);

    // TODO(assert): the value of `before` still parses to `fixtures.value_first` after the commit, and the
    // value of `after` parses to `fixtures.value_second`. Decide whether the record of `before` may still
    // be read here: the contract says that a commit ends that borrow.
    fixtures.unasserted(.{ before, after });
    return error.TodoWriteAssertions;
}

// Claim: more replacements of one task than content_bytes_max could hold unreclaimed all succeed.
test "a replaced task record is reclaimed" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    _ = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .task = fixtures.task_4_pending },
    });
    const progress = fixtures.commitInTurn(
        &storage,
        .{ .task = fixtures.task_4_running },
        .{ .task = fixtures.task_4_pending },
        64,
    );
    const newest = storage.task(fixtures.task_id_4);

    // TODO(assert): 64 writes are stored and nothing stopped the loop. 64 records of 173 bytes
    // are 11,072 bytes, and the capacity is 1,024. `newest` equals `fixtures.task_4_pending`.
    fixtures.unasserted(.{ progress, newest });
    return error.TodoWriteAssertions;
}

// Claim: a store at capacity takes a replacement of equal size, because the replaced record's bytes count as free.
test "a full storage replaces a task with one of equal size" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    // The root (8 bytes), entry 100 (653 bytes) and task 4 (173 bytes) leave 190 of 1,024 bytes.
    _ = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .entry = fixtures.entry_100_large },
        .{ .task = fixtures.task_4_pending },
    });
    const progress = fixtures.commitInTurn(
        &storage,
        .{ .task = fixtures.task_4_running },
        .{ .task = fixtures.task_4_pending },
        8,
    );

    // TODO(assert): 8 writes are stored. Change the fixture until the free bytes are fewer than one
    // task record, if you want the edge exact. The replacement must still fit.
    fixtures.unasserted(.{progress});
    return error.TodoWriteAssertions;
}

// Claim: more bases of a document that keeps current content only than the capacity holds all succeed.
test "a superseded base of a current-only document is reclaimed" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    _ = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        fixtures.create(fixtures.document_6_record, fixtures.value_first),
    });
    const progress = fixtures.commitInTurn(
        &storage,
        fixtures.changeBase(fixtures.document_id_6, fixtures.value_second),
        fixtures.changeBase(fixtures.document_id_6, fixtures.value_first),
        64,
    );
    var target: [fixtures.options_small.document_bytes_max]u8 = undefined;
    const current = try storage.document(fixtures.document_id_6, .current, &target);

    // TODO(assert): 64 writes are stored. That is more than `revision_count_max` (16) and more than
    // `content_bytes_max` holds (64 values of 90 bytes). `current` holds `fixtures.value_first`, version 1,
    // with 0 deltas since its base.
    fixtures.unasserted(.{ progress, current });
    return error.TodoWriteAssertions;
}

// Claim: bases of a document that keeps history fill the storage, and its oldest seq still reads.
test "history is never reclaimed" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    const created_at = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        fixtures.create(fixtures.document_5_record, fixtures.value_first),
    });
    const progress = fixtures.commitInTurn(
        &storage,
        fixtures.changeBase(fixtures.document_id_5, fixtures.value_second),
        fixtures.changeBase(fixtures.document_id_5, fixtures.value_first),
        64,
    );
    var target: [fixtures.options_small.document_bytes_max]u8 = undefined;
    const oldest = try storage.document(fixtures.document_id_5, .{ .seq = created_at }, &target);

    // TODO(assert): `storage_full` stopped the loop before 64 writes. Decide which capacity it
    // reaches first, `revision_count_max` or `content_bytes_max`, and assert the exact count.
    // `oldest` holds `fixtures.value_first`.
    fixtures.unasserted(.{ progress, oldest });
    return error.TodoWriteAssertions;
}

// Claim: a commit stops at the batch whose texts would pass commit_bytes_max, though memory has room for it.
test "commit_bytes_max bounds one commit" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_commit_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    _ = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .task = fixtures.task_4_pending },
    });
    // Three replacements of 173 bytes each are 519 bytes of text, and the bound is 400.
    const batch_first = [_]Write{.{ .task = fixtures.task_4_running }};
    const batch_second = [_]Write{.{ .task = fixtures.task_4_pending }};
    const batch_third = [_]Write{.{ .task = fixtures.task_4_running }};
    const batches = [_][]const Write{ &batch_first, &batch_second, &batch_third };
    const full = fixtures.commitBatches(&storage, &batches);
    const newest = storage.task(fixtures.task_id_4);
    const seq_next = try fixtures.commitBatch(&storage, &.{.{ .task = fixtures.task_4_running }});

    // TODO(assert): `full` is `storage_full` with a count of 2. `newest` equals
    // `fixtures.task_4_pending`, the record of the second batch. `seq_next` follows the second batch,
    // because the bound is for each commit.
    fixtures.unasserted(.{ full, newest, seq_next });
    return error.TodoWriteAssertions;
}

// Claim: after a record with the ID 2^53 - 1 is stored, every mintId fails and reads and commits work.
test "the ID space ends at 2^53 - 1" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    _ = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .entry = fixtures.entry_last_id },
    });
    const minted_first = storage.mintId();
    const minted_second = storage.mintId();
    const root = storage.conversation(.root);
    const seq_next = fixtures.commitBatch(&storage, &.{.{ .entry = fixtures.entry_2 }});

    // TODO(assert): both mints are error.IdSpaceExhausted. `root` equals `fixtures.conversation_root`. The
    // commit of an entry with an ID that the caller chose still succeeds.
    fixtures.unasserted(.{ minted_first, minted_second, root, seq_next });
    return error.TodoWriteAssertions;
}

// Claim: a delta that pi's applier refuses commits, fails the read at its seq, and harms nothing else.
test "a document that cannot be rebuilt fails only its own read" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    const created_at = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        fixtures.create(fixtures.document_5_record, fixtures.value_first),
    });
    // `n` is a number, so text cannot be added to it. The commit is legal: rule C5 looks at the
    // version only.
    const seq_delta = fixtures.commitBatch(&storage, &.{fixtures.changeDelta(fixtures.document_id_5,
        \\[["a",["n"],"x"]]
    )});
    var target: [fixtures.options_small.document_bytes_max]u8 = undefined;
    const current = storage.document(fixtures.document_id_5, .current, &target);
    var target_created: [fixtures.options_small.document_bytes_max]u8 = undefined;
    const created = storage.document(fixtures.document_id_5, .{ .seq = created_at }, &target_created);
    const seq_next = fixtures.commitBatch(&storage, &.{.{ .entry = fixtures.entry_2 }});

    // TODO(assert): `seq_delta` succeeds. `current` is error.DocumentCorrupt. `created` holds
    // `fixtures.value_first`. `seq_next` succeeds.
    fixtures.unasserted(.{ seq_delta, current, created, seq_next });
    return error.TodoWriteAssertions;
}

// Claim: a delta that grows a value past document_bytes_max commits, and the read gives DocumentTooLarge.
test "a value that outgrows document_bytes_max shows at the read" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    _ = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        fixtures.create(fixtures.document_5_record,
            \\{"text":""}
        ),
    });
    const seq_delta = fixtures.commitBatch(&storage, &.{
        fixtures.changeDelta(fixtures.document_id_5, fixtures.operations_grow),
    });
    var target: [fixtures.options_small.document_bytes_max]u8 = undefined;
    const current = storage.document(fixtures.document_id_5, .current, &target);

    // TODO(assert): `seq_delta` succeeds, because a commit cannot see the size that a delta leads
    // to. `current` is error.DocumentTooLarge, and nothing is written past `target`.
    fixtures.unasserted(.{ seq_delta, current });
    return error.TodoWriteAssertions;
}

// Claim: a copy of a source whose value passes document_bytes_max ends as storage_full, not as a refusal.
test "a copy of a source that is too large does not fit" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    _ = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .conversation = fixtures.conversation_9 },
        fixtures.create(fixtures.document_5_record,
            \\{"text":""}
        ),
    });
    _ = try fixtures.commitBatch(&storage, &.{
        fixtures.changeDelta(fixtures.document_id_5, fixtures.operations_grow),
    });
    const full = fixtures.commitBatches(&storage, &.{&.{
        fixtures.copy(fixtures.document_7_copy_record, fixtures.document_id_5, .current),
    }});
    const copied = storage.documentRecord(fixtures.document_id_7);

    // TODO(assert): `full` is `storage_full` with a count of 0. pi stores this copy, and a refusal
    // would name a rule that pi does not have. `copied` is null.
    fixtures.unasserted(.{ full, copied });
    return error.TodoWriteAssertions;
}

// Claim: rewriting a stored entry's ID is refused as `id_taken` in `entry`, and the next commit gets the next seq.
test "a stored ID written again is refused as id_taken" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    const seq_first = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .entry = fixtures.entry_2 },
    });
    const refused = fixtures.commitBatches(&storage, &.{&.{.{ .entry = fixtures.entry_2 }}});
    const seq_next = try fixtures.commitBatch(&storage, &.{.{ .entry = fixtures.entry_3 }});

    // TODO(assert): `refused` is `refused` with a count of 0 and the refusal `id_taken` with the ID 2
    // and the table `entry`. `seq_next` is `seq_first + 1`, because a refused batch uses no seq.
    fixtures.unasserted(.{ seq_first, refused, seq_next });
    return error.TodoWriteAssertions;
}

// Claim: a batch that breaks a copy rule and an ID rule is `document_copy_rejected`, as pi judges copies first.
test "copies are judged before IDs" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    _ = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .entry = fixtures.entry_2 },
        fixtures.create(fixtures.document_5_record, fixtures.value_first),
    });
    const source_unknown: DocumentId = @fromBackingInt(@as(Id, 99));
    const refused = fixtures.commitBatches(&storage, &.{&.{
        .{ .entry = fixtures.entry_2 },
        fixtures.copy(fixtures.document_7_copy_record, source_unknown, .current),
    }});

    // TODO(assert): `refused` is `refused` with the refusal `document_copy_rejected` and document 7.
    // A check in plain write order would answer `id_taken`.
    fixtures.unasserted(.{refused});
    return error.TodoWriteAssertions;
}

// Claim: a copy whose source cannot be rebuilt is refused, and a copy from before the bad delta is stored.
test "a copy of a source that cannot be rebuilt is refused" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    const created_at = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .conversation = fixtures.conversation_9 },
        fixtures.create(fixtures.document_5_record, fixtures.value_first),
    });
    // `n` is a number, so pi's applier refuses to add text to it.
    _ = try fixtures.commitBatch(&storage, &.{fixtures.changeDelta(fixtures.document_id_5,
        \\[["a",["n"],"x"]]
    )});
    const refused_current = fixtures.commitBatches(&storage, &.{&.{
        fixtures.copy(fixtures.document_7_copy_record, fixtures.document_id_5, .current),
    }});
    const stored_created = fixtures.commitBatches(&storage, &.{&.{
        fixtures.copy(fixtures.document_7_copy_record, fixtures.document_id_5, .{ .seq = created_at }),
    }});

    // TODO(assert): `refused_current` is `refused` with the refusal `document_copy_rejected` and
    // document 7. `stored_created` is `stored` with a count of 1.
    fixtures.unasserted(.{ refused_current, stored_created });
    return error.TodoWriteAssertions;
}

// Claim: documentRecord finds documents only, with `history` if rewindable in a conversation, else `current_only`.
test "documentRecord gives what a document keeps" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    _ = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .entry = fixtures.entry_2 },
        fixtures.create(fixtures.document_5_record, fixtures.value_first),
        fixtures.create(fixtures.document_6_record, fixtures.value_second),
    });
    const entry_as_document: DocumentId = @fromBackingInt(@as(Id, 2));
    const rewindable = storage.documentRecord(fixtures.document_id_5);
    const session = storage.documentRecord(fixtures.document_id_6);
    const not_a_document = storage.documentRecord(entry_as_document);

    // TODO(assert): the retention of `rewindable` is `history`, and that of `session` is
    // `current_only`. `not_a_document` is null, because the ID 2 belongs to an entry.
    fixtures.unasserted(.{ rewindable, session, not_a_document });
    return error.TodoWriteAssertions;
}

// Claim: pages of one give each document of a scope once, in ascending ID order, and the last page has no next.
test "a document scan pages in ascending ID order" {
    var storage: MemoryStorage = undefined;
    try storage.init(testing.allocator, &fixtures.options_small, &fixtures.log_options);
    defer storage.deinit(testing.allocator);

    _ = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        fixtures.create(fixtures.document_5_record, fixtures.value_first),
        fixtures.create(fixtures.document_8_record, fixtures.value_second),
    });
    const query: DocumentQuery = .{ .scope = .{ .conversation = .root }, .at = .current, .kind = null };
    var items_first: [1]DocumentRecord = undefined;
    const page_first = storage.scanDocuments(&query, null, &items_first);
    var items_second: [1]DocumentRecord = undefined;
    const page_second = storage.scanDocuments(&query, page_first.next, &items_second);

    // TODO(assert): the first page holds document 5, and its `next` is a cursor whose order is
    // ascending. The second page holds document 8, and its `next` is null.
    fixtures.unasserted(.{ page_first, items_first, page_second, items_second });
    return error.TodoWriteAssertions;
}
