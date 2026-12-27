import json
import re
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
import cases
import report
import screens

SMALL = {"name": "small", "seed": 5, "width": 640, "height": 240, "fps": 30, "frames": 26, "tail": 24, "fonts": cases.FONTS, "ground": "#202020",
         "windows": [cases.terminal(1, "$ cat .env\nOPENAI_API_KEY=<<openai-old>>\ndone", cases.DARK, x=20, y=10, w=600, h=170)]}


class Jobs(unittest.TestCase):
    def test_files_match_the_cases(self):
        self.assertEqual({p.stem for p in cases.JOBS.glob("*.json")}, set(cases.CASES))
        for name in cases.CASES:
            self.assertEqual((cases.JOBS / f"{name}.json").read_text(), cases.text_of(name), f"{name}: run cases.py")

    def test_no_job_holds_a_key(self):
        long = re.compile(r"[A-Za-z0-9_+/=-]{28,}")
        for name in cases.CASES:
            for found in long.findall(cases.text_of(name)):
                self.assertFalse(re.search(r"\d", found) and re.search(r"[A-Z]", found) and re.search(r"[a-z]", found) and "session-2026" not in found and "IMG_" not in found, f"{name}: {found}")

    def test_seeds_differ_and_every_case_has_a_secret(self):
        seeds = [c["job"]["seed"] for c in cases.CASES.values()]
        self.assertEqual(len(seeds), len(set(seeds)))
        for name in cases.CASES:
            self.assertIn('"kind":"secret"', cases.text_of(name), name)


class Proof(unittest.TestCase):
    def setUp(self):
        self.full = np.zeros((60, 100, 3), np.uint8)
        self.full[20:32, 10:18] = 200
        self.hidden = {(0, 0): np.zeros_like(self.full)}

    def truth(self, x):
        return {"frames": [{"same": 1, "shot": {"letters": [[0, x, 19, 10, 14, 1, 1]]}}]}

    def test_right_box_passes(self):
        proof = screens.prove(self.truth(9), {0: self.full}, self.hidden)
        self.assertEqual((proof["stray"], proof["blank"], proof["letters"]), (0, 0, 1))

    def test_box_two_pixels_off_is_caught(self):
        self.assertGreater(screens.prove(self.truth(12), {0: self.full}, self.hidden)["stray"], 0)

    def test_box_over_nothing_is_caught(self):
        self.assertEqual(screens.prove(self.truth(60), {0: self.full}, self.hidden)["blank"], 1)


class Failures(unittest.TestCase):
    def test_without_films(self):
        with mock.patch.object(screens, "FILMS", Path("/nowhere")), self.assertRaisesRegex(screens.Failed, "no films at /nowhere"):
            screens.films("list")

    def test_without_the_mac(self):
        with tempfile.TemporaryDirectory() as t, mock.patch.object(screens.platform, "system", return_value="Linux"):
            with self.assertRaisesRegex(screens.Failed, "reaching the Mac failed[\\s\\S]*run this again when the Mac answers"):
                screens.score(["term-dark"], Path(t), Path(t) / "results", "no-such-host.invalid", "src/x")

    def test_unknown_case(self):
        with mock.patch.object(sys, "argv", ["screens.py", "--only", "nope"]), self.assertRaisesRegex(screens.Failed, "no case nope"):
            screens.main()

    def test_compiler_errors_are_shown_not_its_commands(self):
        with self.assertRaises(screens.Failed) as e:
            screens.run([sys.executable, "-c", "print('swift -c ' + 'x' * 9000); print('a.swift:3:1: \\x1b[1merror: \\x1b[0mno'); raise SystemExit(1)"], "building")
        self.assertEqual(str(e.exception), "building failed:\na.swift:3:1: error: no")


class Report(unittest.TestCase):
    def test_table_and_pictures(self):
        secret = {"secret": 0, "starts": "sk-", "length": 51, "leakFrames": 96, "longest": 96, "causes": {"pattern": 960}, "read": "a <b> c"}
        clean = secret | {"leakFrames": 0, "longest": 0, "toCover": 0, "causes": {}, "read": None}
        base = {"frames": 96, "letters": 4896, "offFrames": 96, "harmless": 0.01, "area": 0.1, "excess": 0.02, "scans": 14, "visionMSPerSecond": 9.0, "trackingMSPerFrame": 0.1, "trackingP95MS": 0.3, "waiting": 0}
        leaks = base | {"name": "chat-url", "leakFrames": 96, "leakLetters": 960, "readableFrames": 96, "readableLetters": 960, "firstLeak": 0, "firstReadable": 0, "causes": {"pattern": 960}, "secrets": [secret], "worst": 7, "clear": [[100, 100, 9, 14]]}
        fine = base | {"name": "u-popover", "leakFrames": 0, "leakLetters": 0, "readableFrames": 0, "readableLetters": 0, "causes": {}, "secrets": [clean], "clear": []}
        with tempfile.TemporaryDirectory() as t:
            t = Path(t)
            (t / "results.json").write_text(json.dumps([leaks, fine]))
            for kind in ("", "-off"):
                Image.new("RGB", (1662, 1080)).save(t / f"chat-url{kind}.png")
            totals = report.write(t, t / "out", ["chat-url", "u-popover"], {})
            self.assertEqual((totals["first"]["leaking"], totals["second"]["leaking"]), (1, 0))
            page = (t / "out/index.html").read_text()
            self.assertIn("never, 1 of 1", page)
            self.assertIn("a &lt;b&gt; c", page)
            self.assertTrue((t / "out/leak-chat-url.jpg").exists())
            again = report.write(t, t / "again", ["chat-url"], {}, t / "out/results.json")
            self.assertEqual(again["second"]["cases"], 0)
            with self.assertRaisesRegex(SystemExit, "no result for term-dark"):
                report.write(t, t / "out", ["term-dark"], {})


@unittest.skipUnless((screens.FILMS / "bin/films").exists(), "needs films")
class Film(unittest.TestCase):
    def draw(self, job):
        with tempfile.TemporaryDirectory() as t, mock.patch.object(screens, "HERE", Path(t)):
            (Path(t) / "jobs").mkdir()
            (Path(t) / "jobs/small.json").write_text(json.dumps(job))
            proof = screens.draw("small", Path(t) / "work")
            truth = json.loads((Path(t) / "work/set/small/truth.json").read_text())
            return proof, truth, Image.open(Path(t) / "work/set/small" / truth["pictures"][-1]).size

    def test_draws_and_proves_a_small_screen(self):
        proof, truth, size = self.draw(SMALL)
        self.assertEqual((proof["stray"], proof["blank"], size), (0, 0, (640, 240)))
        self.assertEqual(len(truth["secrets"][0]), 51)
        self.assertTrue(truth["secrets"][0].startswith("sk-"))
        self.assertEqual("".join(c[0] for c in truth["letters"]), truth["secrets"][0])

    def test_too_much_text_and_empty_screens_say_so(self):
        many = SMALL | {"height": 1080, "windows": [cases.terminal(1, "\n".join(["KEY=<<openai>>"] * 12), cases.DARK, x=0, y=0, w=640, h=1000, size=6)]}
        with self.assertRaisesRegex(screens.Failed, "text"):
            self.draw(many)
        with self.assertRaises(screens.Failed) as e:
            self.draw(SMALL | {"windows": []})
        self.assertIn("1 to 32 windows", str(e.exception))


if __name__ == "__main__":
    unittest.main()
