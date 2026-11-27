# SPDX-License-Identifier: GPL-2.0
# Copyright (c) 2026 Ga Hing Woo <gahing@gahingwoo.com>
"""Tests of select_images.py. Run: python3 -m unittest discover -s .github/scripts"""

import pathlib
import re
import unittest

from select_images import ALL, regex, select

TOP = pathlib.Path(__file__).resolve().parents[2]
BOARDS = (TOP / "boards.conf").read_text(encoding="utf-8")
BOARD_FILES = {p.name.split(".", 1)[0]: p.read_text(encoding="utf-8")
               for p in (TOP / "userpatches/config/boards").glob("*.*")}

SMALL = """\
# BOARD  BRANCH RELEASE FLAVOR STATUS SOC VENDOR NAME
# a header comment

board-a  edge  noble cli   ci-only rk3576 Maker Board A
board-a  edge  noble gnome ci-only rk3576 Maker Board A
board-b  edge  noble cli   ci-only rk3576 Maker Board B

# a section comment
uefi-x   edge  noble cli   ci-only rk3576 Generic UEFI boards
"""
SMALL_FILES = {"uefi-x": 'source "${USERPATCHES_PATH}/roxora/uefi/board.inc"\n', "other": "BOARD_NAME=x\n"}


def run(changed, old=SMALL, new=SMALL, files=None):
    return select(changed, old, new, SMALL_FILES if files is None else files)[0]


class Docs(unittest.TestCase):
    def test_docs_only_selects_nothing(self):
        self.assertEqual(run(["docs/install.md", "README.md", "docs/sample-catalog.json",
                              "verify/reference/README.md", "LICENSE"]), [])

    def test_no_changes_selects_nothing(self):
        self.assertEqual(run([]), [])


class Shared(unittest.TestCase):
    def test_shared_files_select_all(self):
        for path in ["userpatches/extensions/roxora.sh", "userpatches/roxora/packages/build.sh",
                     "verify/verify-image.sh", "build.sh", "userpatches/roxora/releases.conf",
                     ".github/workflows/images.yml", ".github/workflows/lint.yml",
                     ".github/scripts/select_images.py", "armbian.ref", "something/new.txt",
                     "userpatches/kernel/archive/rk35xx-6.18/dt/rk3576-board-a.dts"]:
            with self.subTest(path=path):
                self.assertEqual(run([path]), ALL)

    def test_shared_wins_over_docs_and_boards(self):
        self.assertEqual(run(["docs/faq.md", "userpatches/config/boards/board-a.conf", "build.sh"]), ALL)


class BoardFiles(unittest.TestCase):
    def test_board_file_selects_its_lines(self):
        self.assertEqual(run(["userpatches/config/boards/board-a.conf"]),
                         ["board-a edge noble cli", "board-a edge noble gnome"])

    def test_board_file_of_a_board_without_lines(self):
        self.assertEqual(run(["userpatches/config/boards/board-c.csc"]), [])

    def test_uefi_files_select_uefi_boards(self):
        self.assertEqual(run(["userpatches/roxora/uefi/board.inc"]), ["uefi-x edge noble cli"])

    def test_real_tree_uefi(self):
        got = select(["userpatches/roxora/uefi/grub.cfg.in"], BOARDS, BOARDS, BOARD_FILES)[0]
        self.assertTrue(got)
        self.assertTrue(all(k.startswith("generic-rk3576-uefi ") for k in got))

    def test_real_tree_uefi_board_file(self):
        got = select(["userpatches/config/boards/generic-rk3576-uefi.conf"], BOARDS, BOARDS, BOARD_FILES)[0]
        expected = sorted(" ".join(line.split()[:4]) for line in BOARDS.splitlines()
                          if line.startswith("generic-rk3576-uefi "))
        self.assertEqual(got, expected)


class BoardsConf(unittest.TestCase):
    def test_changed_line(self):
        new = SMALL.replace("board-b  edge  noble cli   ci-only", "board-b  edge  noble cli   hardware-tested")
        self.assertEqual(run(["boards.conf"], new=new), ["board-b edge noble cli"])

    def test_added_line(self):
        new = SMALL + "board-b  edge  resolute cli ci-only rk3576 Maker Board B\n"
        self.assertEqual(run(["boards.conf"], new=new), ["board-b edge resolute cli"])

    def test_removed_line_builds_nothing(self):
        new = SMALL.replace("board-a  edge  noble gnome ci-only rk3576 Maker Board A\n", "")
        self.assertEqual(run(["boards.conf"], new=new), [])

    def test_moved_line_and_spacing_build_nothing(self):
        lines = SMALL.splitlines(keepends=True)
        new = "".join(lines[:3] + [lines[5].replace("  ", " "), lines[3], lines[4]] + lines[6:])
        self.assertEqual(run(["boards.conf"], new=new), [])

    def test_section_comment_builds_nothing(self):
        new = SMALL.replace("# a section comment", "# another section comment")
        self.assertEqual(run(["boards.conf"], new=new), [])

    def test_column_description_selects_all(self):
        new = SMALL.replace("# a header comment", "# FLAVOR now means something else")
        self.assertEqual(run(["boards.conf"], new=new), ALL)

    def test_soc_change_selects_the_board(self):
        new = SMALL.replace("board-a  edge  noble cli   ci-only rk3576", "board-a  edge  noble cli   ci-only rk3588")
        self.assertEqual(run(["boards.conf"], new=new), ["board-a edge noble cli", "board-a edge noble gnome"])

    def test_new_file(self):
        self.assertEqual(run(["boards.conf"], old=""), ALL)

    def test_real_one_line_change(self):
        # The last image line of the real boards.conf, with another STATUS.
        lines = BOARDS.splitlines(keepends=True)
        n = max(i for i, line in enumerate(lines) if line.strip() and not line.startswith("#"))
        cols = lines[n].split()
        cols[4] = "ci-only" if cols[4] == "hardware-tested" else "hardware-tested"
        new = "".join(lines[:n] + [" ".join(cols) + "\n"] + lines[n + 1:])
        got = select(["boards.conf"], BOARDS, new, BOARD_FILES)[0]
        self.assertEqual(got, [" ".join(cols[:4])])

    def test_boards_conf_with_board_file(self):
        new = SMALL + "board-b  edge  resolute cli ci-only rk3576 Maker Board B\n"
        self.assertEqual(run(["boards.conf", "userpatches/config/boards/board-a.conf"], new=new),
                         ["board-a edge noble cli", "board-a edge noble gnome", "board-b edge resolute cli"])


class Regex(unittest.TestCase):
    def test_regex_matches_exactly(self):
        r = re.compile(regex(["board-a edge noble cli", "board-b edge noble gnome"]))
        self.assertTrue(r.search("board-a edge noble cli"))
        self.assertTrue(r.search("board-b edge noble gnome"))
        self.assertFalse(r.search("board-a edge noble gnome"))
        self.assertFalse(r.search("board-b edge noble gnome-minimal"))

    def test_regex_escapes(self):
        self.assertEqual(regex(["a.b c d e"]), r"^(a\.b c d e)$")


if __name__ == "__main__":
    unittest.main()
