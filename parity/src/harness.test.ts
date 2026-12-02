// The driver's own checks: a wrong subject must turn the checks red, and a subject that does not run must be reported
// as that and not as a difference in behavior. They use the reference subject, so they need no `PARITY_SUBJECT`.

import { readFile, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { record } from "./differential.ts";
import { BACKGROUND_CONTEXT, ROOT_CONVERSATION_ID } from "./oracle.ts";
import { createExpectAssertions } from "./oracle-testing.ts";
import * as ParityConfig from "./parity-config.ts";
import { type ParityScript, upstreamScripts } from "./scripts.ts";
import { withStateWalk } from "./state-walk.ts";
import {
	oracleOpener,
	oracleProvider,
	restartingProvider,
	type StorageOpener,
	subjectProvider,
	withBackendSpec,
} from "./storage-providers.ts";
import { render } from "./transcript.ts";
import type { BackendSpec } from "./wire-protocol.ts";
import { SubjectProtocolError, WireStorage } from "./wire-storage.ts";

const DOCUMENT_CASE = "reconstructs rewindable documents and preserves half-open incarnations";
const memory = { backend: "memory" } as const;

function documentScript(): ParityScript {
	const found = upstreamScripts().find((script) => script.name === DOCUMENT_CASE);
	if (found === undefined) throw new Error(`The upstream suite has no case named ${JSON.stringify(DOCUMENT_CASE)}`);
	return found;
}

describe("harness: the checks tell a right subject from a wrong one", () => {
	const script = documentScript();
	const right = ParityConfig.referenceSubject();
	// This subject reports one delta too many for every document it reads.
	const wrong = ParityConfig.referenceSubject({ PARITY_ORACLE_PROBE_FAULT: "deltas-since-base" });

	it("the reference subject's transcript equals the oracle's", async () => {
		const oracle = render(await record(script, oracleProvider(memory)));
		expect(render(await record(script, subjectProvider(right, memory)))).toEqual(oracle);
	});

	it("a subject that miscounts deltas has another transcript", async () => {
		const oracle = render(await record(script, oracleProvider(memory)));
		const subject = render(await record(script, subjectProvider(wrong, memory)));
		expect(subject).toHaveLength(oracle.length);
		expect(subject).not.toEqual(oracle);
	});

	it("the upstream case passes on the reference subject and fails on the wrong one", async () => {
		const assertions = createExpectAssertions(expect);
		await script.run({ assertions, withStorage: subjectProvider(right, memory) });
		await expect(script.run({ assertions, withStorage: subjectProvider(wrong, memory) })).rejects.toThrow();
	});
});

describe("harness: a subject that does not run is a protocol error", () => {
	const script = documentScript();

	it("a subject that cannot start", async () => {
		const missing: ParityConfig.SubjectCommand = {
			label: "missing subject",
			executable: join(tmpdir(), "meatpie-parity-no-such-probe"),
			args: [],
			env: {},
		};
		await expect(record(script, subjectProvider(missing, memory))).rejects.toBeInstanceOf(SubjectProtocolError);
	});

	it("a subject that answers something other than a response", async () => {
		const garbled: ParityConfig.SubjectCommand = {
			label: "garbled subject",
			executable: process.execPath,
			args: ["-e", "process.stdin.on('data', () => console.log('not a response'))"],
			env: {},
		};
		await expect(record(script, subjectProvider(garbled, memory))).rejects.toBeInstanceOf(SubjectProtocolError);
	});

	it("a subject that exits before it answers", async () => {
		const dying: ParityConfig.SubjectCommand = {
			label: "dying subject",
			executable: process.execPath,
			args: ["-e", "console.error('probe panicked'); process.exit(3)"],
			env: {},
		};
		await expect(record(script, subjectProvider(dying, memory))).rejects.toThrow("probe panicked");
	});
});

describe("harness: the cross-open check sees what a reopen loses", () => {
	const script = withStateWalk(documentScript());

	/** An oracle opener that first removes the newest commit marker, as a writer that lost its last commit would. */
	function forgetfulOpener(spec: BackendSpec): StorageOpener {
		return async () => {
			if (spec.backend !== "jsonl") throw new Error("The forgetful opener needs the jsonl backend");
			const main = join(spec.directory, "main.jsonl");
			const lines = (await readFile(main, "utf8")).split("\n").filter((line) => line !== "");
			await writeFile(
				main,
				lines
					.slice(0, -1)
					.map((line) => `${line}\n`)
					.join(""),
			);
			return oracleOpener(spec)();
		};
	}

	const run = (openers: (spec: BackendSpec) => readonly [StorageOpener, ...StorageOpener[]]): Promise<string[]> =>
		withBackendSpec("jsonl", async (spec) => render(await record(script, restartingProvider(openers(spec)))));

	it("two runs of the oracle under restarts have equal transcripts", async () => {
		expect(await run((spec) => [oracleOpener(spec)])).toEqual(await run((spec) => [oracleOpener(spec)]));
	});

	it("a reopen that lost a commit has another transcript", async () => {
		const expected = await run((spec) => [oracleOpener(spec)]);
		const lossy = await run((spec) => [oracleOpener(spec), forgetfulOpener(spec)]);
		expect(lossy).not.toEqual(expected);
	});

	it("the state walk reads more than the script does", async () => {
		const plain = await withBackendSpec("jsonl", (spec) => record(documentScript(), oracleProvider(spec)));
		const walked = await withBackendSpec("jsonl", (spec) => record(script, oracleProvider(spec)));
		expect(walked.length).toBeGreaterThan(plain.length);
		expect(walked.slice(0, plain.length).map((step) => step.method)).toEqual(plain.map((step) => step.method));
	});
});

describe("harness: a killed subject", () => {
	it("answers the requests already sent, then dies by SIGKILL without a close request", async () => {
		const storage = await WireStorage.open(ParityConfig.referenceSubject(), memory);
		const pending = storage.conversation(ROOT_CONVERSATION_ID, BACKGROUND_CONTEXT);
		const exit = await storage.kill();
		expect(await pending).toBeUndefined();
		expect(exit.signal).toBe("SIGKILL");
		await expect(storage.conversation(ROOT_CONVERSATION_ID, BACKGROUND_CONTEXT)).rejects.toBeInstanceOf(
			SubjectProtocolError,
		);
	});
});
