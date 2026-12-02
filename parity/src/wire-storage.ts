// A subject process as an oracle `Storage`: every method becomes one request line, and every response line settles
// one call. The upstream suite and the transcript recorder then drive a subject exactly as they drive the oracle.

import { type ChildProcessWithoutNullStreams, spawn } from "node:child_process";
import type {
	CommitResult,
	Context,
	ConversationId,
	ConversationQuery,
	ConversationRecord,
	Cursor,
	DocumentAddress,
	DocumentId,
	DocumentPoint,
	DocumentQuery,
	DocumentRecord,
	EntryId,
	EntryQuery,
	EntryRecord,
	Id,
	JsonValue,
	Page,
	Seq,
	Storage,
	StorageWrite,
	StoredDocument,
	SubmissionId,
	SubmissionQuery,
	SubmissionRecord,
	TaskId,
	TaskQuery,
	TaskRecord,
} from "./oracle.ts";
import { REPOSITORY_ROOT } from "./oracle-pin.ts";
import type { SubjectCommand } from "./parity-config.ts";
import { StorageFailureError } from "./storage-failure.ts";
import { lineSplitter } from "./wire-lines.ts";
import {
	type BackendSpec,
	parseCommitReply,
	parseResponse,
	type WireRequest,
	wireId,
	wireSeq,
} from "./wire-protocol.ts";

const STDERR_TAIL_LENGTH = 4_000;
const EXIT_GRACE_MS = 5_000;

type StoredTask = TaskRecord<JsonValue, JsonValue, JsonValue>;
type StoredEntry = { readonly entry: EntryRecord; readonly commitSeq: Seq };
type Waiting = { readonly resolve: (value: unknown) => void; readonly reject: (error: Error) => void };

/** How a subject process ended. */
export type SubjectExit = {
	readonly code: number | null;
	readonly signal: NodeJS.Signals | null;
	/** The end of what the subject wrote to stderr. */
	readonly stderr: string;
};

/** The subject did not start, died, or broke the wire protocol. This is not a storage failure. */
export class SubjectProtocolError extends Error {
	readonly _tag = "SubjectProtocolError";

	constructor(problem: string, stderr: string) {
		super(stderr === "" ? problem : `${problem}\nSubject stderr:\n${stderr}`);
	}
}

function unchecked<T>(value: unknown): T {
	// SAFETY: a subject's reply is deliberately not parsed into the oracle's record types. The upstream suite's
	// assertions and the transcript comparison are the checks on its shape. A parser here would report a malformed
	// record as a driver error and hide what the subject sent.
	return value as T;
}

function present<T>(value: unknown): T | undefined {
	return value === null ? undefined : unchecked<T>(value);
}

/** One subject process, opened on one storage, as a `Storage`. */
export class WireStorage implements Storage {
	private readonly label: string;
	private readonly child: ChildProcessWithoutNullStreams;
	private readonly exited: Promise<SubjectExit>;
	private readonly waiting: Waiting[] = [];
	private readonly idleWaiters: (() => void)[] = [];
	private stderr = "";
	private broken: SubjectProtocolError | undefined;

	private constructor(subject: SubjectCommand) {
		this.label = subject.label;
		this.child = spawn(subject.executable, [...subject.args], {
			cwd: REPOSITORY_ROOT,
			env: { ...process.env, ...subject.env },
			stdio: ["pipe", "pipe", "pipe"],
		});
		this.child.stderr.setEncoding("utf8");
		this.child.stderr.on("data", (chunk: string) => {
			this.stderr = `${this.stderr}${chunk}`.slice(-STDERR_TAIL_LENGTH);
		});
		// A write to a subject that died fails here. The exit below reports it with the subject's stderr.
		this.child.stdin.on("error", () => {});
		this.child.stdout.setEncoding("utf8");
		this.child.stdout.on(
			"data",
			lineSplitter((line) => {
				this.settle(line);
			}),
		);
		this.exited = new Promise((resolveExit) => {
			this.child.on("error", (cause) => {
				this.breakWith(`${this.label} could not start: ${cause.message}`);
				resolveExit({ code: null, signal: null, stderr: this.stderr });
			});
			this.child.on("close", (code, signal) => {
				this.breakWith(`${this.label} exited with code ${code} and signal ${signal}`);
				resolveExit({ code, signal, stderr: this.stderr });
			});
		});
	}

	/**
	 * Start a subject and open one storage in it.
	 *
	 * @param subject - The process to start.
	 * @param spec - The backend the subject opens.
	 * @returns The storage, once the subject answered `open`.
	 * @throws `SubjectProtocolError` when the subject does not start or does not answer.
	 */
	static async open(subject: SubjectCommand, spec: BackendSpec): Promise<WireStorage> {
		const storage = new WireStorage(subject);
		try {
			await storage.call({ method: "open", ...spec });
		} catch (error) {
			await storage.dispose();
			throw error;
		}
		return storage;
	}

	/**
	 * End the subject by closing its stdin, and wait for it to exit.
	 *
	 * @returns How the subject exited. It never throws, so a caller can report its own failure first.
	 */
	async dispose(): Promise<SubjectExit> {
		this.child.stdin.end();
		const kill = setTimeout(() => this.child.kill("SIGKILL"), EXIT_GRACE_MS);
		try {
			return await this.exited;
		} finally {
			clearTimeout(kill);
		}
	}

	/**
	 * Stop the subject with SIGKILL once it has answered every request sent so far, without a close request.
	 *
	 * This is a crash after the last acknowledged call. What that call stored must survive it.
	 *
	 * @returns How the subject exited.
	 */
	async kill(): Promise<SubjectExit> {
		if (this.waiting.length > 0 && this.broken === undefined) {
			await new Promise<void>((resolveIdle) => {
				this.idleWaiters.push(resolveIdle);
			});
		}
		this.child.kill("SIGKILL");
		return this.exited;
	}

	async commit(
		batches: readonly (readonly StorageWrite[])[],
		receive: (index: number, seq: Seq) => void,
		_context: Context,
	): Promise<CommitResult> {
		const reply = parseCommitReply(await this.call({ method: "commit", batches }));
		if (reply._tag === "err") throw new SubjectProtocolError(reply.error.message, this.stderr);
		const { seqs, refused } = reply.value;
		for (const [index, seq] of seqs.entries()) receive(index, wireSeq(seq));
		if (refused === undefined) return { kind: "stored", stored: seqs.length };
		return { kind: "refused", stored: seqs.length, refused: new StorageFailureError(refused) };
	}

	async mintId<I extends Id<string>>(): Promise<I> {
		return unchecked<I>(await this.call({ method: "mintId" }));
	}

	conversation(id: ConversationId, _context: Context): Promise<ConversationRecord | undefined> {
		return this.read({ method: "conversation", id });
	}

	scanConversations(
		query: ConversationQuery,
		limit: number,
		cursor: Cursor | undefined,
		_context: Context,
	): Promise<Page<ConversationRecord, Cursor>> {
		return this.scan({ method: "scanConversations", query, limit, cursor });
	}

	entry(id: EntryId, context: Context): Promise<StoredEntry | undefined>;
	entry(conversationId: ConversationId, id: EntryId, context: Context): Promise<StoredEntry | undefined>;
	entry(
		idOrConversationId: EntryId | ConversationId,
		idOrContext: EntryId | Context,
		_context?: Context,
	): Promise<StoredEntry | undefined> {
		if (typeof idOrContext !== "number") {
			return this.read({ method: "entry", id: wireId<EntryId>(idOrConversationId) });
		}
		return this.read({
			method: "entry",
			conversationId: wireId<ConversationId>(idOrConversationId),
			id: idOrContext,
		});
	}

	findLatestHeadMarker(
		conversationId: ConversationId,
		atOrBeforeEntryId: EntryId | undefined,
		_context: Context,
	): Promise<(EntryRecord & { readonly head: EntryId }) | undefined> {
		return this.read({ method: "findLatestHeadMarker", conversationId, atOrBeforeEntryId });
	}

	scanEntries(
		query: EntryQuery,
		limit: number,
		cursor: Cursor | undefined,
		_context: Context,
	): Promise<Page<EntryRecord, Cursor>> {
		return this.scan({ method: "scanEntries", query, limit, cursor });
	}

	task(id: TaskId, _context: Context): Promise<StoredTask | undefined> {
		return this.read({ method: "task", id });
	}

	scanTasks(
		query: TaskQuery,
		limit: number,
		cursor: Cursor | undefined,
		_context: Context,
	): Promise<Page<StoredTask, Cursor>> {
		return this.scan({ method: "scanTasks", query, limit, cursor });
	}

	submission(id: SubmissionId, _context: Context): Promise<SubmissionRecord | undefined> {
		return this.read({ method: "submission", id });
	}

	scanSubmissions(
		query: SubmissionQuery,
		limit: number,
		cursor: Cursor | undefined,
		_context: Context,
	): Promise<Page<SubmissionRecord, Cursor>> {
		return this.scan({ method: "scanSubmissions", query, limit, cursor });
	}

	submissionByRequest(
		conversationId: ConversationId,
		requestId: string,
		_context: Context,
	): Promise<SubmissionRecord | undefined> {
		return this.read({ method: "submissionByRequest", conversationId, requestId });
	}

	findDocument(address: DocumentAddress, at: DocumentPoint, _context: Context): Promise<DocumentRecord | undefined> {
		return this.read({ method: "findDocument", address, at });
	}

	document(id: DocumentId, at: DocumentPoint, _context: Context): Promise<StoredDocument | undefined> {
		return this.read({ method: "document", id, at });
	}

	scanDocuments(
		query: DocumentQuery,
		limit: number,
		cursor: Cursor | undefined,
		_context: Context,
	): Promise<Page<DocumentRecord, Cursor>> {
		return this.scan({ method: "scanDocuments", query, limit, cursor });
	}

	async close(_context: Context): Promise<void> {
		await this.call({ method: "close" });
	}

	private async read<T>(request: WireRequest): Promise<T | undefined> {
		return present<T>(await this.call(request));
	}

	private async scan<T>(request: WireRequest): Promise<Page<T, Cursor>> {
		return unchecked<Page<T, Cursor>>(await this.call(request));
	}

	private call(request: WireRequest): Promise<unknown> {
		if (this.broken !== undefined) return Promise.reject(this.broken);
		// Encoded before this call returns: a caller may change its arguments afterwards, and the storage must not see it.
		const line = `${JSON.stringify(request)}\n`;
		return new Promise((resolve, reject) => {
			this.waiting.push({ resolve, reject });
			this.child.stdin.write(line);
		});
	}

	private settle(line: string): void {
		const next = this.waiting.shift();
		if (next === undefined) {
			this.breakWith(`${this.label} wrote a response that no request asked for: ${line}`);
			return;
		}
		const response = parseResponse(line);
		if (response._tag === "err") next.reject(new SubjectProtocolError(response.error.message, this.stderr));
		else if (response.value.kind === "failed") next.reject(new StorageFailureError(response.value.failure));
		else next.resolve(response.value.value);
		this.wakeIdleWaiters();
	}

	private wakeIdleWaiters(): void {
		if (this.waiting.length > 0) return;
		for (const wake of this.idleWaiters.splice(0)) wake();
	}

	private breakWith(problem: string): void {
		this.broken ??= new SubjectProtocolError(problem, this.stderr);
		for (const next of this.waiting.splice(0)) next.reject(this.broken);
		this.wakeIdleWaiters();
	}
}
