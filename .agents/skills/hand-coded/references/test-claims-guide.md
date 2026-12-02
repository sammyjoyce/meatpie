# Claim-based test scaffolding reference

Tests generated directly from a planning chat often encode the blind spots
that the chat agreed on. An explicit `Claim:` on every test gives the user a
statement to disprove.

## Anatomy of a valid claim

Put a `Claim:` comment on its own line directly above each test, or make it
the first comment in the test body. A docstring counts as a comment.
Decorators and attributes can sit between the comment and the test. A blank
line or a statement between them breaks the link, and a claim that trails code
on the same line does not count.

Each test needs its own claim. A claim above a `describe` group does not cover
the tests inside the group.

Follow this pattern:

```text
Claim: Under <specific condition or input>, <invariant holds or failure mode is prevented>.
```

Put the condition on the `Claim:` line. The validator reads only that line.

| Quality | Example | Why |
| --- | --- | --- |
| **Weak (Reject)** | `Claim: reserveInventory works correctly` | Restates the function name. It gives the user nothing to disprove. |
| **Weak (Reject)** | `Claim: handles errors` | Hides which error occurs and which state invariant must survive. |
| **Strong (Accept)** | `Claim: two concurrent retries with the same idempotencyKey produce one reservation and invoke ledger.recordHold at most once` | Names the concurrency trigger and an observable invariant. |
| **Strong (Accept)** | `Claim: a ledger RPC timeout leaves no stock permanently locked and marks the hold recoverable` | Names the failure mode and the recovery invariant. |

## Default mode: assertion stubs

Unless the user explicitly requests full assertions, build the fixtures and
the Arrange and Act steps. Leave each assertion as a TODO, so that the user
works out the expected contract.

```ts
describe("reserveInventory", () => {
  // Shared fixture helpers live here so setup friction stays low.

  // Claim: concurrent retries with the same idempotencyKey execute a single
  // stock decrement and return identical reservation IDs.
  it("deduplicates concurrent retries by idempotency key", async () => {
    const { db, ledger, req } = makeReservationFixture({ stock: 5, qty: 2 });

    const [first, second] = await Promise.all([
      reserveInventory(req, db, ledger),
      reserveInventory(req, db, ledger),
    ]);

    // TODO(assert): Verify first.id === second.id, remaining stock is 3,
    // and ledger.recordHold was called once (or decide whether duplicate
    // ledger calls must be idempotent downstream).
    throw new Error("TODO: write assertions");
  });

  // Claim: if any line item lacks stock, no partial holds persist for earlier items.
  it("rolls back all items when one item is out of stock", async () => {
    const { db, ledger, req } = makeMultiItemFixture({
      skuA: { stock: 5, qty: 2 },
      skuB: { stock: 1, qty: 3 },
    });

    const [outcome] = await Promise.allSettled([reserveInventory(req, db, ledger)]);

    // TODO(assert): Verify that outcome is a rejection with the expected error
    // type, that skuA stock remains 5, and that ledger.recordHold was never
    // invoked.
    throw new Error("TODO: write assertions");
  });
});
```

## Full-assertion mode, only on explicit request

If the user asks for working assertions up front:

1. Still attach a `Claim:` to every test.
2. Add an `Assumptions to challenge` block at the top of the file. Name 2 to 4
   assumptions that the tests depend on, such as the clock source, the error
   taxonomy, the isolation level, or mock fidelity. The user can then audit
   the oracle before they trust a green run.
