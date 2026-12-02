//! Storage: the memory storage of the first slice.
//!
//! Responsibility: keep conversations, entries, tasks, submissions and documents, store commits
//! atomically, and answer reads and ordered scans, with the behavior of pi-durable's storage at the
//! pin (parity/SCOPE.md, parity/.oracle/pi/packages/durable/src/storage/memory.ts).
//!
//! Ownership:
//! - `init` allocates all memory from `Options`, once. `deinit` frees it. No other call allocates.
//! - A commit copies what it keeps. The caller may change or free its bytes when `commit` returns.
//! - A record that a read returns is borrowed from storage and is valid until the next commit.
//!   ASSUMPTION: a commit that fails also ends every borrow, because reclamation can move bytes
//!   before the commit finds that it does not fit.
//! - A document value is written into a buffer that the caller supplies.
//! - A rebuild uses scratch memory that `init` allocates (`Options.replay_scratch_bytes_max`). So
//!   `document` and `checkBatch` take `*Storage`. They change nothing that a read can observe.
//!   ASSUMPTION: the design says only that the caller supplies the buffer of a value.
//! - `init` also allocates a buffer of `document_bytes_max` bytes that holds the text of a copy's
//!   base, between its rebuild and its `put` into ContentStore. `Replay.write` writes into a target
//!   that does not overlap the scratch, and ContentStore takes bytes only through `put`.
//!   ASSUMPTION: this buffer. The design says only that the caller supplies the buffer of a value
//!   that a read returns.
//! - A replay that reads stored content ends before the next `ContentStore.reserve`, because a
//!   reserve moves the bytes that the replay keeps slices of (Replay.zig, "Ownership";
//!   ContentStore.zig, `reserve`).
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
//!   would answer it without an error. pi refuses a copy whose source it cannot rebuild.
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
//! Capacity. Storage is full only when what a read can still reach does not fit beside the commit.
//! Bytes that no read can reach are reclaimed first. No read can reach:
//! - a task or submission record that a later write replaced;
//! - content of a document that keeps current content only, older than its newest base;
//! - all content of such a document once it is retired.
//! Entries, conversations, document records and the content of a document that keeps history are
//! never reclaimed. ContentStore.zig holds the bytes and reclaims what Storage releases. This file
//! decides what no read can reach.
//!
//! Invariants:
//! - IDs come from one namespace across the five tables, from 0 to 2^53 - 1. The first `mintId` of a
//!   new storage answers 2, because ID 1 is the root conversation's.
//! - Seqs start at 1 and rise by one for each stored batch. A commit that fails uses no seq.
//! - A commit stores all its batches or none.
//! - Caller's mistakes are asserted and have no error. Every PRECONDITION in this file is one. The
//!   parity probe answers pi's failure for each of them before it calls storage. `checkBatch` gives
//!   the refusal for a batch, and `conversation` and `documentRecord` give what the probe needs for
//!   the read failures.
//! - Errors are for fatal failures only: `StorageFull`, `IdSpaceExhausted`, `DocumentCorrupt` and
//!   `DocumentTooLarge`. `commit` fails only with `StorageFull`. `DocumentCorrupt` and
//!   `DocumentTooLarge` come from reads.
//!   ASSUMPTION: the last three. The design names only `StorageFull`. None of the three is a rule
//!   that the caller of the failing call broke.
//! - One thread uses a storage. No call is in flight when `deinit` runs.
//!
//! Non-goals: the SQLite backend, and use from more than one thread.
//! Not in this slice: the log under storage, restart and recovery, a commit that completes later,
//! and a closed state (a call after `deinit` is a caller's mistake).

// Fields: yours. They go here, above the declarations: this project puts a struct's fields first.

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
/// ASSUMPTION: these five. The design says only that capacities are fixed and come from here. Add or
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
};

/// A complete document value. `value` is the canonical text of the value.
pub const Base = struct {
    /// ASSUMPTION: 32 bits. pi's version is a JSON number.
    version: u32,
    value: []const u8,
};

/// A change to a document value. `operations` is the canonical text of an array of operations
/// (Replay.zig).
pub const Delta = struct {
    version: u32,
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
    /// A copy's source is missing, is changed by the same batch, or does not match the new record.
    /// The ID is the new document's.
    document_copy_rejected: DocumentId,

    pub const IdTaken = struct {
        id: Id,
        /// The table of the record that holds the ID.
        table: Table,
    };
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
    version: u32,
    /// A slice of the caller's buffer.
    value: []const u8,
    /// How many deltas followed that base, up to the point of the read.
    deltas_since_base: u32,
};

const Storage = @This();

/// Makes `storage` an empty storage with fixed capacities.
pub fn init(storage: *Storage, gpa: Allocator, options: Options) error{OutOfMemory}!void {
    // SUBGOAL: Take every byte that this storage will ever use, now.
    // PRECONDITION: Every capacity in `options` is above zero.
    // INVARIANT: No later call allocates, so no later call fails for lack of system memory.
    // FAILURE: error.OutOfMemory leaves nothing allocated.

    // SUBGOAL: Start with the state of a new pi storage.
    // POSTCONDITION: No record is stored. The next `mintId` answers 2. The next commit starts at seq 1.
    _ = storage;
    _ = gpa;
    _ = options;
    @panic("TODO: implement Storage.init");
}

/// Frees what `init` allocated. `gpa` is the allocator that `init` got.
pub fn deinit(storage: *Storage, gpa: Allocator) void {
    // SUBGOAL: Release everything, and make a later use of `storage` fail loudly in a safe build.
    // ziglint reports rule Z030 on this stub until the body does that.
    // PRECONDITION: No call is in flight. In this slice no call outlives its return, so this holds
    // by construction. It becomes a real check when a commit can complete later.
    // POSTCONDITION: Every borrowed result is invalid.
    _ = storage;
    _ = gpa;
    @panic("TODO: implement Storage.deinit");
}

/// Judges one batch against the stored state, and answers the refusal that pi gives, or null.
pub fn checkBatch(storage: *Storage, writes: []const Write) ?Refusal {
    // SUBGOAL: Judge `writes` by rules C1 to C7 against the stored state.
    // PRECONDITION: `writes` holds a write.
    // PRECONDITION: Every text passes `json.validate` and has the index fields of its record. A base
    // is at most `document_bytes_max` bytes.
    // INVARIANT: Nothing that a read can observe changes, and no seq or ID is used. The check
    // allocates nothing.

    // SUBGOAL: Answer the refusal that pi answers when the batch breaks more than one rule.
    // POSTCONDITION: The order is pi's (parity/.oracle/pi/packages/durable/src/storage/memory.ts,
    // `prepareCommit`). The copies (C7) come first in write order, then IDs (C1, C2) in write order,
    // then content and retire counts (C3) in write order, then each document's state (C4, C5) in
    // the order of its first write in the batch, and the addresses (C6) last. Inside one document
    // `document_unknown` comes before `document_retired`, and that before
    // `document_version_needs_base`.
    // POSTCONDITION: Null exactly when `commit` may store `writes` as its next batch.
    // FAILURE: A copy whose source cannot be rebuilt is `document_copy_rejected`, not an error,
    // because pi refuses it. This includes a source whose value `document` would answer with
    // `DocumentTooLarge`, meaning its text passes `document_bytes_max` or its working form passes
    // `replay_scratch_bytes_max`. pi has no such bound and stores that copy.
    // ASSUMPTION: refused here, so that one function decides whether a batch can be stored and
    // `commit` keeps the one error `StorageFull`.
    _ = storage;
    _ = writes;
    @panic("TODO: implement Storage.checkBatch");
}

/// Stores `batches` in order, each as one atomic step with its own seq, all or none.
pub fn commit(storage: *Storage, batches: []const []const Write) error{StorageFull}!Seq {
    // SUBGOAL: Establish that every batch is legal against the state that the batches before it
    // leave.
    // PRECONDITION: `batches` holds a batch, and every batch holds a write.
    // PRECONDITION: Every text passes `json.validate` and has the index fields of its record. A base
    // is at most `document_bytes_max` bytes.
    // PRECONDITION: `checkBatch` answers null for every batch, against the state that the batches
    // before it leave. A batch that breaks a rule is the caller's mistake. A caller can ask
    // `checkBatch` only about the stored state, so before the commit it can judge only the first
    // batch. A later batch is judged against batches that are not stored yet.
    // INVARIANT: A check changes nothing that a read can observe.

    // SUBGOAL: Find room for all batches before any of them becomes visible.
    // INVARIANT: Bytes that no read can reach (file header, "Capacity") are reclaimed before the
    // commit fails for lack of room.
    // FAILURE: error.StorageFull when what a read can reach and the batches do not fit together. No
    // batch is stored, no seq is used, and every read and `mintId` answer as before the call.

    // SUBGOAL: Store every batch as one atomic step with its own seq.
    // POSTCONDITION: The result is the seq of batch 0, and batch `i` has seq `result + i`.
    // ASSUMPTION: one seq and not a list. The design says that commit returns the seqs. Seqs rise
    // by one for each stored batch and a commit stores all or none, so the first seq gives all.
    // POSTCONDITION: Every write has the effect that the file header states, and every read from
    // now on observes all batches.
    // POSTCONDITION: Storage keeps no pointer into `batches`, and `mintId` answers above every ID
    // that the commit stored.
    _ = storage;
    _ = batches;
    @panic("TODO: implement Storage.commit");
}

/// Answers an ID that no record has and that no earlier call answered.
pub fn mintId(storage: *Storage) error{IdSpaceExhausted}!Id {
    // SUBGOAL: Hand out IDs in rising order from the one namespace.
    // POSTCONDITION: The result is above every ID that this storage minted and above every ID that
    // it stores. Scans order by ID as creation order, and the layers above rely on that.
    // FAILURE: error.IdSpaceExhausted when the next ID would pass 2^53 - 1. Every later call fails
    // the same way. Reads and commits still work.
    _ = storage;
    @panic("TODO: implement Storage.mintId");
}

/// The record of the conversation `id`, or null.
pub fn conversation(storage: *const Storage, id: ConversationId) ?[]const u8 {
    // SUBGOAL: Answer one exact lookup.
    // POSTCONDITION: The bytes are the ones that the commit gave, borrowed until the next commit.
    // POSTCONDITION: Null when no conversation has this ID, also when a record of another table has.
    _ = storage;
    _ = id;
    @panic("TODO: implement Storage.conversation");
}

/// Writes conversations that match `query` into `items`, in the order that `from` names.
pub fn scanConversations(
    storage: *const Storage,
    query: *const ConversationQuery,
    from: ScanFrom,
    items: [][]const u8,
) Page {
    // SUBGOAL: Give the next page of matching conversations in ID order.
    // PRECONDITION: `items` has room for a record. Its length is the page's limit.
    // INVARIANT: A page continues strictly past the ID in its cursor, so a record that a commit
    // adds between two pages cannot make a page repeat or skip a record that was already there.
    // POSTCONDITION: `count` records are in `items`, borrowed until the next commit.

    // SUBGOAL: Say whether the scan has more.
    // POSTCONDITION: `next` is null exactly when no later conversation matches. Otherwise it
    // continues this scan in this order.
    _ = storage;
    _ = query;
    _ = from;
    _ = items;
    @panic("TODO: implement Storage.scanConversations");
}

/// The entry `id` with the seq of its batch, or null.
pub fn entry(storage: *const Storage, id: EntryId) ?StoredEntry {
    // SUBGOAL: Answer one exact lookup by the entry's ID alone.
    // POSTCONDITION: The record is borrowed until the next commit. `commit_seq` is the seq that a
    // document read needs to see the state that this entry was stored with.
    _ = storage;
    _ = id;
    @panic("TODO: implement Storage.entry");
}

/// The entry `id` when the conversation `conversation_id` can see it, or null.
pub fn entryVisible(storage: *const Storage, conversation_id: ConversationId, id: EntryId) ?StoredEntry {
    // SUBGOAL: Answer a lookup through one conversation's view of history.
    // PRECONDITION: The conversation is stored.
    // INVARIANT: A conversation sees its own entries, and those of every ancestor up to the entry
    // that its line forked at, that entry included. An entry that an ancestor got after the fork
    // point is not visible, also when one batch stored it together with the fork point.
    // POSTCONDITION: Null for an entry that exists and is not visible here.
    _ = storage;
    _ = conversation_id;
    _ = id;
    @panic("TODO: implement Storage.entryVisible");
}

/// The newest entry with a `head` field that `conversation_id` can see, or null.
pub fn findLatestHeadMarker(
    storage: *const Storage,
    conversation_id: ConversationId,
    entry_id_max: ?EntryId,
) ?[]const u8 {
    // SUBGOAL: Find the marker that starts the active context of a conversation.
    // PRECONDITION: The conversation is stored.
    // INVARIANT: Visibility is the same as in `entryVisible`.
    // POSTCONDITION: With `entry_id_max`, only entries up to and including that ID count. Null means
    // no upper bound.
    // POSTCONDITION: The result is the marker's record, borrowed until the next commit.
    _ = storage;
    _ = conversation_id;
    _ = entry_id_max;
    @panic("TODO: implement Storage.findLatestHeadMarker");
}

/// Writes entries that `query.conversation_id` can see into `items`.
pub fn scanEntries(storage: *const Storage, query: *const EntryQuery, from: ScanFrom, items: [][]const u8) Page {
    // SUBGOAL: Give the next page of visible entries inside the query's bounds.
    // PRECONDITION: The conversation is stored. `items` has room for a record.
    // INVARIANT: Visibility is the same as in `entryVisible`.
    // INVARIANT: Descending order gives the conversation's own entries first and then each
    // ancestor's. Ascending order gives the oldest ancestor's first. Inside one conversation the
    // order is by ID.

    // SUBGOAL: Say whether the scan has more.
    // POSTCONDITION: The rules of `scanConversations` for `count`, `next` and continuing hold.
    _ = storage;
    _ = query;
    _ = from;
    _ = items;
    @panic("TODO: implement Storage.scanEntries");
}

/// The newest record of the task `id`, or null.
pub fn task(storage: *const Storage, id: TaskId) ?[]const u8 {
    // SUBGOAL: Answer one exact lookup.
    // POSTCONDITION: The bytes are those of the last write of this task, borrowed until the next
    // commit. No earlier record of the task can be read.
    _ = storage;
    _ = id;
    @panic("TODO: implement Storage.task");
}

/// Writes tasks that match `query` into `items`.
pub fn scanTasks(storage: *const Storage, query: *const TaskQuery, from: ScanFrom, items: [][]const u8) Page {
    // SUBGOAL: Give the next page of matching tasks in ID order.
    // PRECONDITION: `items` has room for a record.
    // INVARIANT: A task matches by its newest record only. A write that changes its status moves it
    // from one status's scan to the other's.

    // SUBGOAL: Say whether the scan has more.
    // POSTCONDITION: The rules of `scanConversations` for `count`, `next` and continuing hold.
    _ = storage;
    _ = query;
    _ = from;
    _ = items;
    @panic("TODO: implement Storage.scanTasks");
}

/// The newest record of the submission `id`, or null.
pub fn submission(storage: *const Storage, id: SubmissionId) ?[]const u8 {
    // SUBGOAL: Answer one exact lookup.
    // POSTCONDITION: The bytes are those of the last write of this submission, borrowed until the
    // next commit.
    _ = storage;
    _ = id;
    @panic("TODO: implement Storage.submission");
}

/// Writes submissions that match `query` into `items`.
pub fn scanSubmissions(
    storage: *const Storage,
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
    @panic("TODO: implement Storage.scanSubmissions");
}

/// The submission of `conversation_id` whose newest record has the request ID `request_id`, or null.
pub fn submissionByRequest(
    storage: *const Storage,
    conversation_id: ConversationId,
    request_id: []const u8,
) ?[]const u8 {
    // SUBGOAL: Let a caller that repeats a request find the submission that it already made.
    // PRECONDITION: `request_id` is a string body in canonical escaping.
    // INVARIANT: Request IDs are separate for each conversation. The same one in two conversations
    // names two submissions.
    // POSTCONDITION: The result is the newest record of that submission. When a later write gave
    // the submission another request ID, the old one finds nothing.
    _ = storage;
    _ = conversation_id;
    _ = request_id;
    @panic("TODO: implement Storage.submissionByRequest");
}

/// The document `id`, alive or retired, or null.
pub fn documentRecord(storage: *const Storage, id: DocumentId) ?DocumentRecord {
    // SUBGOAL: Answer one exact lookup, alive or retired.
    // POSTCONDITION: Null when no document has this ID, also when a record of another table has it.
    // POSTCONDITION: `record` is borrowed until the next commit.
    // POSTCONDITION: `retention` says whether a read at a seq is legal (`document`'s PRECONDITION).
    _ = storage;
    _ = id;
    @panic("TODO: implement Storage.documentRecord");
}

/// The document at `address` at the point `at`, or null.
pub fn findDocument(storage: *const Storage, address: *const DocumentAddress, at: DocumentPoint) ?DocumentRecord {
    // SUBGOAL: Turn a logical address into the one document that held it at a point.
    // INVARIANT: An address has at most one document alive at any point (rule C6).
    // POSTCONDITION: For `.current`, the document that is not retired. For a seq, the document
    // whose lifetime holds that seq. A retired document stays findable at the seqs of its lifetime,
    // whether or not it keeps history.
    // POSTCONDITION: `record` is borrowed until the next commit.
    _ = storage;
    _ = address;
    _ = at;
    @panic("TODO: implement Storage.findDocument");
}

/// Rebuilds the value of the document `id` at the point `at` into `target`, or answers null.
pub fn document(
    storage: *Storage,
    id: DocumentId,
    at: DocumentPoint,
    target: []u8,
) error{ DocumentCorrupt, DocumentTooLarge }!?StoredDocument {
    // SUBGOAL: Decide whether the document has a value at the point.
    // PRECONDITION: A point that is a seq needs a document whose `retention` is `history`
    // (`documentRecord`). This holds whether or not the document is alive at that seq.
    // POSTCONDITION: Null for an unknown ID, for `.current` on a retired document, and for a seq
    // outside the lifetime. This call never follows a newer document at the same address.

    // SUBGOAL: Rebuild the value from the newest base at or before the point and the deltas after
    // that base up to the point.
    // PRECONDITION: `target` holds the value. A buffer of `document_bytes_max` bytes always does.
    // POSTCONDITION: `value` is a slice of `target`, so it outlives later commits. `record.record`
    // is borrowed until the next commit.
    // FAILURE: error.DocumentCorrupt when the content cannot be rebuilt: an operation is invalid
    // (Replay.zig), or a delta has another version than the base before it.
    // FAILURE: error.DocumentTooLarge when the rebuilt text passes `document_bytes_max`
    // (`Replay.textBytes`), or when the working form passes `replay_scratch_bytes_max` at its base or
    // after any delta, also when the final value would fit. pi has neither bound. A commit cannot
    // see the size that a delta leads to, so this shows only when a value is rebuilt.
    // INVARIANT: A failed read changes nothing, and later reads and commits still work.
    _ = storage;
    _ = id;
    _ = at;
    _ = target;
    @panic("TODO: implement Storage.document");
}

/// Writes the documents that are alive in exactly `query.scope` at `query.at` into `items`.
pub fn scanDocuments(
    storage: *const Storage,
    query: *const DocumentQuery,
    from: ?Cursor,
    items: []DocumentRecord,
) Page {
    // SUBGOAL: Give the next page of one scope's documents in ascending ID order.
    // PRECONDITION: `items` has room for a record.
    // PRECONDITION: `from` is null or the `next` of an earlier page of this scan, and its order is
    // ascending.
    // INVARIANT: Only the exact scope counts: a conversation's scan gives no document of its
    // ancestors, of its tasks or of the session.
    // POSTCONDITION: With `from`, only documents above its ID count. Null starts at the lowest.

    // SUBGOAL: Say whether the scan has more.
    // POSTCONDITION: The rules of `scanConversations` for `count`, `next` and continuing hold. A
    // `next` cursor is ascending.
    _ = storage;
    _ = query;
    _ = from;
    _ = items;
    @panic("TODO: implement Storage.scanDocuments");
}

// Tests. Each test states one claim for you to challenge. The setup and the call are wired. The
// assertion is yours: every test fails with `error.TodoWriteAssertions` until you replace that line.
// Run this file alone with `zig test src/Storage.zig`. `zig build test` runs it with the others,
// because src/root.zig names this file.
//
// These tests aim at what the parity driver cannot see, because its wire copies every value and its
// scripts are small: who owns bytes, how long a result is valid, the fixed capacity, and what is
// reclaimed. The driver compares records, scans, documents and seqs once the probe exists.
//
// Not declared, because no test in this process can exercise them:
// - A PRECONDITION of this file that does not hold (rules C1 to C7, an unknown conversation, a seq
//   read of a document that keeps current content only). Each is a caller's mistake, and an assert
//   stops the process. A test for one needs a child process.
// - A borrowed record that is used after a commit. The contract gives it no meaning.
// - That no call but `init` allocates. Only `init` and `deinit` receive an allocator.

/// Records, capacities and helpers that the tests below share.
const fixtures = struct {
    /// Small capacities, so that a test reaches them in a few writes.
    const options_small: Options = .{
        .record_count_max = 16,
        .revision_count_max = 16,
        .content_bytes_max = 1024,
        .document_bytes_max = 256,
        .replay_scratch_bytes_max = 4096,
    };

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

    /// How many writes of a test loop the storage stored, and the error that stopped the loop.
    const Progress = struct {
        stored_count: u32,
        stopped_by: ?anyerror,
    };

    /// Takes the results of a test whose assertions are not written yet, so that the test compiles.
    /// Delete the call together with the `return error.TodoWriteAssertions` line below it.
    fn unasserted(results: anytype) void {
        _ = results;
    }

    /// Commits `writes` as one batch.
    fn commitBatch(storage: *Storage, writes: []const Write) !Seq {
        return storage.commit(&.{writes});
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

    /// Commits `first` and `second` in turn, one batch each, `round_count` times or until a commit fails.
    fn commitInTurn(storage: *Storage, first: Write, second: Write, round_count: u32) Progress {
        var progress: Progress = .{ .stored_count = 0, .stopped_by = null };
        for (0..round_count) |round| {
            const write = if (round % 2 == 0) first else second;
            _ = commitBatch(storage, &.{write}) catch |failure| {
                progress.stopped_by = failure;
                break;
            };
            progress.stored_count += 1;
        }
        return progress;
    }
};

// Claim: bytes that the caller overwrites after commit returns do not change what a later read gives.
test "a commit copies the bytes that it keeps" {
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
    defer storage.deinit(testing.allocator);

    var text: [fixtures.entry_2.len]u8 = undefined;
    @memcpy(&text, fixtures.entry_2);
    _ = try fixtures.commitBatch(&storage, &.{ .{ .conversation = fixtures.conversation_root }, .{ .entry = &text } });
    @memset(&text, 'x');
    const stored = storage.entry(fixtures.entry_id_2);

    // TODO(assert): `stored.record` equals `fixtures.entry_2`, and its bytes are not inside `text`.
    fixtures.unasserted(.{stored});
    return error.TodoWriteAssertions;
}

// Claim: a record borrowed from a read is unchanged after a scan and a document rebuild, with no commit.
test "only a commit ends a borrow" {
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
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

// Claim: a commit that fails with StorageFull uses no seq, moves no ID forward and stores nothing.
test "a full storage refuses the commit and stays as it was" {
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
    defer storage.deinit(testing.allocator);

    const seq_first = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .entry = fixtures.entry_100_large },
    });
    const minted_before = try storage.mintId();
    const refused = fixtures.commitBatch(&storage, &.{.{ .entry = fixtures.entry_200_large }});
    const minted_after = try storage.mintId();
    const refused_entry = storage.entry(fixtures.entry_id_200);
    const seq_next = try fixtures.commitBatch(&storage, &.{.{ .entry = fixtures.entry_2 }});

    // TODO(assert): `refused` is error.StorageFull. `minted_after` is `minted_before + 1` and not
    // 201. `refused_entry` is null. `seq_next` is `seq_first + 1`.
    fixtures.unasserted(.{ seq_first, minted_before, refused, minted_after, refused_entry, seq_next });
    return error.TodoWriteAssertions;
}

// Claim: when a later batch of one commit does not fit, no batch of that commit is stored.
test "a commit of several batches is all or none" {
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
    defer storage.deinit(testing.allocator);

    _ = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .entry = fixtures.entry_100_large },
    });
    const batch_small = [_]Write{.{ .entry = fixtures.entry_2 }};
    const batch_large = [_]Write{.{ .entry = fixtures.entry_200_large }};
    const batches = [_][]const Write{ &batch_small, &batch_large };
    const refused = storage.commit(&batches);
    const entry_of_first_batch = storage.entry(fixtures.entry_id_2);

    // TODO(assert): `refused` is error.StorageFull, and `entry_of_first_batch` is null. pi stores
    // the batches before a refused one. This storage does not: that difference is your decision.
    fixtures.unasserted(.{ refused, entry_of_first_batch });
    return error.TodoWriteAssertions;
}

// Claim: batch i of one commit gets the seq of batch 0 plus i, and the next commit follows the last.
test "seqs rise by one for each stored batch" {
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
    defer storage.deinit(testing.allocator);

    const batch_root = [_]Write{.{ .conversation = fixtures.conversation_root }};
    const batch_2 = [_]Write{.{ .entry = fixtures.entry_2 }};
    const batch_3 = [_]Write{.{ .entry = fixtures.entry_3 }};
    const batches = [_][]const Write{ &batch_root, &batch_2, &batch_3 };
    const seq_first = try storage.commit(&batches);
    const stored_2 = storage.entry(fixtures.entry_id_2);
    const stored_3 = storage.entry(fixtures.entry_id_3);
    const seq_next = try fixtures.commitBatch(&storage, &.{.{ .task = fixtures.task_4_pending }});

    // TODO(assert): `seq_first` is 1. The commit seqs of the two entries are 2 and 3. `seq_next` is 4.
    fixtures.unasserted(.{ seq_first, stored_2, stored_3, seq_next });
    return error.TodoWriteAssertions;
}

// Claim: a later batch of one commit can change a document that an earlier batch of it created.
test "a batch is judged against the batches before it" {
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
    defer storage.deinit(testing.allocator);

    const batch_create = [_]Write{
        .{ .conversation = fixtures.conversation_root },
        fixtures.create(fixtures.document_5_record, fixtures.value_first),
    };
    const batch_change = [_]Write{fixtures.changeDelta(fixtures.document_id_5,
        \\[["s",["n"],7]]
    )};
    const batches = [_][]const Write{ &batch_create, &batch_change };
    const seq_first = try storage.commit(&batches);
    var target_created: [fixtures.options_small.document_bytes_max]u8 = undefined;
    var target_current: [fixtures.options_small.document_bytes_max]u8 = undefined;
    const created = try storage.document(fixtures.document_id_5, .{ .seq = seq_first }, &target_created);
    const current = try storage.document(fixtures.document_id_5, .current, &target_current);

    // TODO(assert): `created` holds `n` 1 with 0 deltas since its base. `current` holds `n` 7 with 1.
    fixtures.unasserted(.{ created, current });
    return error.TodoWriteAssertions;
}

// Claim: a document value in the caller's buffer is unchanged by a later commit and a later rebuild.
test "a document value belongs to the caller's buffer" {
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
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
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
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

// Claim: more bases of a document that keeps current content only than the capacity holds all succeed.
test "a superseded base of a current-only document is reclaimed" {
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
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
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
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

    // TODO(assert): error.StorageFull stopped the loop before 64 writes. Decide which capacity it
    // reaches first, `revision_count_max` or `content_bytes_max`, and assert the exact count.
    // `oldest` holds `fixtures.value_first`.
    fixtures.unasserted(.{ progress, oldest });
    return error.TodoWriteAssertions;
}

// Claim: after a record with the ID 2^53 - 1 is stored, every mintId fails and reads and commits work.
test "the ID space ends at 2^53 - 1" {
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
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
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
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
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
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

// Claim: rewriting a stored entry's ID is refused as `id_taken` in `entry`, and the next commit gets the next seq.
test "a stored ID written again is refused as id_taken" {
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
    defer storage.deinit(testing.allocator);

    const seq_first = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .entry = fixtures.entry_2 },
    });
    const refusal = storage.checkBatch(&.{.{ .entry = fixtures.entry_2 }});
    const seq_next = try fixtures.commitBatch(&storage, &.{.{ .entry = fixtures.entry_3 }});

    // TODO(assert): `refusal` is `id_taken` with the ID 2 and the table `entry`. `seq_next` is
    // `seq_first + 1`, because a check uses no seq.
    fixtures.unasserted(.{ seq_first, refusal, seq_next });
    return error.TodoWriteAssertions;
}

// Claim: a batch that breaks a copy rule and an ID rule is `document_copy_rejected`, as pi judges copies first.
test "copies are judged before IDs" {
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
    defer storage.deinit(testing.allocator);

    _ = try fixtures.commitBatch(&storage, &.{
        .{ .conversation = fixtures.conversation_root },
        .{ .entry = fixtures.entry_2 },
        fixtures.create(fixtures.document_5_record, fixtures.value_first),
    });
    const source_unknown: DocumentId = @fromBackingInt(@as(Id, 99));
    const refusal = storage.checkBatch(&.{
        .{ .entry = fixtures.entry_2 },
        fixtures.copy(fixtures.document_7_copy_record, source_unknown, .current),
    });

    // TODO(assert): `refusal` is `document_copy_rejected` with document 7. A check in plain write
    // order would answer `id_taken`.
    fixtures.unasserted(.{refusal});
    return error.TodoWriteAssertions;
}

// Claim: a copy whose source cannot be rebuilt is refused, not failed, and one from before the bad delta passes.
test "a copy of a source that cannot be rebuilt is refused" {
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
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
    const refusal_current = storage.checkBatch(&.{
        fixtures.copy(fixtures.document_7_copy_record, fixtures.document_id_5, .current),
    });
    const refusal_created = storage.checkBatch(&.{
        fixtures.copy(fixtures.document_7_copy_record, fixtures.document_id_5, .{ .seq = created_at }),
    });

    // TODO(assert): `refusal_current` is `document_copy_rejected` with document 7, and
    // `refusal_created` is null.
    fixtures.unasserted(.{ refusal_current, refusal_created });
    return error.TodoWriteAssertions;
}

// Claim: documentRecord finds documents only, with `history` if rewindable in a conversation, else `current_only`.
test "documentRecord gives what a document keeps" {
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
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
    var storage: Storage = undefined;
    try storage.init(testing.allocator, fixtures.options_small);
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
