// Coverage accounting: the scripts must reach every storage method, every write type, every document operation and
// every failure code, or name why one cannot be reached. It runs on the oracle alone, so it needs no subject.

import { readFileSync } from "node:fs";
import { join } from "node:path";
import { beforeAll, describe, expect, it } from "vitest";
import { record } from "./differential.ts";
import { EXTRA_SCRIPTS } from "./extra-scripts.ts";
import { PARITY_ROOT } from "./oracle-pin.ts";
import { isJsonObject } from "./prelude.ts";
import { upstreamScripts } from "./scripts.ts";
import { withStateWalk } from "./state-walk.ts";
import * as StorageFailure from "./storage-failure.ts";
import { oracleOpener, oracleProvider, restartingProvider, withBackendSpec } from "./storage-providers.ts";
import type { TranscriptStep } from "./transcript.ts";
import { METHODS } from "./wire-protocol.ts";

const WRITE_TYPES = [
	"conversation",
	"entry",
	"task",
	"submission",
	"document.create",
	"document.copy",
	"document.change",
	"document.retire",
];
const OPERATION_KINDS = ["r", "s", "d", "a", "t", "p", "m"];

/** The failure codes that no script reaches on the oracle, each with the reason. */
const UNREACHED: Readonly<Partial<Record<StorageFailure.StorageFailure["code"], string>>> = {
	document_exists: "the global ID check refuses a second creation first, as id_taken",
	document_delta_without_base: "needs a creation whose content is a delta, which the write type forbids",
	document_corrupt: "needs stored content that no sequence of valid commits produces",
	cursor_invalid: "needs a malformed cursor, which a typed caller cannot build",
	order_invalid: "needs a scan order outside the two, which a typed caller cannot build",
	read_only: "needs a read-only open, which the protocol does not have yet",
	unclassified: "is the driver's name for a failure it does not know",
};

const scripts = [...upstreamScripts(), ...EXTRA_SCRIPTS];
const steps: TranscriptStep[] = [];

function members(value: unknown): readonly unknown[] {
	return Array.isArray(value) ? value : [];
}

function writesOf(step: TranscriptStep): readonly Readonly<Record<string, unknown>>[] {
	if (step.method !== "commit") return [];
	return members(step.args[0]).flatMap(members).filter(isJsonObject);
}

function failureCodeOf(step: TranscriptStep): unknown {
	if (!isJsonObject(step.outcome)) return undefined;
	if (isJsonObject(step.outcome.failed)) return step.outcome.failed.code;
	if (isJsonObject(step.outcome.ok) && isJsonObject(step.outcome.ok.refused)) return step.outcome.ok.refused.code;
	return undefined;
}

function operationKindsOf(write: Readonly<Record<string, unknown>>): readonly unknown[] {
	if (!isJsonObject(write.content) || write.content.kind !== "delta") return [];
	return members(write.content.ops).map((op) => members(op)[0]);
}

function sorted(values: Iterable<unknown>): unknown[] {
	return [...new Set(values)].sort();
}

beforeAll(async () => {
	for (const script of scripts) steps.push(...(await record(script, oracleProvider({ backend: "memory" }))));
});

describe("protocol coverage: what the scripts reach on the oracle", () => {
	it("no script throws, and no failure is unknown to the driver", () => {
		expect(steps.filter((step) => step.method === "$script")).toEqual([]);
		expect(steps.filter((step) => failureCodeOf(step) === "unclassified")).toEqual([]);
	});

	it("every storage method is called", () => {
		expect(sorted(steps.map((step) => step.method))).toEqual(sorted(METHODS.filter((method) => method !== "open")));
	});

	it("every write type is committed", () => {
		expect(sorted(steps.flatMap(writesOf).map((write) => write.type))).toEqual(sorted(WRITE_TYPES));
	});

	it("every document operation kind is applied", () => {
		expect(sorted(steps.flatMap(writesOf).flatMap(operationKindsOf))).toEqual(sorted(OPERATION_KINDS));
	});

	it("every failure code is reached, or has a stated reason why it cannot be", () => {
		const reached = sorted(steps.map(failureCodeOf).filter((code) => code !== undefined));
		const unreached = Object.keys(UNREACHED);
		expect(reached.filter((code) => unreached.some((known) => known === code))).toEqual([]);
		expect(sorted([...reached, ...unreached])).toEqual(sorted(StorageFailure.CODES));
	});

	it("no script throws when the oracle is reopened after every commit", async () => {
		// A script that relies on a minted ID that nothing stored breaks here: a reopen mints that ID again.
		const thrown: string[] = [];
		for (const script of scripts) {
			const restarted = await withBackendSpec("jsonl", (spec) =>
				record(withStateWalk(script), restartingProvider([oracleOpener(spec)])),
			);
			if (restarted.some((step) => step.method === "$script")) thrown.push(script.name);
		}
		expect(thrown).toEqual([]);
	});

	it("PROTOCOL.md names every method and every failure code", () => {
		const prose = readFileSync(join(PARITY_ROOT, "PROTOCOL.md"), "utf8");
		const missing = [...METHODS, ...StorageFailure.CODES].filter((name) => !prose.includes(`\`${name}\``));
		expect(missing).toEqual([]);
	});
});
