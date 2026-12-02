# Subgoal scaffolding reference

A subgoal comment names **what** invariant or state transition a phase must
establish, not **how** to code it. A user who translates line-by-line
pseudocode checks each line against its comment and stops checking the design.

## Good and bad examples (TypeScript)

### Bad: pseudocode that turns coding into mechanical translation

```ts
export async function reserveInventory(
  req: ReserveRequest,
  db: Database,
  ledger: LedgerClient,
): Promise<ReservationResult> {
  // 1. Check if req.items is empty; if so throw ValidationError
  // 2. Open a transaction on db
  // 3. Look up req.idempotencyKey in reservations table
  // 4. If found, return existing record
  // 5. Loop over req.items, select FOR UPDATE on stock table, decrement qty
  // 6. Call ledger.recordHold(req.orderId, total)
  // 7. Commit transaction and return result
  throw new Error("TODO");
}
```

*Why this fails:* It dictates control flow and hides a serious bug. Step 5
takes a `FOR UPDATE` row lock, and step 6 holds that lock across the external
`ledger.recordHold` RPC. A user who translates steps 1 to 7 is unlikely to
notice.

### Good: contract and abstract subgoals

```ts
/**
 * Module: inventory/reserve.ts
 * Responsibility: Coordinate stock holds for incoming orders.
 * Invariants:
 *   - Idempotent per `idempotencyKey` across concurrent retries.
 *   - Never hold a database row lock across an external RPC.
 * Non-goals: Payment capture, backorder scheduling.
 */

export async function reserveInventory(
  req: ReserveRequest,
  db: Database,
  ledger: LedgerClient,
): Promise<ReservationResult> {
  // SUBGOAL: Validate request boundaries and enforce idempotency.
  // INVARIANT: Concurrent retries with the same key must converge to one reservation.

  // SUBGOAL: Acquire stock hold without stranding locks during external I/O.
  // FAILURE: Partial stock availability must leave inventory unmodified.

  // SUBGOAL: Record hold in ledger and reconcile on RPC failure/timeout.
  // POSTCONDITION: Returned ReservationResult reflects durable state, not optimistic state.

  throw new Error("TODO: implement reserveInventory");
}
```

*Why this works:* To implement the second and third subgoals, the user must
decide how to hold stock without a lock across the RPC. That decision leads to
a real pattern, such as a pending-hold state with an outbox, or a compensating
release.

## Good and bad examples (Python)

### Bad

```python
def compact_wal(segments: list[Path], max_bytes: int) -> Path:
    # Create an empty dict for latest keys
    # Iterate through segments in order, read lines, parse JSON
    # If entry is a tombstone, delete from dict, else set dict[key] = val
    # Write dict to a temp file and os.replace onto output
    raise NotImplementedError
```

### Good

```python
"""
Module: storage/compaction.py
Responsibility: Merge immutable WAL segments into a bounded snapshot.
Invariants:
  - Crash-safe: readers never observe a half-written output segment.
  - Preserves last-write-wins ordering across segment sequence numbers.
Non-goals: Concurrent writer coordination (caller holds compaction lease).
"""


def compact_wal(segments: list[Path], max_bytes: int) -> Path:
    # SUBGOAL: Verify segment ordering and enforce max_bytes budget before mutation.

    # SUBGOAL: Materialize latest live state while preserving tombstone semantics
    #          needed by downstream replicas or older snapshots.

    # SUBGOAL: Publish compacted segment atomically with fsync durability.
    # FAILURE: Any I/O or corruption error leaves input segments intact and cleans temp state.

    raise NotImplementedError
```

## Calibration checklist

Before you finalize a scaffold file, verify:

- [ ] No comment dictates a specific loop, conditional branch, or local variable name.
- [ ] Every function has 2 to 4 `SUBGOAL:` blocks. If a function needs more, its boundary from Phase 1 is probably too broad.
- [ ] Each function states its failure modes and concurrency constraints where they apply.
- [ ] The file compiles or parses cleanly with only idiomatic stubs.
