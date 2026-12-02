// Check 3 of 3: what a reopen recovers. Each script runs on a persistent backend with the storage ended and opened
// again after every commit, and a state walk follows it. The transcript must equal the oracle's own under the same
// schedule. Four variants: the subject restarts, the subject is killed, and the subject and the oracle take turns on
// one directory, in both orders. The last two are the test that pi can open what meatpie writes, and the reverse.
//
// File bytes are not compared. The contract is that each implementation reads the other's files.

import { describe, expect, it } from "vitest";
import { record } from "./differential.ts";
import { EXTRA_SCRIPTS } from "./extra-scripts.ts";
import * as ParityConfig from "./parity-config.ts";
import * as Rulings from "./rulings.ts";
import { upstreamScripts } from "./scripts.ts";
import { withStateWalk } from "./state-walk.ts";
import {
	oracleOpener,
	restartingProvider,
	type StorageOpener,
	subjectOpener,
	withBackendSpec,
} from "./storage-providers.ts";
import { render } from "./transcript.ts";
import type { BackendSpec } from "./wire-protocol.ts";

const config = ParityConfig.load();
const rulings = Rulings.load();
const scripts = [...upstreamScripts(), ...EXTRA_SCRIPTS].map(withStateWalk);
const backends = config.backends.filter((backend) => backend !== "memory");

type Schedule = (spec: BackendSpec) => readonly [StorageOpener, ...StorageOpener[]];

const oracleRestarts: Schedule = (spec) => [oracleOpener(spec)];

/** The subject's schedules, by the name reports and rulings use. */
const VARIANTS: readonly (readonly [string, Schedule])[] = [
	["subject restarts", (spec) => [subjectOpener(config.subject, spec)]],
	["subject is killed", (spec) => [subjectOpener(config.subject, spec, "kill")]],
	["subject then oracle", (spec) => [subjectOpener(config.subject, spec), oracleOpener(spec)]],
	["oracle then subject", (spec) => [oracleOpener(spec), subjectOpener(config.subject, spec)]],
];

const caseName = (variant: string, script: string): string => `${variant}: ${script}`;

for (const backend of backends) {
	// Each case has its own directory, so the cases of one backend run side by side.
	describe.concurrent(`cross-open: ${config.subject.label} against the oracle on ${backend}`, () => {
		for (const script of scripts) {
			const run = (schedule: Schedule): Promise<string[]> =>
				withBackendSpec(backend, async (spec) => render(await record(script, restartingProvider(schedule(spec)))));
			// The four variants of a script share one run of the oracle.
			let expected: Promise<string[]> | undefined;
			for (const [variant, schedule] of VARIANTS) {
				const name = caseName(variant, script.name);
				const check = Rulings.find(rulings, "cross-open", backend, name) === undefined ? it : it.fails;
				check(name, async () => {
					expected ??= run(oracleRestarts);
					expect(await run(schedule)).toEqual(await expected);
				});
			}
		}
	});
}

it("cross-open: every ruling names a case", () => {
	const names = VARIANTS.flatMap(([variant]) => scripts.map((script) => caseName(variant, script.name)));
	expect(Rulings.stale(rulings, "cross-open", backends, names)).toEqual([]);
});
