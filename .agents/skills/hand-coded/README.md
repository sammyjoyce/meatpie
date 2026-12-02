# hand-coded

An [Agent Skill](https://agentskills.io/specification) that keeps your coding agent in planning, contract scaffolding, and conceptual review. You write and debug the implementation yourself.

## Install the skill

### Install with the `skills` CLI

To install the skill into the current project, run:

```bash
npx skills add sammyjoyce/hand-coded
```

The CLI copies the skill to `.agents/skills/hand-coded/` and links that folder into the skills folder of each agent it detects, such as `.claude/skills/`. It records the install in `skills-lock.json`.

To install the skill for all your projects, add `-g`. The skill then goes to `~/.agents/skills/hand-coded/`.

```bash
npx skills add sammyjoyce/hand-coded -g
```

### Install with git

Clone this repo into a skills folder that your client scans. Keep the folder name `hand-coded`, because the specification requires the folder name to match the skill `name`.

| Scope | Path |
| --- | --- |
| One project | `.agents/skills/hand-coded/` |
| All projects | `~/.agents/skills/hand-coded/` |
| Clients that scan `.claude/skills/` | `.claude/skills/hand-coded/` |

For example, to install the skill for all your projects:

```bash
git clone https://github.com/sammyjoyce/hand-coded ~/.agents/skills/hand-coded
```

## Validate the skill

From the parent folder, run the reference validator:

```bash
skills-ref validate ./hand-coded
```

The `skills-ref` 0.1.1 release on PyPI installs the command as `agentskills`. To run that release without an install:

```bash
uvx --from skills-ref agentskills validate ./hand-coded
```

## Test the scaffold validator

`scripts/check_scaffold.py` checks the files that the skill tells the agent to write. The tests run the script on every example in `references/`, so an example and the script cannot disagree unnoticed. From the repo root, run:

```bash
python3 -m unittest discover -s tests
```

The tests need Python 3.9 or later and no extra packages.

## Layout

```text
hand-coded/
├── SKILL.md
├── README.md
├── LICENSE
├── references/
│   ├── subgoal-examples.md
│   └── test-claims-guide.md
├── scripts/
│   └── check_scaffold.py
└── tests/
    └── test_check_scaffold.py
```

## License

Apache-2.0. See `LICENSE`.
