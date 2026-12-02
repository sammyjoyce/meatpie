// Vitest global setup: refuse to run any check against an oracle that is not the pinned revision.

import * as OraclePin from "./oracle-pin.ts";

/**
 * Check the oracle checkout before any test file loads.
 *
 * @throws When `oracle.json` is invalid or the checkout does not match it. No check may run against another revision.
 */
export default function verifyOracle(): void {
	const loaded = OraclePin.load();
	if (loaded._tag === "err") throw loaded.error;
	const verified = OraclePin.verifyCheckout(loaded.value);
	if (verified._tag === "err") throw verified.error;
}
