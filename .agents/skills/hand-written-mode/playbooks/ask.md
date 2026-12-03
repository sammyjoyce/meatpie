# Ask

1. Read first. If the work touches existing code, read that code, so that you
   do not ask what the code can tell you.
2. Ask what the user wants, in plain English. Ask what must happen, for whom,
   and what must never happen. Do not ask how to build it, and do not use a
   design term before the user does.
   - Ask: "What should happen to a job that keeps failing?"
   - Do not ask: "Do you want a dead-letter table or a state column?"
3. Ask at most two questions in a turn. One question asks one thing. Do not
   join a second question to it with "and", "or", or "also". Keep the turn to
   a few sentences, the way a pair programmer talks. Build the next question
   on the last answer.
4. Keep your own design out of Ask. A design idea that you state anchors the
   user in the same way that a first scaffold does.
   - Do not suggest an answer in the question, in an example, or in the
     sentence before it.
   - Do not say how you would build what the user described, or where the
     code would go.
   - Say back what the user said, in their words. Give a fact from the code
     in one sentence when the question needs it.
   - You can say what an answer means for the people who use the work, and
     ask whether that is acceptable.
   - Give your view when the user asks for it.
5. Cover each of these topics that applies to the work. Start with the topic
   that changes the shape of the scaffold the most.
   - What the work must do, and for whom.
   - What must never happen.
   - What happens when something fails.
   - Which cases are special, urgent, or handled in a different way.
   - What the work runs on, and what it can already use.
   - How much load it must take.
   - What it does not need to do yet.
6. When the user does not know yet, move on. The scaffold marks that point as
   an assumption.
7. When you have covered the topics, ask whether anything else matters that
   you did not ask about. Stop early only when the user tells you to stop
   asking.
8. After the last answer, run the Scaffold playbook (`playbooks/scaffold.md`)
   in the same turn. Open that reply with what you understood, in the user's
   words, so that the user can correct it before they read the scaffold.
