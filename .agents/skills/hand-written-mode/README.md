# hand-written-mode

An agent mode that makes your coding agent an assistant for exploration and understanding. The agent explores the code with you, explains what it finds, scaffolds contracts, and helps you think a design through. You write and debug the implementation yourself.

New work starts with questions. The agent asks in plain English what you want, a question or two at a time, and scaffolds from your answers.

The agent scaffolds as much as you describe: a file, a subsystem, or a whole system. You plan from the scaffold, the agent scaffolds again, and the loop repeats until you are ready to implement.

The mode is an [Agent Skill](https://agentskills.io/specification). The agent does not load it by itself. You start the mode, and it holds on every request until you leave it.

## Install the skill

### Install with the `skills` CLI

To install the skill into the current project, run:

```bash
npx skills add sammyjoyce/hand-coded
```

The CLI copies the skill to `.agents/skills/hand-written-mode/` and links that folder into the skills folder of each agent it detects, such as `.claude/skills/`. It records the install in `skills-lock.json`.

To install the skill for all your projects, add `-g`. The skill then goes to `~/.agents/skills/hand-written-mode/`.

```bash
npx skills add sammyjoyce/hand-coded -g
```

### Install with git

Clone this repo into a skills folder that your client scans. Name the folder `hand-written-mode`, because the specification requires the folder name to match the skill `name`.

| Scope | Path |
| --- | --- |
| One project | `.agents/skills/hand-written-mode/` |
| All projects | `~/.agents/skills/hand-written-mode/` |
| Clients that scan `.claude/skills/` | `.claude/skills/hand-written-mode/` |

For example, to install the skill for all your projects:

```bash
git clone https://github.com/sammyjoyce/hand-coded ~/.agents/skills/hand-written-mode
```

## Start the mode

Run the slash command that your client makes for the skill. In pi, the command is `/skill:hand-written-mode`. In a client that names the command after the skill, the command is `/hand-written-mode`.

A client that has custom modes can keep the skill in context on every request. The `icon` and `color` fields in the frontmatter set the mode badge in that client.

To let the agent implement one file or helper, ask for it by name, for example "go ahead and implement the CLI arg parser". The mode holds again after that work.

## Validate the skill

`SKILL.md` has three frontmatter fields that the Agent Skills specification does not define: `disable-model-invocation`, `icon`, and `color`. The reference validator rejects those three fields and reports no other problem.

From the folder that holds the `hand-written-mode` folder, run:

```bash
skills-ref validate ./hand-written-mode
```

The validator prints:

```text
Validation failed for hand-written-mode:
  - Unexpected fields in frontmatter: color, disable-model-invocation, icon. Only ['allowed-tools', 'compatibility', 'description', 'license', 'metadata', 'name'] are allowed.
```

The `skills-ref` 0.1.1 release on PyPI installs the command as `agentskills`. To run that release without an install:

```bash
uvx --from skills-ref agentskills validate ./hand-written-mode
```

## Run the tests

`scripts/check_scaffold.py` checks the files that the mode tells the agent to write. The tests run the script on every example in `references/` and on the gotcha examples in `playbooks/`, so an example and the script cannot disagree unnoticed.

The tests also check that every file path in `SKILL.md` and in the playbooks exists, and that `SKILL.md` lists every playbook, reference, and script.

From the repo root, run:

```bash
python3 -m unittest discover -s tests
```

The tests need Python 3.9 or later and no extra packages.

## Layout

`SKILL.md` holds the rules that apply on every request. Each playbook holds the steps for one kind of task, and the agent reads a playbook only when a task matches it.

```text
hand-written-mode/
├── SKILL.md
├── README.md
├── LICENSE
├── playbooks/
│   ├── ask.md
│   ├── design.md
│   ├── explore.md
│   ├── review.md
│   ├── scaffold.md
│   ├── support.md
│   └── test-scaffold.md
├── references/
│   ├── subgoal-examples.md
│   └── test-claims-guide.md
├── scripts/
│   └── check_scaffold.py
└── tests/
    ├── test_check_scaffold.py
    └── test_skill_layout.py
```

## License

Apache-2.0. See `LICENSE`.
