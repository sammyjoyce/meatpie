// Entrypoint: the reference subject. It serves the oracle's own storages over the wire protocol, so that a run against
// it tests the driver and the protocol with a subject that is known to be right. Run it with
// `node --conditions=source src/oracle-probe.ts`.
//
// A real subject, such as the Zig probe, replaces this file. `PROTOCOL.md` says what it must do.

import { BACKGROUND_CONTEXT, type Storage } from "./oracle.ts";
import { openOracleStorage } from "./oracle-storage.ts";
import { casesHandled, isJsonObject } from "./prelude.ts";
import * as StorageFailure from "./storage-failure.ts";
import { lineSplitter } from "./wire-lines.ts";
import { METHODS, type WireRequest } from "./wire-protocol.ts";

const context = BACKGROUND_CONTEXT;

/** The wrong answers this subject can be told to give, so that the self-check can prove the checks notice one. */
const FAULTS = ["none", "deltas-since-base"] as const;
type Fault = (typeof FAULTS)[number];

type StorageRequest = Exclude<WireRequest, { readonly method: "open" }>;

function stop(problem: string): never {
	console.error(`oracle-probe: ${problem}`);
	process.exit(2);
}

function parseFault(text: string | undefined): Fault {
	const fault = FAULTS.find((known) => known === (text ?? "none"));
	if (fault === undefined) return stop(`PARITY_ORACLE_PROBE_FAULT must be one of ${FAULTS.join(", ")}`);
	return fault;
}

function parseRequest(line: string): WireRequest {
	let decoded: unknown;
	try {
		decoded = JSON.parse(line);
	} catch {
		return stop(`a request is not JSON: ${line}`);
	}
	if (!isJsonObject(decoded) || !METHODS.some((method) => method === decoded.method)) {
		return stop(`a request names no known method: ${line}`);
	}
	// SAFETY: the only writer of these lines is `WireStorage` in this package, which builds them from the `WireRequest`
	// type. The method is checked above, and the oracle storage treats the remaining members as it treats any caller's
	// arguments. A real subject parses its requests itself.
	return decoded as WireRequest;
}

async function answer(storage: Storage, request: StorageRequest, fault: Fault): Promise<unknown> {
	switch (request.method) {
		case "commit": {
			const seqs: number[] = [];
			const result = await storage.commit(
				request.batches,
				(_index, seq) => {
					seqs.push(seq);
				},
				context,
			);
			if (result.kind === "stored") return { seqs };
			return { seqs, refused: StorageFailure.classify(result.refused) };
		}
		case "mintId":
			return storage.mintId();
		case "conversation":
			return storage.conversation(request.id, context);
		case "scanConversations":
			return storage.scanConversations(request.query, request.limit, request.cursor, context);
		case "entry":
			if (request.conversationId === undefined) return storage.entry(request.id, context);
			return storage.entry(request.conversationId, request.id, context);
		case "findLatestHeadMarker":
			return storage.findLatestHeadMarker(request.conversationId, request.atOrBeforeEntryId, context);
		case "scanEntries":
			return storage.scanEntries(request.query, request.limit, request.cursor, context);
		case "task":
			return storage.task(request.id, context);
		case "scanTasks":
			return storage.scanTasks(request.query, request.limit, request.cursor, context);
		case "submission":
			return storage.submission(request.id, context);
		case "scanSubmissions":
			return storage.scanSubmissions(request.query, request.limit, request.cursor, context);
		case "submissionByRequest":
			return storage.submissionByRequest(request.conversationId, request.requestId, context);
		case "findDocument":
			return storage.findDocument(request.address, request.at, context);
		case "document": {
			const stored = await storage.document(request.id, request.at, context);
			if (stored === undefined || fault !== "deltas-since-base") return stored;
			return { ...stored, deltasSinceBase: stored.deltasSinceBase + 1 };
		}
		case "scanDocuments":
			return storage.scanDocuments(request.query, request.limit, request.cursor, context);
		case "close":
			return storage.close(context);
		default:
			return casesHandled(request);
	}
}

type Reply = { readonly ok: unknown } | { readonly error: StorageFailure.StorageFailure };

async function main(): Promise<void> {
	const fault = parseFault(process.env.PARITY_ORACLE_PROBE_FAULT);
	let storage: Storage | undefined;

	const serve = async (line: string): Promise<void> => {
		const request = parseRequest(line);
		let reply: Reply;
		try {
			if (request.method === "open") {
				if (storage !== undefined) stop("a second open request");
				storage = await openOracleStorage(request);
				reply = { ok: null };
			} else {
				if (storage === undefined) stop("the first request must be open");
				reply = { ok: (await answer(storage, request, fault)) ?? null };
			}
		} catch (error) {
			reply = { error: StorageFailure.classify(error) };
		}
		process.stdout.write(`${JSON.stringify(reply)}\n`);
	};

	// One request is answered before the next is read, so responses leave in request order.
	const lines: string[] = [];
	const split = lineSplitter((line) => lines.push(line));
	process.stdin.setEncoding("utf8");
	for await (const chunk of process.stdin) {
		split(String(chunk));
		for (const line of lines.splice(0)) await serve(line);
	}
}

await main();
