// Runs one script on one storage and returns what the storage did.

import type { StorageConformanceProvider } from "./oracle-testing.ts";
import { type ParityScript, SILENT_ASSERTIONS } from "./scripts.ts";
import { recordingStorage, scriptFailure, type TranscriptStep } from "./transcript.ts";
import { SubjectProtocolError } from "./wire-storage.ts";

/**
 * Run a script and record every storage call it makes.
 *
 * @param script - The script to run.
 * @param provider - Supplies the one fresh storage the script runs on.
 * @returns The transcript. A script that threw ends it with a `$script` step, so the comparison shows where.
 * @throws `SubjectProtocolError` when the subject did not start, died, or broke the protocol. That is a failure of
 *   the run, not a difference in behavior, so it is not folded into the transcript.
 */
export async function record(script: ParityScript, provider: StorageConformanceProvider): Promise<TranscriptStep[]> {
	const steps: TranscriptStep[] = [];
	try {
		await script.run({
			assertions: SILENT_ASSERTIONS,
			withStorage: (use) => provider((storage) => use(recordingStorage(storage, steps))),
		});
	} catch (error) {
		if (error instanceof SubjectProtocolError) throw error;
		steps.push(scriptFailure(error));
	}
	return steps;
}
