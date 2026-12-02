// Scripts for the parts of the storage contract that the upstream suite does not call: four of the seven document
// operations, the refusals it never provokes, reads of absent records, and JSON values that are easy to get wrong in
// a port. They assert nothing. The comparison of the oracle's transcript with the subject's is the check.

import {
	BACKGROUND_CONTEXT,
	type ConversationId,
	type DocumentCreate,
	type DocumentId,
	type EntryId,
	type EntryRecord,
	type JsonValue,
	type Op,
	ROOT_CONVERSATION_ID,
	type Seq,
	type Storage,
	type StorageWrite,
	type SubmissionId,
	type SubmissionRecord,
	type TaskId,
	type TaskRecord,
} from "./oracle.ts";
import { commitWrites } from "./oracle-testing.ts";
import type { ParityScript } from "./scripts.ts";
import { wireId } from "./wire-protocol.ts";

const context = BACKGROUND_CONTEXT;
const ABSENT_ID = 999_999;
const NESTING_DEPTH = 40;

type StoredTask = TaskRecord<JsonValue, JsonValue, JsonValue>;

async function createRoot(storage: Storage): Promise<ConversationId> {
	await commitWrites(storage, [{ type: "conversation", value: { id: ROOT_CONVERSATION_ID } }], context);
	return ROOT_CONVERSATION_ID;
}

function entry(id: EntryId, conversationId: ConversationId, data?: JsonValue): EntryRecord {
	return data === undefined ? { id, conversationId, kind: "parity" } : { id, conversationId, kind: "parity", data };
}

function pendingTask(id: TaskId<JsonValue>, conversationId: ConversationId, kind = "parity.task") {
	return {
		id,
		conversationId,
		kind,
		version: 1,
		input: null,
		state: { status: "pending", checkpoint: { phase: "ready" } },
		background: false,
		abortRequested: false,
	} satisfies StoredTask;
}

function rewindable(id: DocumentId, conversationId: ConversationId, kind: string): DocumentCreate {
	return { id, kind, scope: { kind: "conversation", conversationId }, history: "rewindable", fork: "asOf" };
}

/** Settle a call that is expected to reject. The transcript records the failure. */
async function attempt(call: Promise<unknown>): Promise<void> {
	try {
		await call;
	} catch {
		// Recorded by the transcript.
	}
}

function script(name: string, body: (storage: Storage) => Promise<void>): ParityScript {
	return { name, run: (options) => options.withStorage(body) };
}

/** Commit each batch of operations as one delta, and read the document after each one and at every past seq. */
async function applyDeltas(storage: Storage, id: DocumentId, deltas: readonly (readonly Op[])[]): Promise<void> {
	const seqs: Seq[] = [];
	for (const ops of deltas) {
		const write: StorageWrite = { type: "document.change", id, content: { kind: "delta", version: 1, ops } };
		seqs.push(await commitWrites(storage, [write], context));
		await storage.document(id, "current", context);
	}
	for (const seq of seqs) await storage.document(id, seq, context);
}

function nested(depth: number): JsonValue {
	let value: JsonValue = "leaf";
	for (let level = 0; level < depth; level++) value = level % 2 === 0 ? { level, child: value } : [level, value];
	return value;
}

const everyOperation = script("applies every operation kind to a rewindable document", async (storage) => {
	const rootId = await createRoot(storage);
	const id = await storage.mintId<DocumentId>();
	const value = {
		// "é" is one UTF-16 unit and two UTF-8 bytes. The emoji is two UTF-16 units, one code point and four bytes.
		text: "héllo 😀 wörld",
		list: [1, 2, 3, 4],
		map: { keep: true, drop: 1 },
		nested: { rows: [{ n: 1 }, { n: 2 }] },
		"10": "ten",
		"9": "nine",
	};
	await commitWrites(
		storage,
		[
			{
				type: "document.create",
				record: rewindable(id, rootId, "parity.ops"),
				content: { kind: "base", version: 1, value },
			},
		],
		context,
	);
	await applyDeltas(storage, id, [
		[["s", ["map", "added"], { deep: [null, false, 1.5] }]],
		[["d", ["map", "drop"]]],
		[["d", ["list", 1]]],
		[["a", ["text"], " 😀!"]],
		// Removes "héllo " and the emoji: six units and two units. The cut is on a character boundary.
		[["t", ["text"], 8]],
		[["p", ["list"], 1, 1, ["x", { y: 1 }]]],
		[["p", ["nested", "rows"], 2, 0, [{ n: 3 }]]],
		[["m", ["list"], [3, 2, 1, 0]]],
		[["s", ["nested", "rows", 0, "n"], 10]],
		[
			["s", ["10"], "TEN"],
			["d", ["9"]],
		],
		[["r", { fresh: true, list: [] }]],
		[["p", ["list"], 0, 0, ["after replace"]]],
	]);
});

const loneSurrogates = script("keeps a lone surrogate that a truncation or a caller produces", async (storage) => {
	const rootId = await createRoot(storage);
	const entryId = await storage.mintId<EntryId>();
	// A caller's string with half of a surrogate pair. JSON carries it as the escape \ud83d.
	await commitWrites(
		storage,
		[{ type: "entry", value: entry(entryId, rootId, { text: "half \ud83d pair" }) }],
		context,
	);
	await storage.entry(entryId, context);

	const id = await storage.mintId<DocumentId>();
	await commitWrites(
		storage,
		[
			{
				type: "document.create",
				record: rewindable(id, rootId, "parity.surrogates"),
				content: { kind: "base", version: 1, value: { text: "héllo 😀 wörld" } },
			},
		],
		context,
	);
	await applyDeltas(storage, id, [
		// Seven units: the cut falls between the two units of the emoji and leaves its second half.
		[["t", ["text"], 7]],
		[["a", ["text"], "!"]],
	]);
});

const refusals = script("refuses each malformed batch with its own failure", async (storage) => {
	const rootId = await createRoot(storage);
	const refuse = (writes: readonly StorageWrite[]) => storage.commit([writes], () => {}, context);
	const queued = (id: SubmissionId): SubmissionRecord => ({
		id,
		conversationId: rootId,
		type: "input",
		status: "queued",
	});
	// Fixed IDs, not minted ones. A storage that is reopened after a refused commit mints the same ID again, because
	// nothing stored it, and this script must mean the same under restarts.
	const entryId = wireId<EntryId>(10);
	const sharedId = wireId<TaskId<JsonValue>>(11);
	const taskId = wireId<TaskId<JsonValue>>(12);
	const unknownId = wireId<DocumentId>(13);
	const retiredId = wireId<DocumentId>(14);
	const copyId = wireId<DocumentId>(15);

	await refuse([
		{ type: "entry", value: entry(entryId, rootId) },
		{ type: "entry", value: entry(entryId, rootId) },
	]);
	await refuse([
		{ type: "task", value: pendingTask(sharedId, rootId) },
		{ type: "submission", value: queued(wireId<SubmissionId>(sharedId)) },
	]);

	await commitWrites(storage, [{ type: "task", value: pendingTask(taskId, rootId) }], context);
	await refuse([{ type: "submission", value: queued(wireId<SubmissionId>(taskId)) }]);

	await refuse([
		{ type: "document.change", id: unknownId, content: { kind: "delta", version: 1, ops: [["s", ["x"], 1]] } },
	]);
	await refuse([{ type: "document.retire", id: unknownId }]);

	await commitWrites(
		storage,
		[
			{
				type: "document.create",
				record: rewindable(retiredId, rootId, "parity.refusals"),
				content: { kind: "base", version: 1, value: { n: 1 } },
			},
		],
		context,
	);
	await commitWrites(storage, [{ type: "document.retire", id: retiredId }], context);
	await refuse([{ type: "document.change", id: retiredId, content: { kind: "base", version: 1, value: { n: 2 } } }]);
	await refuse([{ type: "document.retire", id: retiredId }]);

	await refuse([
		{
			type: "document.copy",
			record: rewindable(copyId, rootId, "parity.refusals.copy"),
			source: { id: unknownId, at: "current" },
		},
	]);

	// No refusal left anything behind, and the storage still commits and mints above every stored ID.
	await commitWrites(storage, [{ type: "entry", value: entry(entryId, rootId) }], context);
	await storage.mintId();
	await storage.scanEntries({ conversationId: rootId }, 10, undefined, context);
	await storage.scanTasks({}, 10, undefined, context);
	await storage.scanSubmissions({}, 10, undefined, context);
	await storage.scanDocuments(
		{ scope: { kind: "conversation", conversationId: rootId }, at: "current" },
		10,
		undefined,
		context,
	);
});

const absentRecords = script("answers reads of absent records and of unknown conversations", async (storage) => {
	const rootId = await createRoot(storage);
	const otherId = await storage.mintId<ConversationId>();
	const firstTaskId = await storage.mintId<TaskId<JsonValue>>();
	const secondTaskId = await storage.mintId<TaskId<JsonValue>>();
	await commitWrites(
		storage,
		[
			{ type: "conversation", value: { id: otherId } },
			{ type: "task", value: pendingTask(firstTaskId, rootId, "parity.first") },
			{ type: "task", value: pendingTask(secondTaskId, otherId, "parity.second") },
		],
		context,
	);

	await storage.conversation(wireId<ConversationId>(ABSENT_ID), context);
	await storage.task(wireId<TaskId>(ABSENT_ID), context);
	await storage.submission(wireId<SubmissionId>(ABSENT_ID), context);
	await storage.submissionByRequest(rootId, "absent", context);
	await storage.document(wireId<DocumentId>(ABSENT_ID), "current", context);
	await storage.findDocument({ kind: "absent", scope: { kind: "session" } }, "current", context);
	await storage.scanDocuments({ scope: { kind: "session" }, at: "current" }, 10, undefined, context);
	await storage.scanConversations({ ownerTaskId: wireId<TaskId>(ABSENT_ID) }, 10, undefined, context);
	await storage.scanSubmissions({ conversationId: otherId }, 10, undefined, context);
	await storage.findLatestHeadMarker(rootId, undefined, context);
	await attempt(storage.findLatestHeadMarker(wireId<ConversationId>(ABSENT_ID), undefined, context));

	// Task scans by kind and by conversation, which the upstream suite leaves out.
	await storage.scanTasks({ kind: "parity.first" }, 10, undefined, context);
	await storage.scanTasks({ kind: "absent" }, 10, undefined, context);
	await storage.scanTasks({ conversationId: otherId }, 10, undefined, context);

	// A rejected read does not close the storage.
	await storage.conversation(rootId, context);
});

const jsonValues = script("round-trips JSON values in every record payload", async (storage) => {
	const rootId = await createRoot(storage);
	const payload = {
		empty: { object: {}, array: [], string: "" },
		literals: [null, true, false],
		numbers: [
			0,
			-1,
			1.5,
			1e21,
			1e-7,
			123456789012345680000,
			Number.MAX_SAFE_INTEGER,
			Number.MIN_SAFE_INTEGER,
			5e-324,
			1.7976931348623157e308,
		],
		strings: [
			'quote " backslash \\ slash /',
			"control \u0000 \u001f \n \t",
			"astral 😀 combining e\u0301",
			"separators \u2028 \u2029",
		],
		keys: { "": 1, "a.b": 2, "with space": 3, ünï: 4, "10": 5, "2": 6 },
		nested: nested(NESTING_DEPTH),
	} satisfies JsonValue;

	const entryId = await storage.mintId<EntryId>();
	const taskId = await storage.mintId<TaskId<JsonValue>>();
	const submissionId = await storage.mintId<SubmissionId>();
	const documentId = await storage.mintId<DocumentId>();
	const task: StoredTask = { ...pendingTask(taskId, rootId), input: payload, memos: { kept: payload } };
	const submission: SubmissionRecord = {
		id: submissionId,
		conversationId: rootId,
		type: "input",
		status: "unanswered",
		reason: "failed",
		detail: payload,
	};
	await commitWrites(
		storage,
		[
			{ type: "entry", value: entry(entryId, rootId, payload) },
			{ type: "task", value: task },
			{ type: "submission", value: submission },
			{
				type: "document.create",
				record: { id: documentId, kind: "parity.json", scope: { kind: "session" } },
				content: { kind: "base", version: 1, value: payload },
			},
		],
		context,
	);
	await storage.entry(entryId, context);
	await storage.task(taskId, context);
	await storage.submission(submissionId, context);
	await storage.document(documentId, "current", context);
});

/** Every script of this package, in the order the checks run them. */
export const EXTRA_SCRIPTS: readonly ParityScript[] = [
	everyOperation,
	loneSurrogates,
	refusals,
	absentRecords,
	jsonValues,
];
