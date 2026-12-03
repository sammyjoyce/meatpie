# Test scaffold

Skip this playbook unless the user wants scaffolded tests. Before you write test
files, read `references/test-claims-guide.md`.

1. Build shared fixtures, builders, and test harnesses, so that setup takes the
   user little effort.
2. Give every test its own `Claim:` comment, directly above the test or first
   in its body. The claim names the exact condition and the invariant or risk
   that the test proves.
3. **Default to assertion stubs:** Wire up Arrange and Act. Leave the assertion
   as a `TODO` that describes what to verify, so that the user owns the oracle.
4. Write full assertions only if the user explicitly asks for them. In that
   case, add an `Assumptions to challenge` comment block at the top of the
   file, and list the edge cases that the assertions might miss.
5. Declare a test only when you can wire its Arrange and Act. A pending or
   skipped declaration, such as `it.todo`, has no claim to disprove and no
   call to run, so it reads as coverage that does not exist. If the fixtures
   cannot exercise a case, name the case in a comment or in your reply.

## Validate the test files

Run:

```bash
python3 scripts/check_scaffold.py --mode test <test_file1> <test_file2>
```

Fix every missing or vague `Claim:` comment before you finish.

The validator does not flag pending or skipped tests, such as `it.todo`,
`it.skip`, `@pytest.mark.skip`, `t.Skip()`, or `#[ignore]`, so a clean run
does not show that rule 5 holds. Search the test files for your framework's
pending and skip markers yourself.

## Gotchas

- **Vague test claims:** `// Claim: works properly` gives the user nothing to
  challenge. Every claim must name a specific condition and invariant.
