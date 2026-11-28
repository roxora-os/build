# SPDX-License-Identifier: GPL-2.0
# Copyright (c) 2026 Ga Hing Woo <gahing@gahingwoo.com>
"""Tests of the parts of split images in catalog.py.
Run: python3 -m unittest discover -s .github/scripts"""

import contextlib
import hashlib
import io
import json
import pathlib
import tempfile
import unittest
from argparse import Namespace

import catalog

STEM = "roxora-radxa-rock-4d-noble-edge-gnome-2026.12.1"
IMG = STEM + ".img.xz"
DATA = bytes(range(256)) * 10  # 2560 bytes


def write_image(d, data=DATA, sha=None):
    (d / IMG).write_bytes(data)
    (d / (IMG + ".sha256")).write_text(f"{sha or hashlib.sha256(data).hexdigest()}  {IMG}\n")


def run(func, args):
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
        func(Namespace(**args))
    return out.getvalue()


class Split(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.d = pathlib.Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_parts_are_numbered_with_three_digits(self):
        write_image(self.d)
        run(catalog.split, {"dir": self.d, "part_size": 1000})
        names = sorted(p.name for p in self.d.iterdir())
        self.assertEqual(names, [IMG + ".001", IMG + ".002", IMG + ".003", IMG + ".sha256"])
        self.assertEqual([(self.d / f"{IMG}.{n:03d}").stat().st_size for n in (1, 2, 3)], [1000, 1000, 560])
        joined = b"".join((self.d / f"{IMG}.{n:03d}").read_bytes() for n in (1, 2, 3))
        self.assertEqual(joined, DATA)

    def test_small_image_stays_whole(self):
        write_image(self.d)
        run(catalog.split, {"dir": self.d, "part_size": len(DATA)})
        self.assertTrue((self.d / IMG).is_file())
        self.assertEqual(catalog.image_parts(self.d / IMG), [])

    def test_wrong_checksum_keeps_the_image(self):
        write_image(self.d, sha="0" * 64)
        with self.assertRaises(SystemExit):
            run(catalog.split, {"dir": self.d, "part_size": 1000})
        self.assertTrue((self.d / IMG).is_file())

    def test_too_many_parts(self):
        write_image(self.d)
        with self.assertRaises(SystemExit):
            run(catalog.split, {"dir": self.d, "part_size": 100})
        self.assertFalse((self.d / (IMG + ".001")).exists())

    def test_old_part_names_are_refused(self):
        (self.d / (IMG + ".001")).write_bytes(b"a")
        (self.d / (IMG + ".part2")).write_bytes(b"b")
        with self.assertRaises(SystemExit):
            catalog.image_parts(self.d / IMG)

    def test_gap_is_refused(self):
        (self.d / (IMG + ".001")).write_bytes(b"a")
        (self.d / (IMG + ".003")).write_bytes(b"c")
        with self.assertRaises(SystemExit):
            catalog.image_parts(self.d / IMG)


class Make(unittest.TestCase):
    def test_catalog_lists_the_parts(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = pathlib.Path(tmp)
            write_image(d)
            run(catalog.split, {"dir": d, "part_size": 2000})
            (d / f"{STEM}.extract_size").write_text("9000\n")
            (d / f"{STEM}.extract_sha256").write_text("a" * 64 + "\n")
            (d / f"{STEM}.kernel").write_text("6.18.1-edge-rockchip64\n")
            (d / "boards.conf").write_text(
                "radxa-rock-4d edge noble gnome ci-only rk3576 Radxa Radxa ROCK 4D\n")
            (d / "armbian.ref").write_text("0123456789abcdef\n")
            c = json.loads(run(catalog.make, {"dir": d, "tag": "v2026.12.1", "boards": d / "boards.conf",
                                              "ref": d / "armbian.ref"}))
        img = c["images"][0]
        base = "https://github.com/roxora-os/build/releases/download/v2026.12.1/"
        self.assertNotIn("url", img)
        self.assertEqual(img["size"], len(DATA))
        self.assertEqual([p["file"] for p in img["parts"]], [IMG + ".001", IMG + ".002"])
        self.assertEqual([p["url"] for p in img["parts"]], [base + IMG + ".001", base + IMG + ".002"])
        self.assertEqual([p["size"] for p in img["parts"]], [2000, len(DATA) - 2000])
        self.assertEqual(img["parts"][0]["sha256"], hashlib.sha256(DATA[:2000]).hexdigest())


class Notes(unittest.TestCase):
    def notes(self, suffixes):
        c = {"release": {"version": "2026.12.1", "armbian_ref": "0123456789abcdef", "prerelease": False},
             "images": [{"board_name": "Radxa ROCK 4D", "flavor": "gnome", "file": IMG, "status": "ci-only",
                         "ubuntu_version": "24.04", "release": "noble", "branch": "edge", "kernel": "6.18.1",
                         "parts": [{"file": IMG + s} for s in suffixes]}]}
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp) / "c.json"
            path.write_text(json.dumps(c))
            return run(catalog.notes, {"catalog": path})

    def test_new_names(self):
        text = self.notes([".001", ".002"])
        self.assertIn(f"cat {IMG}.0* > {IMG}", text)
        self.assertIn("`<file>.001`, `<file>.002`", text)
        self.assertIn("7-Zip", text)
        self.assertNotIn(".part", text)

    def test_old_names_of_an_old_release(self):
        text = self.notes([".part1", ".part2"])
        self.assertIn(f"cat {IMG}.part* > {IMG}", text)
        self.assertNotIn(".001", text)
        self.assertNotIn("7-Zip", text)


if __name__ == "__main__":
    unittest.main()
