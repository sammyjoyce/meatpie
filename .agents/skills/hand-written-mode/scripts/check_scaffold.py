#!/usr/bin/env python3
"""Validate hand-written-mode scaffold files against Agent Skill guardrails.

Usage:
  python3 scripts/check_scaffold.py --mode impl path/to/file.ts [...]
  python3 scripts/check_scaffold.py --mode test path/to/file.test.ts [...]

Exit codes:
  0 - All checks passed (warnings may still be printed)
  1 - One or more guardrail violations found
  2 - Usage error, or a file that cannot be read as UTF-8 text
"""

from __future__ import annotations

import argparse
import enum
import re
import sys
from pathlib import Path
from typing import NamedTuple, Pattern


class Kind(enum.Enum):
    """What one source line holds."""

    PROSE = "comment or docstring text"
    CODE = "code"
    OTHER = "blank line, or the inside of a multi-line string literal"


class Line(NamedTuple):
    """One source line, split so that each check reads only the part it judges.

    `code` is the code with string literals and comments removed. `comment`
    is the comment or docstring text.
    """

    kind: Kind
    code: str
    comment: str


class Framework(NamedTuple):
    """How one test framework declares a test and opens its body.

    `depth` is the bracket depth, counted from the declaration, at which the
    body opens. A test that is a call takes its body as an argument, so its
    body opens one bracket deep.
    """

    name: str
    declaration: Pattern[str]
    depth: int
    body_open: Pattern[str]


BLANK = Line(Kind.OTHER, "", "")

LINE_COMMENT_RE = re.compile(r"^\s*(?://|#(?!!?\[)|\*|--)")
BLOCK_COMMENT_OPEN_RE = re.compile(r"^\s*/\*")
DOCSTRING_OPEN_RE = re.compile(r"^\s*[A-Za-z]{0,2}(?:\"{3}|'{3})")

TOKEN_RE = re.compile(
    r"(?P<triple>\"{3}|'{3})"
    r"|(?P<string>\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`)"
    r"|(?P<comment>//.*|#(?!!?\[).*|/\*.*?\*/)"
)
BLOCK_CLOSE_RE = {
    '"""': re.compile(r'(?<!\\)"""'),
    "'''": re.compile(r"(?<!\\)'''"),
    "*/": re.compile(r"\*/"),
}

PSEUDOCODE_RE = re.compile(
    r"\b("
    r"create an? (?:empty )?(?:map|dict|list|array|set|object)"
    r"|initialize an? "
    r"|loop (?:over|through)"
    r"|iterate (?:over|through)"
    r"|for each (?:item|element|entry|record)"
    r"|if .+ then "
    r"|(?:append|push) .+ to "
    r"|increment (?:the )?(?:counter|count|index)"
    r"|return (?:true|false|null|none) if "
    r")\b",
    re.IGNORECASE,
)

# Indented control-flow keywords strongly suggest leaked implementation logic.
# `loop`, `select`, `do`, and `match` are also common field names, so they
# count only in the exact shape of a statement.
INDENTED_CONTROL_FLOW_RE = re.compile(
    r"^[ \t]+(?:"
    r"(?:async\s+)?(?:for|while|switch|if|elif|else|try|catch)\b(?:\s*[\(:{]|\s+\S)"
    r"|(?:loop|select|do)\s*\{\s*$"
    r"|match\s+(?!=)\S.*[{:]\s*$"
    r")"
)

STUB_MARKER_RE = re.compile(
    r"(?:NotImplementedError|TODO|todo!\(|unimplemented!\(|panic\(|throw\s+new\s+Error)"
)

SUBGOAL_MARKER_RE = re.compile(r"\bSUBGOAL\s*:")

FRAMEWORKS = (
    Framework(
        "Python pytest",
        re.compile(r"^\s*(?:async\s+)?def\s+test_\w+"),
        0,
        re.compile(r":$"),
    ),
    Framework(
        "JS/TS it/test",
        re.compile(r"^\s*(?:it|test)\s*\("),
        1,
        re.compile(r"[^,(\s]\s*\{$"),
    ),
    Framework(
        "Go func Test*",
        re.compile(r"^\s*func\s+Test(?!Main\s*\()[A-Z0-9_]\w*\s*\("),
        0,
        re.compile(r"\{$"),
    ),
    Framework(
        "Rust #[test]",
        re.compile(r"^\s*#\[(?:\w+::)*test\s*[(\]]"),
        0,
        re.compile(r"\{$"),
    ),
)

ANNOTATION_RE = re.compile(r"^\s*(?:@\w|#!?\[)")

CLAIM_RE = re.compile(r"\bclaim\s*:\s*(.+)", re.IGNORECASE)
CLAIM_TRAILER = " \t*/\"'"

VAGUE_CLAIM_RE = re.compile(
    r"^(?:"
    r"(?:it\s+)?works?(?:\s+correctly|\s+properly|\s+as\s+expected)?"
    r"|should\s+work"
    r"|handles?\s+(?:it|this|errors?|cases?)"
    r"|returns?\s+(?:expected|correct|valid)(?:\s+result|\s+value)?"
    r"|passes?"
    r"|is\s+valid"
    r")\.?$",
    re.IGNORECASE,
)

VAGUE_PHRASE_RE = re.compile(
    r"\b(?:"
    r"works?\s+(?:correctly|properly|fine|as\s+(?:expected|intended))"
    r"|should\s+work"
    r"|returns?\s+(?:the\s+)?(?:expected|correct|valid|right)\s+(?:result|value|output)"
    r"|handles?\s+(?:it|this|errors?|(?:all\s+)?cases?|everything)"
    r"\s+(?:correctly|properly|gracefully)"
    r")\b",
    re.IGNORECASE,
)


def read_lines(path: Path) -> list[str]:
    try:
        return path.read_text(encoding="utf-8-sig").splitlines()
    except (OSError, UnicodeDecodeError) as exc:
        print(f"ERROR: Could not read {path}: {exc}", file=sys.stderr)
        sys.exit(2)


def split_code(line: str) -> tuple[str, str, str | None]:
    """Split a line of code into its code, its comments, and the triple quote it leaves open."""
    code: list[str] = []
    comments: list[str] = []
    pos = 0
    while True:
        token = TOKEN_RE.search(line, pos)
        if token is None:
            code.append(line[pos:])
            return "".join(code), " ".join(comments), None
        code.append(line[pos : token.start()])
        pos = token.end()
        if token.lastgroup == "comment":
            comments.append(token.group())
        elif token.lastgroup == "triple":
            close = BLOCK_CLOSE_RE[token.group()].search(line, pos)
            if close is None:
                return "".join(code), " ".join(comments), token.group()
            pos = close.end()


def classify(lines: list[str]) -> list[Line]:
    """Split each line, tracking block comments and triple-quoted strings across lines."""
    entries: list[Line] = []
    closer: str | None = None
    inside = Kind.PROSE
    opened_at = 0
    for idx, line in enumerate(lines):
        if closer is not None:
            entries.append(Line(inside, "", line if inside is Kind.PROSE else ""))
            if BLOCK_CLOSE_RE[closer].search(line):
                closer = None
        elif not line.strip():
            entries.append(BLANK)
        elif BLOCK_COMMENT_OPEN_RE.match(line):
            entries.append(Line(Kind.PROSE, "", line))
            if "*/" not in line:
                closer, inside = "*/", Kind.PROSE
        elif LINE_COMMENT_RE.match(line):
            entries.append(Line(Kind.PROSE, "", line))
        else:
            code, comment, opened = split_code(line)
            is_docstring = bool(DOCSTRING_OPEN_RE.match(line))
            entries.append(
                Line(Kind.PROSE, "", line) if is_docstring else Line(Kind.CODE, code, comment)
            )
            if opened:
                closer, opened_at = opened, idx
                inside = Kind.PROSE if is_docstring else Kind.OTHER
    if closer is not None and closer != "*/":
        # A string that never closes cannot compile, so its opener was misread.
        entries[opened_at + 1 :] = classify(lines[opened_at + 1 :])
    return entries


def check_impl(path: Path) -> tuple[list[str], list[str]]:
    lines = read_lines(path)
    errors: list[str] = []
    warnings: list[str] = []

    has_stub = False
    has_subgoal = False

    for idx, (line, entry) in enumerate(zip(lines, classify(lines)), start=1):
        if STUB_MARKER_RE.search(line):
            has_stub = True
        if SUBGOAL_MARKER_RE.search(line):
            has_subgoal = True

        match = PSEUDOCODE_RE.search(entry.comment)
        if match:
            errors.append(
                f"{path}:{idx}: pseudocode phrasing in comment "
                f"({match.group(0)!r}); rewrite as an abstract SUBGOAL/INVARIANT"
            )

        stripped = line.strip()
        if stripped.startswith("if TYPE_CHECKING"):
            continue

        if INDENTED_CONTROL_FLOW_RE.match(entry.code):
            errors.append(
                f"{path}:{idx}: indented control-flow statement detected "
                f"({stripped[:60]!r}); remove implementation code from scaffold"
            )

    if not has_stub:
        errors.append(
            f"{path}: no unimplemented stub marker found "
            "(expected NotImplementedError, TODO, todo!(), unimplemented!(), panic(), "
            "or throw new Error)"
        )
    if not has_subgoal:
        warnings.append(
            f"{path}: no SUBGOAL: marker found; label what each function body must achieve"
        )

    return errors, warnings


def bracket_balance(code: str) -> int:
    return sum(map(code.count, "([")) - sum(map(code.count, ")]"))


def owned_prose(
    entries: list[Line],
    lines: list[str],
    decl: int,
    framework: Framework,
    next_decl: int,
    floor: int,
) -> tuple[list[str], int]:
    """Return the comment lines that the test at `decl` owns, and the next floor.

    A test owns the comments directly above it and its annotations, the
    comments inside its declaration, and the comment block that opens its
    body. `floor` is the first line that the previous test does not own, so
    no line belongs to two tests.
    """
    above: list[str] = []
    depth = 0
    for idx in range(decl - 1, floor - 1, -1):
        entry = entries[idx]
        if entry.kind is Kind.CODE:
            depth -= bracket_balance(entry.code)
            if depth == 0 and not ANNOTATION_RE.match(lines[idx]):
                break
        elif depth == 0:
            if entry.kind is Kind.OTHER:
                break
            above.append(entry.comment)

    inside: list[str] = []
    depth = 0
    for idx in range(decl, next_decl):
        entry = entries[idx]
        if entry.kind is Kind.PROSE:
            inside.append(entry.comment)
            continue
        depth += bracket_balance(entry.code)
        if entry.kind is Kind.OTHER or depth < framework.depth:
            break
        if depth == framework.depth and framework.body_open.search(entry.code.rstrip()):
            end = idx + 1
            while end < next_decl and entries[end].kind is Kind.OTHER:
                end += 1
            while end < next_decl and entries[end].kind is Kind.PROSE:
                inside.append(entries[end].comment)
                end += 1
            return above + inside, end

    return above, decl + 1


def check_test(path: Path) -> tuple[list[str], list[str]]:
    lines = read_lines(path)
    entries = classify(lines)
    errors: list[str] = []
    warnings: list[str] = []

    tests = [
        (idx, framework)
        for idx, line in enumerate(lines)
        if entries[idx].kind is Kind.CODE
        for framework in FRAMEWORKS
        if framework.declaration.match(line)
    ]
    next_decls = [idx for idx, _ in tests[1:]] + [len(lines)]
    floor = 0
    for (decl, framework), next_decl in zip(tests, next_decls):
        prose, floor = owned_prose(entries, lines, decl, framework, next_decl, floor)
        claims = (CLAIM_RE.search(line) for line in prose)
        claim_text = next(
            (match.group(1).strip(CLAIM_TRAILER) for match in claims if match), None
        )

        line_no = decl + 1
        if claim_text is None:
            errors.append(
                f"{path}:{line_no}: test has no 'Claim:' comment; "
                "put one directly above the test or first in its body"
            )
        elif (
            VAGUE_CLAIM_RE.match(claim_text)
            or VAGUE_PHRASE_RE.search(claim_text)
            or len(claim_text.split()) < 4
        ):
            errors.append(
                f"{path}:{line_no}: 'Claim:' is too vague ({claim_text!r}); "
                "state the specific condition and invariant"
            )

    if not tests:
        checked = ", ".join(framework.name for framework in FRAMEWORKS)
        warnings.append(
            f"{path}: no recognized test declarations found (checked {checked})"
        )

    return errors, warnings


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        description="Validate hand-written-mode scaffold files and claim-based test stubs."
    )
    parser.add_argument(
        "--mode",
        choices=("impl", "test"),
        required=True,
        help="Validation mode: 'impl' for source scaffolds, 'test' for test scaffolds.",
    )
    parser.add_argument("files", nargs="+", type=Path, help="Files to validate.")
    args = parser.parse_args(argv)

    all_errors: list[str] = []
    all_warnings: list[str] = []

    checker = check_impl if args.mode == "impl" else check_test
    for file_path in args.files:
        errs, warns = checker(file_path)
        all_errors.extend(errs)
        all_warnings.extend(warns)

    for warning in all_warnings:
        print(f"WARN:  {warning}")
    for error in all_errors:
        print(f"ERROR: {error}", file=sys.stderr)

    if all_errors:
        print(
            f"\nFAILED: {len(all_errors)} violation(s), {len(all_warnings)} warning(s).",
            file=sys.stderr,
        )
        return 1

    print(
        f"OK: {len(args.files)} file(s) passed --mode {args.mode} "
        f"({len(all_warnings)} warning(s))."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
