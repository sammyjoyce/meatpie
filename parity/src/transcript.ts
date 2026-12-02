// A transcript: every call a script makes on a storage, with its outcome, in the order the calls start. Two storages
// behave alike under a script when their rendered transcripts are equal.

import type { Storage } from "./oracle.ts";
import { isJsonObject } from "./prelude.ts";
import * as StorageFailure from "./storage-failure.ts";

/** One call on a storage. `outcome` is filled when the call settles. */
export type TranscriptStep = {
	/** The `Storage` method, or `$script` for a script that threw. */
	readonly method: string;
	/** The call's arguments as JSON, without the context and without callbacks. */
	readonly args: readonly unknown[];
	/** `{ ok }` with the result, where an absent record is `null`, or `{ failed }` with the failure. */
	outcome: unknown;
};

const CURSOR_ARGUMENT = 2;

function detach(value: unknown): unknown {
	// A JSON round trip, as the wire makes: it copies the value, drops `undefined` members, and turns an `undefined`
	// argument into `null`, so both sides of a comparison are recorded the same way.
	return JSON.parse(JSON.stringify(value ?? null));
}

/**
 * Wrap a storage so that every call on it is appended to `steps`.
 *
 * Steps are appended when a call starts, not when it settles, because a script may start a read inside a commit's
 * receipt, and an in-process storage and a subject process settle those two calls in different orders.
 *
 * @param storage - The storage to record.
 * @param steps - Receives one step per call.
 * @returns A storage that behaves as `storage` does.
 */
export function recordingStorage(storage: Storage, steps: TranscriptStep[]): Storage {
	const commit: Storage["commit"] = async (batches, receive, context) => {
		const receipts: number[][] = [];
		const step: TranscriptStep = { method: "commit", args: [detach(batches)], outcome: undefined };
		steps.push(step);
		try {
			const result = await storage.commit(
				batches,
				(index, seq) => {
					receipts.push([index, seq]);
					receive(index, seq);
				},
				context,
			);
			const refused = result.kind === "refused" ? { refused: StorageFailure.classify(result.refused) } : {};
			step.outcome = { ok: { receipts, stored: result.stored, ...refused } };
			return result;
		} catch (error) {
			step.outcome = { receipts, failed: StorageFailure.classify(error) };
			throw error;
		}
	};
	return new Proxy(storage, {
		get(target, property) {
			if (property === "commit") return commit;
			const member: unknown = Reflect.get(target, property, target);
			if (typeof member !== "function" || typeof property !== "string") return member;
			return async (...args: unknown[]): Promise<unknown> => {
				// Every method but `mintId` ends with the context, which is not part of the call's meaning.
				const recorded = property === "mintId" ? [] : args.slice(0, -1);
				const step: TranscriptStep = { method: property, args: recorded.map(detach), outcome: undefined };
				steps.push(step);
				try {
					const result: unknown = await Reflect.apply(member, target, args);
					step.outcome = { ok: detach(result) };
					return result;
				} catch (error) {
					step.outcome = { failed: StorageFailure.classify(error) };
					throw error;
				}
			};
		},
	});
}

/**
 * The step that records a script which threw instead of finishing.
 *
 * @param error - What the script threw.
 * @returns A `$script` step. Only a subject that diverged makes a script throw, so the oracle's transcript has none.
 */
export function scriptFailure(error: unknown): TranscriptStep {
	const threw = error instanceof Error ? `${error.name}: ${error.message}` : String(error);
	return { method: "$script", args: [], outcome: { threw } };
}

function sortKeys(value: unknown): unknown {
	if (Array.isArray(value)) return value.map(sortKeys);
	if (!isJsonObject(value)) return value;
	const sorted: [string, unknown][] = [];
	for (const key of Object.keys(value).sort()) sorted.push([key, sortKeys(value[key])]);
	return Object.fromEntries(sorted);
}

function cursorToken(cursor: unknown, seen: Map<string, number>): unknown {
	if (cursor === null || cursor === undefined) return null;
	const key = JSON.stringify(sortKeys(cursor));
	let index = seen.get(key);
	if (index === undefined) {
		index = seen.size;
		seen.set(key, index);
	}
	return { $cursor: index };
}

function withCursorTokens(step: TranscriptStep, seen: Map<string, number>): TranscriptStep {
	if (!step.method.startsWith("scan")) return step;
	const args = step.args.map((arg, index) => (index === CURSOR_ARGUMENT ? cursorToken(arg, seen) : arg));
	const { outcome } = step;
	if (!isJsonObject(outcome) || !isJsonObject(outcome.ok) || !Object.hasOwn(outcome.ok, "next")) {
		return { method: step.method, args, outcome };
	}
	const page = { ...outcome.ok, next: cursorToken(outcome.ok.next, seen) };
	return { method: step.method, args, outcome: { ...outcome, ok: page } };
}

/**
 * Render a transcript for comparison, one line of JSON per step.
 *
 * Object keys are sorted, so key order is not compared. A scan cursor is replaced by a token that names its first
 * appearance, because the oracle calls cursors backend-owned: two storages must agree on which cursor a call carries,
 * not on what is inside it.
 *
 * @param steps - A finished transcript.
 * @returns One string per step. Two transcripts are equal when these arrays are equal.
 */
export function render(steps: readonly TranscriptStep[]): string[] {
	const seen = new Map<string, number>();
	return steps.map((step) => JSON.stringify(sortKeys(withCursorTokens(step, seen))));
}
