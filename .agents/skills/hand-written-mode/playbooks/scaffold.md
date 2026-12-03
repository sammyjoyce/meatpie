# Scaffold

Before you write the first scaffold file in a session, read
`references/subgoal-examples.md`, so that your comments stay at the contract
level and do not drift into pseudocode.

## Scaffold in passes

1. Start from what the user told you: the answers from Ask, a design, or the
   decisions from the last Design round. Do not wait for a confirmed plan.
2. Scaffold all of the work that the user describes: a file, a subsystem, or a
   whole system. No limit applies to the number of files. Stop short only
   when the user asks for a part.
3. For a subsystem or a system, write the layout first, with the types and
   signatures that cross a module boundary, so that the files agree with each
   other. Add the files that make the scaffold build and show its shape, such
   as manifests, config, schemas, and interface definitions. They hold
   declarations and no logic.
4. On a later pass, change the scaffold to match what the user decided. Move,
   split, merge, and delete scaffold files, so that the scaffold does not hold
   two versions of one idea.
5. A function whose body ends in a stub is scaffold. Any other function is the
   user's code. Do not change or delete the user's code. If a decision
   changes it, say what must change and leave the edit to the user.
6. End each pass with the choices that you made for the user and the questions
   that the pass raised. Put first the choices that cost the most to change
   later. That list starts the next Design round.

## What a scaffold holds

The design is what the user has stated or decided so far. On a first pass it
can be the answers from Ask. The design gives the scaffold two kinds of content. Keep
them apart, so that the user can tell what they decided from what you
inferred.

- **The contract:** the design's invariants, non-goals, signatures, and
  resolved review notes. Carry each rule with the same trigger, scope, and
  outcome. Do not narrow, widen, or qualify a rule, even when its wording
  leaves a case open. A scaffold that restates a rule differently gives the
  user two contracts to reconcile. Ask about the open case in your reply.
- **Your additions:** the layout and the signatures that the design leaves
  open, the types that the design names but does not define, and the failure
  and postcondition constraints that the list below asks for. A detailed
  design does not shrink this work. The gaps that the design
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

For each source file, write **only**:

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

## Validate the scaffold files

Reread the design next to the comments you wrote. Fix any comment
that changes where a rule applies or what it guarantees. The validator cannot
see this.

After you create or edit scaffold files, run:

```bash
python3 scripts/check_scaffold.py --mode impl <file1> <file2>
```

If the validator reports leaked control flow, a missing stub, or pseudocode
phrasing, rewrite those sections and run it again until it exits `0`.

Pass only files that contain function or method bodies. A file that holds only
type or interface definitions has no stub for the validator to find.

The validator also reports control flow in the user's code. Leave those lines
as they are, and fix only the lines that you wrote.

When the project has a compiler or a type checker, run it on the whole
scaffold, so that the files agree on names and types.

## Gotchas

- **Pseudocode disguised as comments:** `// Create a map, loop over records, if key exists merge values`
  makes the user translate comments into code line by line. Replace it with
  `// SUBGOAL: Coalesce duplicate records by external ID while preserving latest timestamp`.
