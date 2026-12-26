"""Regression checks for the Linux builder without a Blood installation."""

import json
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch


builder = runpy.run_path(str(Path(__file__).with_name("build-media.py")))


class MediaBuildTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.source = self.root / "main.blood"
        self.package = self.root / "package.blood"

    def write_module(self, source, declared):
        self.source.write_text(source)
        self.package.write_text('Package { name: "timing", ffi: Ffi { symbols: '
                                + json.dumps(declared) + ' } }')

    def read_module(self):
        return builder["module"](self.source, "timing", ["pts"])

    def test_additional_export(self):
        self.write_module('namespace timing\n@export("pts")\n@export("pat")', ["pat", "pts"])
        self.assertEqual(self.read_module()[1], ["pts", "pat"])

    def test_invalid_modules(self):
        valid = 'namespace timing\n@export("pts")'
        for source, declared in [
            (valid.replace("timing", "other"), ["pts"]),
            (valid + "\nnamespace other", ["pts"]),
            (valid + '\n@export("pts")', ["pts", "pts"]),
            (valid + '\n@export("pat")', ["pts"]),
            (valid, ["pts", "pat"]),
            (valid, ["pts", "pts"]),
            (valid.replace("pts", "pat"), ["pat"]),
            (valid + "\n@export(bad)", ["pts"]),
        ]:
            with self.subTest(source=source, declared=declared):
                self.write_module(source, declared)
                with self.assertRaises(ValueError):
                    self.read_module()

    def test_publication_failures(self):
        tree = self.root / "tree"
        tree.mkdir()
        output = self.root / "existing.so"
        output.write_bytes(b"original")
        args = SimpleNamespace(streamapp=tree, winstream=tree, twitch_dvr=tree, output=output)
        build = builder["build"]
        modules = [("", [name]) for name in ("verify", "clear", "pat")]
        with patch.dict(build.__globals__, module=Mock(return_value=modules[0])):
            with self.assertRaisesRegex(ValueError, "duplicate exports"):
                build(args)
        with patch.dict(build.__globals__, module=Mock(side_effect=modules + modules)), \
                patch("subprocess.check_output", return_value="blood 0.0.23"):
            with patch("subprocess.run", side_effect=subprocess.CalledProcessError(1, "blood")):
                with self.assertRaises(subprocess.CalledProcessError):
                    build(args)

            def compile_stub(command, **kwargs):
                command[-1].write_bytes(b"incomplete")

            with patch("subprocess.run", side_effect=compile_stub), \
                    patch("ctypes.CDLL") as load:
                load.return_value.__getitem__.side_effect = [object(), object(), AttributeError("pat")]
                with self.assertRaisesRegex(AttributeError, "pat"):
                    build(args)
        self.assertEqual(output.read_bytes(), b"original")
        self.assertEqual(set(self.root.iterdir()), {tree, output})


if __name__ == "__main__":
    unittest.main()
