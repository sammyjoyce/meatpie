// A state walk reads everything a storage holds: every record of every table, every index a scan can use, and every
// document at every seq. Appended to a script, it turns "the storage answered the script" into "the storage holds what
// the script stored", which is what a reopen of files written by another implementation must be judged by.

import {
	BACKGROUND_CONTEXT,
	type Cursor,
	type DocumentAddress,
	type DocumentId,
	type DocumentPoint,
	type DocumentRecord,
	type EntryId,
	type Page,
	ROOT_CONVERSATION_ID,
	type Storage,
	type SubmissionQuery,
	type TaskQuery,
} from "./oracle.ts";
import { commitWrites } from "./oracle-testing.ts";
import type { ParityScript } from "./scripts.ts";
import { wireSeq } from "./wire-protocol.ts";

const context = BACKGROUND_CONTEXT;
const PAGE_SIZE = 16;
/** Far above what any script stores. A scan that passes it never ends, and the walk stops there. */
const PAGES_MAX = 10_000;

const TASK_STATUSES: readonly NonNullable<TaskQuery["status"]>[] = [
	"pending",
	"running",
	"waiting",
	"sleeping",
	"completing",
	"terminal",
];
const SUBMISSION_STATUSES: readonly NonNullable<SubmissionQuery["status"]>[] = [
	"queued",
	"placed",
	"done",
	"unanswered",
];

/** Settle a read that may reject. The transcript records the failure, and the walk goes on. */
async function tolerate<T>(call: Promise<T>): Promise<T | undefined> {
	try {
		return await call;
	} catch {
		return undefined;
	}
}

/** Read every page of one scan. A page that fails ends the scan. */
async function every<T>(scan: (cursor: Cursor | undefined) => Promise<Page<T, Cursor>>): Promise<T[]> {
	const items: T[] = [];
	let cursor: Cursor | undefined;
	for (let pages = 0; pages < PAGES_MAX; pages++) {
		const page = await tolerate(scan(cursor));
		if (page === undefined) return items;
		items.push(...page.items);
		if (page.next === undefined) return items;
		cursor = page.next;
	}
	throw new Error(`A scan returned more than ${PAGES_MAX} pages of ${PAGE_SIZE} items`);
}

function addressOf(record: DocumentRecord): DocumentAddress {
	if (record.key === undefined) return { kind: record.kind, scope: record.scope };
	return { kind: record.kind, scope: record.scope, key: record.key };
}

async function walkDocuments(
	storage: Storage,
	scopes: readonly DocumentRecord["scope"][],
	lastSeq: number,
): Promise<void> {
	const points: DocumentPoint[] = ["current"];
	for (let seq = 1; seq <= lastSeq; seq++) points.push(wireSeq(seq));

	const records = new Map<DocumentId, DocumentRecord>();
	for (const scope of scopes) {
		for (const at of points) {
			const alive = await every((cursor) => storage.scanDocuments({ scope, at }, PAGE_SIZE, cursor, context));
			for (const record of alive) records.set(record.id, record);
		}
	}
	for (const record of [...records.values()].sort((left, right) => left.id - right.id)) {
		await tolerate(storage.findDocument(addressOf(record), "current", context));
		await tolerate(storage.document(record.id, "current", context));
		const rewindable = record.scope.kind === "conversation" && record.history === "rewindable";
		// A document that keeps only current content rejects a read at a past seq. One such read records that.
		const last = rewindable ? (record.retiredAt ?? lastSeq) : record.createdAt;
		for (let seq = record.createdAt; seq <= last; seq++) {
			await tolerate(storage.document(record.id, wireSeq(seq), context));
		}
	}
}

/**
 * Read everything the storage holds, then mint an ID and commit one entry.
 *
 * The last two calls show that record IDs and commit seqs continue above what is stored.
 *
 * @param storage - The storage to read.
 * @param lastSeq - The highest commit seq the script received. Documents are read at every seq up to it.
 */
export async function walkState(storage: Storage, lastSeq: number): Promise<void> {
	const conversations = await every((cursor) => storage.scanConversations({}, PAGE_SIZE, cursor, context));
	for (const conversation of conversations) {
		const query = { conversationId: conversation.id, order: "ascending" } as const;
		const visible = await every((cursor) => storage.scanEntries(query, PAGE_SIZE, cursor, context));
		for (const entry of visible) {
			// An entry inherited from a parent conversation is read with its own conversation.
			if (entry.conversationId === conversation.id) await tolerate(storage.entry(entry.id, context));
		}
		await tolerate(storage.findLatestHeadMarker(conversation.id, undefined, context));
		const owner = conversation.owner;
		if (owner !== undefined) {
			await every((cursor) => storage.scanConversations({ ownerTaskId: owner.taskId }, PAGE_SIZE, cursor, context));
		}
	}

	const tasks = await every((cursor) => storage.scanTasks({}, PAGE_SIZE, cursor, context));
	for (const status of TASK_STATUSES) {
		await every((cursor) => storage.scanTasks({ status }, PAGE_SIZE, cursor, context));
	}
	const submissions = await every((cursor) => storage.scanSubmissions({}, PAGE_SIZE, cursor, context));
	for (const status of SUBMISSION_STATUSES) {
		await every((cursor) => storage.scanSubmissions({ status }, PAGE_SIZE, cursor, context));
	}
	for (const submission of submissions) {
		if (submission.requestId !== undefined) {
			await tolerate(storage.submissionByRequest(submission.conversationId, submission.requestId, context));
		}
	}

	await walkDocuments(
		storage,
		[
			{ kind: "session" },
			...conversations.map((conversation) => ({ kind: "conversation", conversationId: conversation.id }) as const),
			...tasks.map((task) => ({ kind: "task", taskId: task.id }) as const),
		],
		lastSeq,
	);

	const nextId = await tolerate(storage.mintId<EntryId>());
	if (nextId === undefined || !conversations.some((conversation) => conversation.id === ROOT_CONVERSATION_ID)) return;
	const entry = { id: nextId, conversationId: ROOT_CONVERSATION_ID, kind: "parity.walk" };
	await tolerate(commitWrites(storage, [{ type: "entry", value: entry }], context));
	await tolerate(storage.entry(nextId, context));
}

/** `storage`, with the highest seq of its commit receipts kept in `seen.last`. */
function trackingSeqs(storage: Storage, seen: { last: number }): Storage {
	const commit: Storage["commit"] = (batches, receive, commitContext) =>
		storage.commit(
			batches,
			(index, seq) => {
				seen.last = Math.max(seen.last, seq);
				receive(index, seq);
			},
			commitContext,
		);
	return new Proxy(storage, {
		get(target, property) {
			if (property === "commit") return commit;
			const member: unknown = Reflect.get(target, property, target);
			return typeof member === "function" ? member.bind(target) : member;
		},
	});
}

/**
 * A script followed by a state walk on the same storage.
 *
 * @param script - The script to extend.
 * @returns A script with the same name. A script that throws is not followed by a walk.
 */
export function withStateWalk(script: ParityScript): ParityScript {
	return {
		name: script.name,
		run: (options) =>
			script.run({
				assertions: options.assertions,
				withStorage: (use) =>
					options.withStorage(async (storage) => {
						const seen = { last: 0 };
						const tracked = trackingSeqs(storage, seen);
						await use(tracked);
						await walkState(tracked, seen.last);
					}),
			}),
	};
}
