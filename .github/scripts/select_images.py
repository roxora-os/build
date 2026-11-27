#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
# Copyright (c) 2026 Ga Hing Woo <gahing@gahingwoo.com>
"""Choose the boards.conf lines a pull request has to build.

    select_images.py --base REV [--github-output FILE]

Compares the checked out tree with REV (the pull request's base; the files
are those of "git diff REV...HEAD") and prints, one per line, why each
changed file selects the images it does. With --github-output it appends
"only=<regex>" and "count=<n>" to that file for images.yml: an empty regex
with a count above 0 means every line of boards.conf.

The rules, in order, for each changed file:

- documentation (docs/, *.md, LICENSE, .gitignore, .editorconfig): no images;
- boards.conf: the lines added or changed; every line when the comment
  block before the first line (what the columns mean) changed; every line
  of a board whose SOC changed, since verify-image.sh reads a board's SOC
  from its first line;
- userpatches/config/boards/<board>.*: the lines of that board;
- userpatches/roxora/uefi/*: the lines of the boards whose board file
  sources roxora/uefi/board.inc (the UEFI images);
- anything else: every line. A file this list does not know about may be
  used by every image, so it builds them all.

Pushes, workflow_dispatch and releases do not use this script.
"""

import argparse
import pathlib
import re
import subprocess
import sys

ALL = "all"
DOC_FILES = {"LICENSE", ".gitignore", ".editorconfig"}
BOARD_FILE_RE = re.compile(r"^userpatches/config/boards/([^/]+)\.[a-z]+$")
UEFI_PREFIX = "userpatches/roxora/uefi/"
UEFI_MARK = "roxora/uefi/board.inc"


def parse_boards(text):
    """(header, rows) of a boards.conf text. header is the comment block
    before the first image line; rows maps "board branch release flavor"
    to the line's columns."""
    header, rows, seen_row = [], {}, False
    for line in text.splitlines():
        stripped = line.split("#", 1)[0].strip()
        if not stripped:
            if not seen_row:
                header.append(line.rstrip())
            continue
        seen_row = True
        cols = stripped.split()
        rows[" ".join(cols[:4])] = cols
    return header, rows


def board_of(key):
    return key.split()[0]


def select(changed, old_boards, new_boards, board_files):
    """Images to build for the changed paths.

    changed: paths relative to the top of the repository.
    old_boards, new_boards: boards.conf text at the base and in the pull
    request ("" when missing).
    board_files: board name to the text of its file in
    userpatches/config/boards/ in the pull request.

    Returns (selection, reasons): selection is ALL or a sorted list of
    "board branch release flavor" keys of the new boards.conf; reasons
    is a list of (path, what it selects)."""
    _, new_rows = parse_boards(new_boards)
    chosen, reasons, everything = set(), [], False

    def rows_of(boards):
        return {k for k in new_rows if board_of(k) in boards}

    def add(path, keys, why):
        chosen.update(keys)
        reasons.append((path, f"{why}: {len(keys)} image(s)" if keys else f"{why}: no images"))

    for path in sorted(set(changed)):
        if path.startswith("docs/") or path.endswith(".md") or path in DOC_FILES:
            reasons.append((path, "documentation: no images"))
        elif path == "boards.conf":
            keys, why = boards_conf_change(old_boards, new_boards)
            if keys == ALL:
                everything = True
                reasons.append((path, why + ": all images"))
            else:
                add(path, keys, why)
        elif m := BOARD_FILE_RE.match(path):
            board = m.group(1)
            add(path, rows_of({board}), f"board file of {board}")
        elif path.startswith(UEFI_PREFIX):
            uefi = {b for b, text in board_files.items() if UEFI_MARK in text}
            add(path, rows_of(uefi), "shared by the UEFI images " + (", ".join(sorted(uefi)) or "(none)"))
        else:
            everything = True
            reasons.append((path, "shared or not classified: all images"))
    if everything:
        return ALL, reasons
    return sorted(chosen), reasons


def boards_conf_change(old, new):
    """(keys, why) for a change of boards.conf: keys is ALL or a set."""
    old_header, old_rows = parse_boards(old)
    new_header, new_rows = parse_boards(new)
    if old_header != new_header:
        return ALL, "boards.conf column description changed"
    keys = {k for k, cols in new_rows.items() if old_rows.get(k) != cols}
    whys = []
    if keys:
        whys.append("lines added or changed: " + "; ".join(sorted(keys)))
    removed = sorted(set(old_rows) - set(new_rows))
    if removed:
        whys.append("lines removed (nothing to build): " + "; ".join(removed))

    def socs(rows):
        out = {}
        for k, cols in rows.items():
            out.setdefault(board_of(k), cols[5] if len(cols) > 5 else "")
        return out

    old_soc, new_soc = socs(old_rows), socs(new_rows)
    for board in sorted(b for b in new_soc if b in old_soc and old_soc[b] != new_soc[b]):
        keys |= {k for k in new_rows if board_of(k) == board}
        whys.append(f"SOC of {board} changed, all its lines")
    return keys, "boards.conf " + (", ".join(whys) or "comments only")


def regex(keys):
    """An extended regular expression matching exactly these keys, for the
    awk filter of images.yml."""
    return "^(" + "|".join(re.sub(r"([.^$*+?()[\]{}|\\])", r"\\\1", k) for k in keys) + ")$"


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--base", required=True, help="the pull request's base commit")
    ap.add_argument("--github-output", help="file to append only= and count= to")
    args = ap.parse_args()

    changed = git("diff", "--name-only", "--no-renames", f"{args.base}...HEAD").split()
    try:
        old_boards = git("show", f"{args.base}:boards.conf")
    except subprocess.CalledProcessError:
        old_boards = ""
    new_boards = pathlib.Path("boards.conf").read_text(encoding="utf-8")
    board_files = {p.name.split(".", 1)[0]: p.read_text(encoding="utf-8")
                   for p in pathlib.Path("userpatches/config/boards").glob("*.*")}

    selection, reasons = select(changed, old_boards, new_boards, board_files)
    _, rows = parse_boards(new_boards)
    print(f"{len(changed)} changed file(s) against {args.base}:")
    for path, why in reasons:
        print(f"  {path}: {why}")
    if selection == ALL:
        only, count = "", len(rows)
        print(f"Selected: all {count} images")
    else:
        only, count = (regex(selection) if selection else ""), len(selection)
        print(f"Selected: {count} of {len(rows)} images")
        for k in selection:
            print(f"  {k}")
    if args.github_output:
        with open(args.github_output, "a", encoding="utf-8") as f:
            f.write(f"only={only}\ncount={count}\n")


if __name__ == "__main__":
    sys.exit(main())
