// Line framing for the wire protocol. A line ends at a line feed (U+000A) and nowhere else.
//
// Node's `readline` is not used: it also ends a line at U+2028 and U+2029, which JSON allows unescaped inside a
// string, so it cuts such a message in two.

/**
 * Make a function that takes decoded text as it arrives and reports each complete line.
 *
 * @param onLine - Called once per line, without its line feed, in order.
 * @returns A function to call with every chunk. Text after the last line feed waits for the next chunk.
 */
export function lineSplitter(onLine: (line: string) => void): (chunk: string) => void {
	let partial = "";
	return (chunk) => {
		const pieces = `${partial}${chunk}`.split("\n");
		partial = pieces.pop() ?? "";
		for (const piece of pieces) onLine(piece);
	};
}
