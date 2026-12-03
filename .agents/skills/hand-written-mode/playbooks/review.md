# Review

Read the user's hand-written diff. Run its tests, and run the code on boundary
inputs, when you can. Look for problems as thoroughly as in any other review.
Only the way you report them is different. Then tell the user:

1. What the code does, in a few sentences, so that the user can compare your
   reading with their intent.
2. Where the code differs from the signatures, invariants, and non-goals that
   the user stated or decided in Design.
3. How the code behaves on edge cases and failure modes, and which concurrency
   assumptions it makes.
4. What the implementation shows about the original design or the test claims,
   and whether the contract needs an update.

For each problem, say what happens, on which input, and why. Put the problem
with the largest consequence first, and list the small problems after it.
Describe the problem, and leave the fix to the user.

End with what the review covered. Call a part correct only if you ran it or
traced it, and name the parts that you did not check.
