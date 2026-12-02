// The wire protocol between the driver and a subject: one JSON request per line on the subject's stdin, and one JSON
// response per line on its stdout, in request order. `PROTOCOL.md` is the prose form of this file.

import type {
	ConversationId,
	ConversationQuery,
	Cursor,
	DocumentAddress,
	DocumentId,
	DocumentPoint,
	DocumentQuery,
	EntryId,
	EntryQuery,
	Id,
	Seq,
	StorageWrite,
	SubmissionId,
	SubmissionQuery,
	TaskId,
	TaskQuery,
} from "./oracle.ts";
import { err, isJsonObject, ok, type Result } from "./prelude.ts";
import * as StorageFailure from "./storage-failure.ts";

/** Which storage a subject opens, and where it keeps its files. */
export type BackendSpec =
	| { readonly backend: "memory" }
	| { readonly backend: "jsonl"; readonly directory: string }
	| { readonly backend: "sqlite"; readonly file: string };

/** One request line. `open` comes first and once; every other method maps to the `Storage` method of the same name. */
export type WireRequest =
	| ({ readonly method: "open" } & BackendSpec)
	| { readonly method: "commit"; readonly batches: readonly (readonly StorageWrite[])[] }
	| { readonly method: "mintId" }
	| { readonly method: "conversation"; readonly id: ConversationId }
	| {
			readonly method: "scanConversations";
			readonly query: ConversationQuery;
			readonly limit: number;
			readonly cursor?: Cursor;
	  }
	/** Without `conversationId`, a lookup by global ID. With it, a lookup through that conversation's ancestry. */
	| { readonly method: "entry"; readonly id: EntryId; readonly conversationId?: ConversationId }
	| {
			readonly method: "findLatestHeadMarker";
			readonly conversationId: ConversationId;
			readonly atOrBeforeEntryId?: EntryId;
	  }
	| { readonly method: "scanEntries"; readonly query: EntryQuery; readonly limit: number; readonly cursor?: Cursor }
	| { readonly method: "task"; readonly id: TaskId }
	| { readonly method: "scanTasks"; readonly query: TaskQuery; readonly limit: number; readonly cursor?: Cursor }
	| { readonly method: "submission"; readonly id: SubmissionId }
	| {
			readonly method: "scanSubmissions";
			readonly query: SubmissionQuery;
			readonly limit: number;
			readonly cursor?: Cursor;
	  }
	| { readonly method: "submissionByRequest"; readonly conversationId: ConversationId; readonly requestId: string }
	| { readonly method: "findDocument"; readonly address: DocumentAddress; readonly at: DocumentPoint }
	| { readonly method: "document"; readonly id: DocumentId; readonly at: DocumentPoint }
	| {
			readonly method: "scanDocuments";
			readonly query: DocumentQuery;
			readonly limit: number;
			readonly cursor?: Cursor;
	  }
	| { readonly method: "close" };

/** Every request method, for coverage accounting and for the reference subject's request check. */
export const METHODS: readonly WireRequest["method"][] = [
	"open",
	"commit",
	"mintId",
	"conversation",
	"scanConversations",
	"entry",
	"findLatestHeadMarker",
	"scanEntries",
	"task",
	"scanTasks",
	"submission",
	"scanSubmissions",
	"submissionByRequest",
	"findDocument",
	"document",
	"scanDocuments",
	"close",
];

/** One response line: `{"ok": value}`, where an absent record is `null`, or `{"error": failure}`. */
export type WireResponse =
	| { readonly kind: "ok"; readonly value: unknown }
	| { readonly kind: "failed"; readonly failure: StorageFailure.StorageFailure };

/** The `ok` value of a `commit` response. */
export type CommitReply = {
	/** The seq of each stored batch, in batch order. Its length is the number of stored batches. */
	readonly seqs: readonly number[];
	/** Why the batch after the stored ones was refused. Absent when every batch was stored. */
	readonly refused?: StorageFailure.StorageFailure;
};

/** A subject wrote a line that is not a response of this protocol. */
export class MalformedWireResponse extends Error {
	readonly _tag = "MalformedWireResponse";

	constructor(problem: string, line: string) {
		super(`Malformed response from the subject: ${problem}: ${line}`);
	}
}

/**
 * Parse one response line.
 *
 * @param line - One line of a subject's stdout, without its newline.
 * @returns The response, or `MalformedWireResponse` when the line is not JSON or has neither `ok` nor a valid `error`.
 */
export function parseResponse(line: string): Result<WireResponse, MalformedWireResponse> {
	let decoded: unknown;
	try {
		decoded = JSON.parse(line);
	} catch {
		return err(new MalformedWireResponse("not JSON", line));
	}
	if (!isJsonObject(decoded)) return err(new MalformedWireResponse("expected a JSON object", line));
	if (Object.hasOwn(decoded, "error")) {
		const failure = StorageFailure.parse(decoded.error);
		if (failure._tag === "err") return err(new MalformedWireResponse(failure.error.message, line));
		return ok({ kind: "failed", failure: failure.value });
	}
	if (Object.hasOwn(decoded, "ok")) return ok({ kind: "ok", value: decoded.ok });
	return err(new MalformedWireResponse('expected an "ok" or an "error" member', line));
}

/**
 * Parse the `ok` value of a `commit` response.
 *
 * @param value - The decoded `ok` value.
 * @returns The seqs and the optional refusal, or `MalformedWireResponse` when a member is missing or mistyped.
 */
export function parseCommitReply(value: unknown): Result<CommitReply, MalformedWireResponse> {
	const line = JSON.stringify(value);
	if (!isJsonObject(value)) return err(new MalformedWireResponse("a commit answers a JSON object", line));
	const seqs: number[] = [];
	if (!Array.isArray(value.seqs)) return err(new MalformedWireResponse('"seqs" must be an array', line));
	for (const seq of value.seqs) {
		if (typeof seq !== "number" || !Number.isSafeInteger(seq)) {
			return err(new MalformedWireResponse('"seqs" must hold safe integers', line));
		}
		seqs.push(seq);
	}
	if (!Object.hasOwn(value, "refused")) return ok({ seqs });
	const refused = StorageFailure.parse(value.refused);
	if (refused._tag === "err") return err(new MalformedWireResponse(refused.error.message, line));
	return ok({ seqs, refused: refused.value });
}

/**
 * Give a number that crossed the wire the oracle's ID brand.
 *
 * @param value - A record ID as a plain number.
 * @returns The same number, typed as the ID kind the caller names.
 */
export function wireId<I extends Id<string>>(value: number): I {
	// SAFETY: the oracle's ID brands exist only at compile time, and an ID is a plain JSON number on the wire. The
	// oracle's own `idFromNumber` makes the same cast at its decoding boundaries. It is not exported from a subpath
	// that loads without the whole harness.
	return value as I;
}

/**
 * Give a number that crossed the wire the oracle's commit-sequence brand.
 *
 * @param value - A commit seq as a plain number.
 * @returns The same number, typed as a `Seq`.
 */
export function wireSeq(value: number): Seq {
	// SAFETY: as for `wireId`. The brand exists only at compile time, and a seq is a plain JSON number on the wire.
	return value as Seq;
}
