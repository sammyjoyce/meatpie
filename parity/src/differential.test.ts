// Check 2 of 3: each script runs on the oracle's storage and on the subject's, and the two transcripts must be equal.
// This compares every result of every call, where the upstream suite compares only what its expectations name.

import { describe, expect, it } from "vitest";
import { record } from "./differential.ts";
import { EXTRA_SCRIPTS } from "./extra-scripts.ts";
import * as ParityConfig from "./parity-config.ts";
import * as Rulings from "./rulings.ts";
import { upstreamScripts } from "./scripts.ts";
import { oracleProvider, subjectProvider, withBackendSpec } from "./storage-providers.ts";
import { render } from "./transcript.ts";

const config = ParityConfig.load();
const rulings = Rulings.load();
const scripts = [...upstreamScripts(), ...EXTRA_SCRIPTS];

for (const backend of config.backends) {
	describe(`differential: ${config.subject.label} against the oracle on ${backend}`, () => {
		for (const script of scripts) {
			const run = Rulings.find(rulings, "differential", backend, script.name) === undefined ? it : it.fails;
			run(script.name, async () => {
				const oracle = await withBackendSpec(backend, (spec) => record(script, oracleProvider(spec)));
				const subject = await withBackendSpec(backend, (spec) =>
					record(script, subjectProvider(config.subject, spec)),
				);
				expect(render(subject)).toEqual(render(oracle));
			});
		}
	});
}

it("differential: every ruling names a script", () => {
	const names = scripts.map((script) => script.name);
	expect(Rulings.stale(rulings, "differential", config.backends, names)).toEqual([]);
});
