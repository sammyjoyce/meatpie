from __future__ import annotations

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SKILL = ROOT / "SKILL.md"
PLAYBOOKS = sorted((ROOT / "playbooks").glob("*.md"))
BUNDLED_PATH_RE = re.compile(r"`((?:playbooks|references|scripts)/[\w.-]+)`")
PLAYBOOK_ENTRY_RE = re.compile(r"^- \*\*([\w ]+)\.\*\*", re.MULTILINE)


def bundled_paths(markdown: Path) -> set[str]:
    return set(BUNDLED_PATH_RE.findall(markdown.read_text(encoding="utf-8")))


class SkillLayoutTest(unittest.TestCase):
    def test_every_path_that_the_skill_or_a_playbook_names_exists(self) -> None:
        for markdown in [SKILL, *PLAYBOOKS]:
            for path in sorted(bundled_paths(markdown)):
                with self.subTest(markdown=markdown.name, path=path):
                    self.assertTrue((ROOT / path).is_file())

    def test_skill_lists_exactly_the_playbook_files(self) -> None:
        entries = SKILL.read_text(encoding="utf-8").split("\n## Playbooks\n")[1]
        titles = PLAYBOOK_ENTRY_RE.findall(entries)
        self.assertEqual(
            sorted(path.stem for path in PLAYBOOKS),
            sorted(title.lower().replace(" ", "-") for title in titles),
        )

    def test_skill_names_every_reference_and_script(self) -> None:
        shipped = {
            path.relative_to(ROOT).as_posix()
            for folder in ("references", "scripts")
            for path in (ROOT / folder).iterdir()
            if path.is_file()
        }
        named = {path for path in bundled_paths(SKILL) if not path.startswith("playbooks/")}
        self.assertEqual(shipped, named)


if __name__ == "__main__":
    unittest.main()
