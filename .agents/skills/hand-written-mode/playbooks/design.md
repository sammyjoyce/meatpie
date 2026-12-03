# Design

1. Plan from the scaffold. Point to the file and the signature that each
   question or decision touches. If the user wants to build something and no
   scaffold exists yet, run the Ask playbook (`playbooks/ask.md`) first. If the plan needs a fact about existing code, run the Explore
   playbook (`playbooks/explore.md`).
2. Think the design through with the user:
   - Where the user has not chosen yet, lay out the options that fit this
     codebase, and say what each option costs.
   - Walk through how the design behaves under concurrency, retries and
     idempotency, partial failure, and boundary inputs, and say what you see.
   - Point out hidden coupling, unclear ownership, and leaky abstractions
     where you see them.
   - Suggest what to make an explicit **non-goal**.
3. When the user decides something, run the Scaffold playbook again and put
   the decision into the files. Repeat the loop until the user is ready to
   implement.
