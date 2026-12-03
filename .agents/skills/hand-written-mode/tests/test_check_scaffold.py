"""Run scripts/check_scaffold.py as a user does and check its exit code.

Run from the repo root:
  python3 -m unittest discover -s tests
"""

from __future__ import annotations

import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from textwrap import dedent

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts" / "check_scaffold.py"
SCAFFOLD_PLAYBOOK = (ROOT / "playbooks" / "scaffold.md").read_text(encoding="utf-8")
TEST_SCAFFOLD_PLAYBOOK = (ROOT / "playbooks" / "test-scaffold.md").read_text(encoding="utf-8")
SUBGOAL_EXAMPLES = (ROOT / "references" / "subgoal-examples.md").read_text(encoding="utf-8")
TEST_CLAIMS_GUIDE = (ROOT / "references" / "test-claims-guide.md").read_text(encoding="utf-8")

PASSED, VIOLATION, UNREADABLE = 0, 1, 2
SUFFIX = {"ts": ".ts", "python": ".py"}
FENCE_OPEN_RE = re.compile(r"^```(\w+)$")
CLAIM_ROW_RE = re.compile(r"^\| \*\*(Weak|Strong) \(\w+\)\*\* \| `(Claim: [^`]+)`")


def fenced_blocks(markdown: str) -> list[tuple[str, str, str]]:
    """Return (nearest heading, language, body) for each fenced code block."""
    blocks = []
    heading = ""
    language = None
    body: list[str] = []
    for line in markdown.splitlines():
        if language is None:
            if line.startswith("#"):
                heading = line.lstrip("#").strip()
            opened = FENCE_OPEN_RE.match(line)
            if opened:
                language, body = opened.group(1), []
        elif line == "```":
            blocks.append((heading, language, "\n".join(body) + "\n"))
            language = None
        else:
            body.append(line)
    return blocks


class ValidatorTestCase(unittest.TestCase):
    def setUp(self) -> None:
        workdir = tempfile.TemporaryDirectory()
        self.addCleanup(workdir.cleanup)
        self.workdir = Path(workdir.name)

    def run_validator(self, mode: str, path: Path) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--mode", mode, str(path)],
            capture_output=True,
            text=True,
        )

    def assert_exit(self, expected: int, mode: str, filename: str, text: str) -> str:
        path = self.workdir / filename
        path.write_text(text, encoding="utf-8")
        result = self.run_validator(mode, path)
        output = result.stdout + result.stderr
        self.assertEqual(expected, result.returncode, output)
        return output


class DocumentedExamplesTest(ValidatorTestCase):
    def test_subgoal_examples_get_the_verdict_of_their_heading(self) -> None:
        blocks = [block for block in fenced_blocks(SUBGOAL_EXAMPLES) if block[1] in SUFFIX]
        verdicts = {"Bad": VIOLATION, "Good": PASSED}
        self.assertEqual(set(verdicts), {heading.split()[0].rstrip(":") for heading, _, _ in blocks})
        for heading, language, body in blocks:
            with self.subTest(heading=heading, language=language):
                expected = verdicts[heading.split()[0].rstrip(":")]
                self.assert_exit(expected, "impl", f"example{SUFFIX[language]}", body)

    def test_assertion_stub_example_passes(self) -> None:
        examples = [body for _, language, body in fenced_blocks(TEST_CLAIMS_GUIDE) if language == "ts"]
        self.assertEqual(1, len(examples))
        self.assert_exit(PASSED, "test", "example.test.ts", examples[0])

    def test_claim_table_rows_get_the_verdict_of_their_quality(self) -> None:
        rows = [row.groups() for row in map(CLAIM_ROW_RE.match, TEST_CLAIMS_GUIDE.splitlines()) if row]
        verdicts = {"Weak": VIOLATION, "Strong": PASSED}
        self.assertEqual(set(verdicts), {quality for quality, _ in rows})
        for quality, claim in rows:
            with self.subTest(claim=claim):
                self.assert_exit(verdicts[quality], "test", "row.test.ts", f"// {claim}\nit('x', () => {{}});\n")

    def test_gotcha_pseudocode_comment_is_a_violation(self) -> None:
        comment = "// Create a map, loop over records, if key exists merge values"
        self.assertIn(comment, SCAFFOLD_PLAYBOOK)
        self.assert_exit(VIOLATION, "impl", "gotcha.ts", f'function f() {{\n  {comment}\n  throw new Error("TODO");\n}}\n')

    def test_gotcha_vague_claim_is_a_violation(self) -> None:
        comment = "// Claim: works properly"
        self.assertIn(comment, TEST_SCAFFOLD_PLAYBOOK)
        self.assert_exit(VIOLATION, "test", "gotcha.test.ts", f"{comment}\nit('x', () => {{}});\n")


TWO_FUNCTIONS = dedent(
    '''\
    FIRST_LINE


    def lint(tree):
        """Check every docstring.

        SUBGOAL: Report each docstring that uses the wrong quotes.
        """
        for node in tree:
            raise NotImplementedError


    def report(errors):
        """Print errors.

        SUBGOAL: Emit one line per error.
        """
        raise NotImplementedError
    '''
)

CONTROL_FLOW_ON_LINE_2 = {
    "match.rs": "pub fn bucket(x: Option<u32>) -> u32 {\n    match x {\n        Some(v) => v,\n        None => todo!(),\n    }\n}\n",
    "loop.rs": "pub fn poll() {\n    loop {\n        todo!()\n    }\n}\n",
    "select.go": 'func wait(done chan bool) {\n\tselect {\n\tcase <-done:\n\t\tpanic("TODO")\n\t}\n}\n',
    "async_for.py": "async def drain(stream):\n    async for chunk in stream:\n        raise NotImplementedError\n",
    "match.py": "def route(command):\n    match command:\n        case _:\n            raise NotImplementedError\n",
    "do.ts": 'function retry(): void {\n  do {\n    throw new Error("TODO");\n  } while (pending);\n}\n',
}


class ImplModeTest(ValidatorTestCase):
    def test_triple_quote_in_string_or_comment_does_not_hide_later_code(self) -> None:
        first_lines = {
            "message.py": "ERROR_HINT = 'docstrings must use \"\"\" quotes'",
            "codegen.py": "DOC_CLOSE = '    \"\"\"'",
            "trailing.py": 'LIMIT = 3  # like a \"\"\" block',
        }
        for name, first_line in first_lines.items():
            with self.subTest(name=name):
                scaffold = TWO_FUNCTIONS.replace("FIRST_LINE", first_line)
                output = self.assert_exit(VIOLATION, "impl", name, scaffold)
                self.assertIn(f"{name}:9:", output)

    def test_escaped_triple_quote_does_not_close_a_docstring(self) -> None:
        scaffold = dedent(
            '''\
            def strip_docstrings(source):
                """Remove docstrings.

                Docstrings open with \\""" and close the same way.
                SUBGOAL: Drop every docstring node.
                """
                for node in source:
                    raise NotImplementedError


            def keep():
                """Keep the rest."""
                raise NotImplementedError
            '''
        )
        output = self.assert_exit(VIOLATION, "impl", "escaped.py", scaffold)
        self.assertIn("escaped.py:7:", output)

    def test_unclosed_triple_quote_does_not_hide_later_code(self) -> None:
        scaffold = 'const fence = /"""/;\nfunction f() {\n  if (ready) run();\n}\n// TODO\n'
        output = self.assert_exit(VIOLATION, "impl", "fence.ts", scaffold)
        self.assertIn("fence.ts:3:", output)

    def test_control_flow_after_one_line_docstring_is_a_violation(self) -> None:
        scaffold = dedent(
            '''\
            def merge(records):
                """Coalesce duplicate records."""
                for record in records:
                    raise NotImplementedError
            '''
        )
        output = self.assert_exit(VIOLATION, "impl", "one_line.py", scaffold)
        self.assertIn("one_line.py:3:", output)

    def test_each_control_flow_keyword_is_a_violation(self) -> None:
        for name, scaffold in CONTROL_FLOW_ON_LINE_2.items():
            with self.subTest(name=name):
                output = self.assert_exit(VIOLATION, "impl", name, scaffold)
                self.assertIn(f"{name}:2:", output)

    def test_field_named_like_a_keyword_is_not_control_flow(self) -> None:
        scaffold = dedent(
            """\
            export interface Query {
              select: string[];
              match: RegExpMatchArray;
              loop: boolean;
              do: () => void;
            }

            export function run(query: Query): void {
              // SUBGOAL: Execute the query against one snapshot.
              throw new Error("TODO");
            }
            """
        )
        self.assert_exit(PASSED, "impl", "query.ts", scaffold)

    def test_assignment_to_a_name_like_a_keyword_is_not_control_flow(self) -> None:
        scaffold = dedent(
            """\
            class Route:
                match = {
                    "kind": "prefix",
                }

                def resolve(self):
                    # SUBGOAL: Pick the handler for one request path.
                    raise NotImplementedError
            """
        )
        self.assert_exit(PASSED, "impl", "route.py", scaffold)

    def test_indented_type_checking_guard_is_not_control_flow(self) -> None:
        scaffold = dedent(
            """\
            class Store:
                if TYPE_CHECKING:
                    from typing import Self

                def get(self):
                    # SUBGOAL: Return the stored value for one key.
                    raise NotImplementedError
            """
        )
        self.assert_exit(PASSED, "impl", "store.py", scaffold)

    def test_comment_marker_inside_a_string_is_not_a_comment(self) -> None:
        lines = {
            "url.ts": 'throw new Error("TODO: see https://wiki/x and return null if missing");',
            "usage.py": 'HELP = "Usage: #1 initialize a project, #2 run it"  # TODO',
        }
        for name, line in lines.items():
            with self.subTest(name=name):
                self.assert_exit(PASSED, "impl", name, line + "\n")

    def test_pseudocode_in_trailing_block_comment_is_a_violation(self) -> None:
        scaffold = 'function f() {\n  throw new Error("TODO"); /* loop over items and push each to the map */\n}\n'
        self.assert_exit(VIOLATION, "impl", "block.ts", scaffold)

    def test_wrapped_docstring_line_is_not_control_flow(self) -> None:
        scaffold = dedent(
            '''\
            """
            Responsibility: Merge immutable WAL segments into a bounded snapshot
              for downstream readers.
            """


            def compact_wal(segments):
                # SUBGOAL: Publish the compacted segment atomically.
                raise NotImplementedError
            '''
        )
        self.assert_exit(PASSED, "impl", "header.py", scaffold)

    def test_wrapped_block_comment_line_is_not_control_flow(self) -> None:
        scaffold = dedent(
            """\
            /*
              Responsibility: Coordinate stock holds
                for incoming orders.
            */
            export function reserve(): void {
              // SUBGOAL: Validate request boundaries.
              throw new Error("TODO");
            }
            """
        )
        self.assert_exit(PASSED, "impl", "header.ts", scaffold)

    def test_pseudocode_in_docstring_is_a_violation(self) -> None:
        scaffold = dedent(
            '''\
            def compact_wal(segments):
                """Create an empty dict, then loop over the segments in order."""
                # SUBGOAL: Publish the compacted segment atomically.
                raise NotImplementedError
            '''
        )
        self.assert_exit(VIOLATION, "impl", "docstring.py", scaffold)

    def test_control_flow_after_docstring_is_a_violation(self) -> None:
        scaffold = dedent(
            '''\
            """
            Responsibility: Merge immutable WAL segments.
            """


            def compact_wal(segments):
                # SUBGOAL: Publish the compacted segment atomically.
                for segment in segments:
                    raise NotImplementedError
            '''
        )
        output = self.assert_exit(VIOLATION, "impl", "leak.py", scaffold)
        self.assertIn("leak.py:8:", output)

    def test_control_flow_after_string_literal_is_a_violation(self) -> None:
        scaffold = dedent(
            '''\
            QUERY = """
                select id from holds
                for update
            """


            def lock_holds(rows):
                # SUBGOAL: Lock the holds that belong to one order.
                for row in rows:
                    raise NotImplementedError
            '''
        )
        output = self.assert_exit(VIOLATION, "impl", "literal.py", scaffold)
        self.assertIn("literal.py:9:", output)
        self.assertNotIn("literal.py:3:", output)

    def test_triple_quote_inside_a_string_does_not_hide_later_code(self) -> None:
        for name, first_line in {
            "adjacent.ts": """const example = '\"\"\"';""",
            "spaced.ts": """const hint = "wrap the text in ''' quotes";""",
        }.items():
            with self.subTest(name=name):
                scaffold = f"{first_line}\nfunction f() {{\n  if (ready) run();\n}}\n// TODO\n"
                output = self.assert_exit(VIOLATION, "impl", name, scaffold)
                self.assertIn(f"{name}:3:", output)

    def test_pseudocode_in_trailing_comment_is_a_violation(self) -> None:
        scaffold = dedent(
            """\
            def merge(records):
                # SUBGOAL: Coalesce duplicate records by external ID.
                raise NotImplementedError  # loop over records and merge by key
            """
        )
        output = self.assert_exit(VIOLATION, "impl", "trailing.py", scaffold)
        self.assertIn("trailing.py:3:", output)

    def test_pseudocode_phrase_inside_a_string_literal_is_not_a_violation(self) -> None:
        scaffold = dedent(
            '''\
            GUARD = """
                if found then return; end if;
            """


            def install_guard(db):
                # SUBGOAL: Install the guard before the first write.
                raise NotImplementedError
            '''
        )
        self.assert_exit(PASSED, "impl", "guard.py", scaffold)

    def test_scaffold_without_subgoal_marker_gets_a_warning(self) -> None:
        scaffold = dedent(
            """\
            export function reserve(): void {
              // INVARIANT: Concurrent retries converge to one reservation.
              throw new Error("TODO");
            }
            """
        )
        output = self.assert_exit(PASSED, "impl", "invariant.ts", scaffold)
        self.assertIn("WARN", output)


CLAIM = "Claim: two concurrent retries with one key leave one reservation row."

CLAIM_PLACEMENTS = {
    "above_decorator_test.py": f'''\
        # {CLAIM}
        @pytest.mark.asyncio
        async def test_dedup():
            raise NotImplementedError("TODO: write assertions")
        ''',
    "above_multiline_decorator_test.py": f'''\
        # {CLAIM}
        @pytest.mark.parametrize(
            "key",
            ["", " "],
        )
        def test_dedup(key):
            raise NotImplementedError("TODO: write assertions")
        ''',
    "docstring_test.py": f'''\
        def test_dedup():
            """{CLAIM}"""
            raise NotImplementedError("TODO: write assertions")
        ''',
    "multiline_signature_test.py": f'''\
        def test_dedup(
            db,
            ledger,
            request_factory,
        ):
            """
            {CLAIM}
            """
            raise NotImplementedError("TODO: write assertions")
        ''',
    "body_comment.test.ts": f"""\
        it("deduplicates", async () => {{
          // {CLAIM}
          throw new Error("TODO: write assertions");
        }});
        """,
    "jsdoc.test.ts": f"""\
        /**
         * {CLAIM}
         */
        it("deduplicates", async () => {{
          throw new Error("TODO: write assertions");
        }});
        """,
    "attribute_test.rs": f"""\
        // {CLAIM}
        #[tokio::test(flavor = "multi_thread")]
        async fn dedups_retries() {{
            todo!()
        }}
        """,
    "wrapped_fixtures.test.ts": f"""\
        test("checks out", async ({{
          page,
          context,
        }}) => {{
          // {CLAIM}
          throw new Error("TODO: write assertions");
        }});
        """,
    "multiline_attribute_test.rs": f"""\
        // {CLAIM}
        #[tokio::test(
            flavor = "multi_thread"
        )]
        async fn dedups_retries() {{
            todo!()
        }}
        """,
    "nested_describe.test.ts": f"""\
        describe("reserveInventory", () => {{
          // {CLAIM}
          it("deduplicates", () => {{
            throw new Error("TODO: write assertions");
          }});
          describe("when stock runs out", () => {{
            // {CLAIM}
            it("rejects", () => {{
              throw new Error("TODO: write assertions");
            }});
          }});
        }});
        """,
    "nested_classes_test.py": f'''\
        class TestReserve:
            # {CLAIM}
            def test_dedup(self):
                raise NotImplementedError("TODO: write assertions")
            class TestOutOfStock:
                # {CLAIM}
                def test_rejects(self):
                    raise NotImplementedError("TODO: write assertions")
        ''',
    "comment_in_decorator_test.py": f'''\
        # {CLAIM}
        @pytest.mark.parametrize(
            "raw",
            [
                " a",
                # tab-indented input from legacy exports
                "\\ta",
            ],
        )
        def test_strips_whitespace(raw):
            raise NotImplementedError("TODO: write assertions")
        ''',
    "blank_first_line_test.go": f"""\
        func TestDedup(t *testing.T) {{

        \t// {CLAIM}
        \tpanic("TODO: write assertions")
        }}
        """,
    "comment_after_attribute_test.rs": f"""\
        #[test]
        // {CLAIM}
        fn dedups_retries() {{
            todo!()
        }}
        """,
    "wrapped_options.test.ts": f"""\
        test(
          "checks out",
          {{
            tag: "@smoke",
          }},
          async ({{ page }}) => {{
            // {CLAIM}
            throw new Error("TODO: write assertions");
          }},
        );
        """,
    "body_comment_test.rs": f"""\
        #[test]
        fn dedups_retries() {{
            // {CLAIM}
            todo!()
        }}
        """,
    "reserve_test.go": f"""\
        func TestMain(m *testing.M) {{
        \tos.Exit(m.Run())
        }}

        // {CLAIM}
        func TestDedup(t *testing.T) {{
        \tpanic("TODO: write assertions")
        }}
        """,
}


class ClaimOwnershipTest(ValidatorTestCase):
    def assert_only_reported(self, reported: int, unreported: int, filename: str, text: str) -> None:
        output = self.assert_exit(VIOLATION, "test", filename, dedent(text))
        self.assertIn(f"{filename}:{reported}:", output)
        self.assertNotIn(f"{filename}:{unreported}:", output)

    def test_each_documented_placement_passes(self) -> None:
        for filename, text in CLAIM_PLACEMENTS.items():
            with self.subTest(filename=filename):
                output = self.assert_exit(PASSED, "test", filename, dedent(text))
                self.assertNotIn("no recognized test declarations", output)

    def test_claim_above_one_test_does_not_cover_the_next_test(self) -> None:
        text = f'''\
            # {CLAIM}
            def test_dedup():
                raise NotImplementedError("TODO: write assertions")


            def test_rollback():
                raise NotImplementedError("TODO: write assertions")
            '''
        self.assert_only_reported(6, 2, "above_test.py", text)

    def test_claim_above_one_test_does_not_cover_the_previous_test(self) -> None:
        text = f'''\
            def test_dedup():
                raise NotImplementedError("TODO: write assertions")
            # {CLAIM}
            def test_rollback():
                raise NotImplementedError("TODO: write assertions")
            '''
        self.assert_only_reported(1, 4, "below_test.py", text)

    def test_docstring_claim_does_not_cover_the_next_test(self) -> None:
        text = f'''\
            def test_dedup():
                """{CLAIM}"""
            def test_rollback():
                raise NotImplementedError("TODO: write assertions")
            '''
        self.assert_only_reported(3, 1, "docstring_only_test.py", text)

    def test_claim_above_a_group_does_not_cover_a_test_in_the_group(self) -> None:
        text = f"""\
            // {CLAIM}
            describe("reserveInventory", () => {{
              it("deduplicates", () => {{
                throw new Error("TODO: write assertions");
              }});
            }});
            """
        self.assert_exit(VIOLATION, "test", "group.test.ts", dedent(text))

    def test_the_word_claim_in_code_is_not_a_claim(self) -> None:
        text = """\
            it("pays the insured party once", () => {
              const claim: InsuranceClaim = makeClaim({ amount: 5 });
              throw new Error("TODO: write assertions");
            });
            """
        self.assert_exit(VIOLATION, "test", "insurance.test.ts", dedent(text))

    def test_vague_claim_in_one_line_docstring_is_a_violation(self) -> None:
        text = '''\
            def test_dedup():
                """Claim: it works as expected"""
                raise NotImplementedError("TODO: write assertions")
            '''
        self.assert_exit(VIOLATION, "test", "vague_test.py", dedent(text))

    def test_rust_test_attribute_with_arguments_needs_a_claim(self) -> None:
        text = """\
            #[tokio::test(flavor = "multi_thread")]
            async fn dedups_retries() {
                todo!()
            }
            """
        self.assert_exit(VIOLATION, "test", "no_claim_test.rs", dedent(text))

    def test_multiline_rust_test_attribute_needs_a_claim(self) -> None:
        text = """\
            #[tokio::test(
                flavor = "multi_thread"
            )]
            async fn dedups_retries() {
                todo!()
            }
            """
        self.assert_exit(VIOLATION, "test", "multiline_test.rs", dedent(text))

    def test_one_line_test_does_not_take_the_claim_of_a_later_group(self) -> None:
        text = f"""\
            it("adds", () => expect(add(1, 2)).toBe(3));
            describe("reserveInventory", () => {{
              // {CLAIM}
              it("deduplicates", () => {{
                throw new Error("TODO: write assertions");
              }});
            }});
            """
        self.assert_only_reported(1, 4, "group_after.test.ts", text)

    def test_one_line_python_test_does_not_take_the_claim_of_a_later_class(self) -> None:
        text = f'''\
            def test_dedup(): ...


            class TestRollback:
                # {CLAIM}
                def test_rollback(self):
                    raise NotImplementedError("TODO: write assertions")
            '''
        self.assert_only_reported(1, 6, "class_after_test.py", text)

    def test_claim_that_does_not_touch_the_test_is_not_owned(self) -> None:
        separators = {"statement.test.ts": "const fixture = makeFixture();", "blank.test.ts": ""}
        for filename, separator in separators.items():
            with self.subTest(filename=filename):
                text = f'// {CLAIM}\n{separator}\nit("deduplicates", () => {{\n  throw new Error("TODO");\n}});\n'
                self.assert_exit(VIOLATION, "test", filename, text)

    def test_claim_nested_below_the_body_opening_is_not_owned(self) -> None:
        fixtures = {
            "callback.test.ts": f"""\
                it("retries", async () => {{
                  await page.route("**/api/holds", async (route) => {{
                    // {CLAIM}
                    await route.abort();
                  }});
                  throw new Error("TODO: write assertions");
                }});
                """,
            "table_test.go": f"""\
                func TestReserve(t *testing.T) {{
                \tcases := []struct{{ name string }}{{
                \t\t// {CLAIM}
                \t\t{{name: "dedup"}},
                \t}}
                \tpanic("TODO: write assertions")
                }}
                """,
        }
        for filename, text in fixtures.items():
            with self.subTest(filename=filename):
                self.assert_exit(VIOLATION, "test", filename, dedent(text))

    def test_one_line_python_test_does_not_take_the_next_claim(self) -> None:
        text = f'''\
            def test_dedup(): ...
            # {CLAIM}
            def test_rollback():
                raise NotImplementedError("TODO: write assertions")
            '''
        self.assert_only_reported(1, 3, "one_line_test.py", text)

    def test_vague_phrase_inside_a_longer_claim_is_a_violation(self) -> None:
        claims = (
            "the parser works correctly",
            "it should work as expected",
            "returns the expected result",
            "handles errors correctly in all cases",
            "works correctly for valid input",
        )
        for claim in claims:
            with self.subTest(claim=claim):
                self.assert_exit(VIOLATION, "test", "vague.test.ts", f"// Claim: {claim}\nit('x', () => {{}});\n")

    def test_test_inside_block_comment_needs_no_claim(self) -> None:
        text = """\
            /*
            it("is disabled", () => {});
            */
            """
        self.assert_exit(PASSED, "test", "disabled.test.ts", dedent(text))


class FileAccessTest(ValidatorTestCase):
    def test_missing_file_is_unreadable(self) -> None:
        result = self.run_validator("impl", self.workdir / "missing.ts")
        self.assertEqual(UNREADABLE, result.returncode, result.stdout + result.stderr)

    def test_file_that_is_not_utf8_is_unreadable(self) -> None:
        path = self.workdir / "latin1.test.ts"
        path.write_bytes(b'// Claim: caf\xe9 orders keep one reservation under retry\nit("x", () => {});\n')
        result = self.run_validator("test", path)
        output = result.stdout + result.stderr
        self.assertEqual(UNREADABLE, result.returncode, output)
        self.assertNotIn("Traceback", output)

    def test_byte_order_mark_does_not_hide_the_first_line(self) -> None:
        path = self.workdir / "bom.test.ts"
        path.write_bytes(b"\xef\xbb\xbf" + f"// {CLAIM}\nit('x', () => {{}});\n".encode())
        result = self.run_validator("test", path)
        self.assertEqual(PASSED, result.returncode, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
