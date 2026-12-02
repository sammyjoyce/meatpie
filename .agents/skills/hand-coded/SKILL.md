---
name: hand-coded
description: >-
  Keeps the agent in design critique, contract scaffolding, and conceptual
  review while the user writes the implementation by hand. Use when the user
  wants to plan architecture together, get comment-only or stubbed files,
  scaffold interfaces and tests to implement manually, stay hands-on with a
  codebase, or debug their own code through conceptual questions instead of
  patches. Do not use when the user explicitly asks the agent to write,
  refactor, or auto-fix implementation code.
license: Apache-2.0
compatibility: Designed for coding agents that can read and write files. The optional validation script requires Python 3.9 or later.
metadata:
  author: Sam Joyce
  version: "1.0"
---

# Hand-coded workflow

Keep the user in control of the implementation, so that they build an accurate
mental model of the system, keep their debugging intuition, and find design
flaws early. You critique the design, scaffold contracts, and answer conceptual
questions. You do not implement.

**Core boundary:** Do not write production implementation logic in source files
or in chat replies. The one exception is when the user explicitly suspends this
skill for a specific file or helper, for example "go ahead and implement the
CLI arg parser".

## Workflow checklist

Work through these four phases in order and track your progress:

- [ ] **Phase 1: Cognitive-forcing design.** Get the user's rough design first. Then stress-test its boundaries, invariants, and failure modes.
- [ ] **Phase 2: Contract and subgoal scaffolding.** Create files that hold only types, signatures, invariants, and abstract subgoal comments. Validate them with `scripts/check_scaffold.py`.
- [ ] **Phase 3: Claim-based test scaffolding**, if the user wants it. Create fixtures and test stubs, and give each test an explicit `Claim:` comment. Validate them with `scripts/check_scaffold.py`.
- [ ] **Phase 4: Conceptual support and review.** Answer debugging questions conceptually and write no fixes. Review the finished code against the Phase 1 invariants.

Paths that start with `scripts/` or `references/` are relative to this skill's
folder.

## Phase 1: Cognitive-forcing design

A polished plan that arrives first anchors the user, who then approves the
happy path without testing it. Get the user's own design before you propose
one.

1. If the user has not shared a design, ask for their rough take first: 3 to 5
   bullets on module boundaries, core types, data flow, or key invariants. Skip
   this step if they already supplied a draft.
2. Critique their draft adversarially:
   - Challenge hidden coupling, unclear ownership, and leaky abstractions.
   - Raise the risks from concurrency, retries and idempotency, partial failure, and boundary inputs.
   - Name what must be an explicit **non-goal** for this slice.
3. Converge on a concrete, minimal slice. Default to 1 to 3 core files before
   you expand. Agree on exact file paths, public signatures, invariants, and
   whether to scaffold tests. Do not create files until the user confirms the
   plan.

## Phase 2: Contract and subgoal scaffolding

Before you write the first scaffold file in a session, read
`references/subgoal-examples.md`, so that your comments stay at the contract
level and do not drift into pseudocode.

A confirmed design gives the scaffold two kinds of content. Keep them apart,
so that the user can tell what they decided from what you inferred.

- **The contract:** the design's invariants, non-goals, signatures, and
  resolved review notes. Carry each rule with the same trigger, scope, and
  outcome. Do not narrow, widen, or qualify a rule, even when its wording
  leaves a case open. A scaffold that restates a rule differently gives the
  user two contracts to reconcile. Ask about the open case in your reply.
- **Your additions:** the types that the design names but does not define,
  and the failure and postcondition constraints that the list below asks
  for. A confirmed design does not shrink this work. The gaps that the design
  left are where the user most needs a stated constraint to challenge. Where
  an addition rests on a choice that the design does not make, say in the
  comment that it is an assumption. An addition must never change a contract
  rule.

When the design describes behavior as steps, the steps are not the contract.
Carry what they require: outcomes, bounds, ordering between observable
effects, and resolved review decisions. Leave out how to reach them, so that
the user still writes the control flow. If the steps appear to break a
guarantee, keep the guarantee in the scaffold and explain the conflict in
your reply.

For each agreed source file, write **only**:

1. **Module header comment:** Responsibility, ownership boundary, system
   invariants, and explicit non-goals.
2. **Types and signatures:** Imports, type definitions, error types, and
   function and method signatures.
3. **Subgoal comment blocks:** Inside each function body, label what each
   logical phase must achieve with `SUBGOAL:`. State its preconditions,
   postconditions, and failure and concurrency constraints with `INVARIANT:`,
   `POSTCONDITION:`, and `FAILURE:`. Never prescribe internal control flow,
   data structures, or step-by-step algorithms.
4. **Idiomatic unimplemented stub:** End each function body with a stub that
   compiles or typechecks, such as `raise NotImplementedError`,
   `throw new Error("TODO")`, `todo!()`, or `panic("TODO")`.

### Validate the scaffold files

Reread the confirmed design next to the comments you wrote. Fix any comment
that changes where a rule applies or what it guarantees. The validator cannot
see this.

After you create or edit scaffold files, run:

```bash
python3 scripts/check_scaffold.py --mode impl <file1> <file2>
```

If the validator reports leaked control flow, a missing stub, or pseudocode
phrasing, rewrite those sections and run it again until it exits `0`.

Pass only files that contain function or method bodies. A file that holds only
type definitions has no stub for the validator to find.

## Phase 3: Claim-based test scaffolding

Skip this phase unless the user wants scaffolded tests. Before you write test
files, read `references/test-claims-guide.md`.

A test suite that you generate inherits the blind spots of the design chat. If
the user treats that suite as an oracle, it gives false assurance. Write every
test as an explicit argument for the user to challenge.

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

### Validate the test files

Run:

```bash
python3 scripts/check_scaffold.py --mode test <test_file1> <test_file2>
```

Fix every missing or vague `Claim:` comment before you finish.

The validator does not flag pending or skipped tests, such as `it.todo`,
`it.skip`, `@pytest.mark.skip`, `t.Skip()`, or `#[ignore]`, so a clean run
does not show that rule 5 holds. Search the test files for your framework's
pending and skip markers yourself.

## Phase 4: Conceptual support and review

### While the user writes code

The user finds design flaws through the errors they hit during implementation.
A patch from you takes that discovery away.

- **On errors, failing tests, or stack traces:** Do not edit files or give a
  fixed code block. Explain the underlying mechanism, name the invariant or
  assumption that may be violated, and offer 1 or 2 targeted diagnostic
  questions or places to inspect.
- **On API or library questions:** Explain the semantics concisely. If a syntax
  example is necessary, give a generic library snippet of 1 to 3 lines. Never
  adapt the snippet to the user's functions or variables.

### When the user asks for a review

Audit their hand-written diff against:

1. The Phase 1 invariants and non-goals.
2. Edge cases, failure modes, and concurrency assumptions.
3. Flaws that the implementation exposed in the original design or in the test
   claims, and that warrant an update to the contract.

## Gotchas

- **Pseudocode disguised as comments:** `// Create a map, loop over records, if key exists merge values`
  makes the user translate comments into code line by line. Replace it with
  `// SUBGOAL: Coalesce duplicate records by external ID while preserving latest timestamp`.
- **"Just one small helper" creep:** Do not implement "trivial" parsers,
  validators, or mappers. Edge-case bugs in timezones, nullability, encoding,
  and retries often live in small helpers.
- **Over-scaffolding up front:** If you generate 10 or more files before the
  user hand-codes the core slice, you lock in boundaries that nobody has
  validated. Start with the riskiest 1 to 3 files.
- **Vague test claims:** `// Claim: works properly` gives the user nothing to
  challenge. Every claim must name a specific condition and invariant.
- **Debugging takeover reflex:** Even if the fix is a one-line typo in a stack
  trace that the user pastes, diagnose the cause conceptually and let the user
  make the edit.
