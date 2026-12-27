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

    def test_duplicate_manifest_list(self):
        self.write_module('namespace timing\n@export("pts")', ["pts"])
        self.package.write_text(self.package.read_text().replace("symbols:", 'symbols: [], symbols:'))
        with self.assertRaisesRegex(ValueError, "one FFI"):
            self.read_module()

    def test_analyzer_signatures(self):
        check = builder["check_header"]
        header = ("extern uint64_t synth_abi(void);\n"
                  "extern uint64_t lowpass(const float *x, size_t n, const double *a, size_t m, "
                  "float *out, size_t len);\n"
                  "extern uint64_t add_echo(const float *x, size_t n, float *out, size_t m, "
                  "uint64_t delay, float wet, float gain);\n"
                  "extern uint64_t photo_caliper_sample_v1(const float *s, size_t n, uint64_t w, "
                  "const double *uv, size_t m, double *out, size_t len);")
        expected = {**builder["PHOTO_ABI"], **builder["SYNTH_ABI"]}
        check(header, expected)
        for parameter in ("void", "const double *a", "float gain", "uint64_t w"):
            with self.subTest(parameter=parameter), self.assertRaisesRegex(ValueError, "signature"):
                check(header.replace(parameter, "int wrong"), expected)

    def test_optional_packages(self):
        tree = self.root / "tree"
        tree.mkdir()
        output = self.root / "existing.so"
        output.write_bytes(b"original")
        build = builder["build"]
        args = SimpleNamespace(streamapp=tree, winstream=tree, twitch_dvr=tree, output=output,
                               photo_caliper=tree, synth_analyzer=tree)
        modules = [("", [name]) for name in ("verify", "clear", "pat", "photo_caliper_sample_v1")]
        for collision in ("verify", "photo_caliper_sample_v1", "blood_thread_enter"):
            read = Mock(side_effect=modules + [("", [collision])])
            with patch.dict(build.__globals__, module=read), self.assertRaisesRegex(ValueError, "duplicate"):
                build(args)
        args.output = tree / "media.so"
        # Only an optional root contains the destination.
        base = self.root / "base"
        base.mkdir()
        args.streamapp = args.winstream = args.twitch_dvr = base
        with self.assertRaisesRegex(ValueError, "outside"):
            build(args)

        args.output = output
        args.photo_caliper = None

        def compile_stub(command, **kwargs):
            command[-1].write_bytes(b"candidate")
            command[-3].write_text("stub")

        read = Mock(side_effect=modules[:3] + [("", list(builder["SYNTH_ABI"]))])
        with patch.dict(build.__globals__, module=read, check_header=Mock()), \
                patch("subprocess.check_output", return_value="blood 0.0.24 (local)"), \
                patch("subprocess.run", side_effect=compile_stub), patch("ctypes.CDLL") as load:
            lib = load.return_value
            lib.blood_thread_enter.return_value = 0
            lib.synth_abi.return_value = 2
            with self.assertRaisesRegex(ValueError, "ABI 1"):
                build(args)
            lib.blood_thread_leave.assert_called_once_with()
            self.assertEqual(output.read_bytes(), b"original")

    def test_unverified_toolchain_preserves_output(self):
        tree = self.root / "tree"
        tree.mkdir()
        output = self.root / "media.so"
        output.write_bytes(b"original")
        build = builder["build"]
        args = SimpleNamespace(streamapp=tree, winstream=tree, twitch_dvr=tree, output=output,
                               photo_caliper=None, synth_analyzer=None)
        for version in ("blood 0.0.25", "blood 0.0.240", "other 0.0.24", ""):
            read = Mock(side_effect=[("", [name]) for name in ("verify", "clear", "pat")])
            with self.subTest(version=version), patch.dict(build.__globals__, module=read), \
                    patch("subprocess.check_output", return_value=version), patch("subprocess.run") as compile_cmd:
                with self.assertRaisesRegex(ValueError, "expected Blood"):
                    build(args)
                compile_cmd.assert_not_called()
                self.assertEqual(output.read_bytes(), b"original")

    def test_failed_thread_entry(self):
        lib = Mock()
        lib.blood_thread_enter.return_value = 1
        with self.assertRaisesRegex(ValueError, "thread entry"):
            builder["check_synth"](lib)
        lib.synth_abi.assert_not_called()
        lib.blood_thread_leave.assert_not_called()

    def test_publication_failures(self):
        tree = self.root / "tree"
        tree.mkdir()
        output = self.root / "existing.so"
        output.write_bytes(b"original")
        args = SimpleNamespace(streamapp=tree, winstream=tree, twitch_dvr=tree, output=output,
                               photo_caliper=None, synth_analyzer=None)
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
