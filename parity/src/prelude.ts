// Tiny generic helpers shared by the parity driver.

/** The outcome of an operation whose failure is expected and typed. */
export type Result<T, E> = { readonly _tag: "ok"; readonly value: T } | { readonly _tag: "err"; readonly error: E };

/**
 * Wrap a success value.
 *
 * @param value - The value the operation produced.
 * @returns An `ok` result.
 */
export function ok<T>(value: T): Result<T, never> {
	return { _tag: "ok", value };
}

/**
 * Wrap an expected failure.
 *
 * @param error - The failure the operation produced.
 * @returns An `err` result.
 */
export function err<E>(error: E): Result<never, E> {
	return { _tag: "err", error };
}

/**
 * Fail on a union member that a `switch` did not handle.
 *
 * @param unexpectedCase - The value TypeScript proved cannot exist.
 * @throws Always: reaching this call is a defect.
 */
export function casesHandled(unexpectedCase: never): never {
	throw new Error(`Unhandled case: ${JSON.stringify(unexpectedCase)}`);
}

/**
 * Test for a JSON object.
 *
 * @param value - Any value.
 * @returns True when `value` is an object that is neither `null` nor an array.
 */
export function isJsonObject(value: unknown): value is Readonly<Record<string, unknown>> {
	return value !== null && typeof value === "object" && !Array.isArray(value);
}
