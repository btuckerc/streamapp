"""Run with python3 -IB bench/test_cadence.py with and without STREAMAPP_TONES_LIB."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import media
import tones
from tones import cadence

ROWS = b'2.000000,K__\n-0.000000,__\r\n-1.000001,K_\n2.000000,___\n'
EXPECTED = ([-1.000001, -0.0, 2.0, 2.0], [-1.000001, 2.0])


class CadenceTests(unittest.TestCase):
    def test_frame_gaps(self):
        # Only intervals starting at least one second after the first PTS
        # qualify, and an interval exactly 1.5 periods long is not a gap.
        for values, expected in (
            ([], (0, None)),
            ([0.0], (0, None)),
            ([-1.0, -0.01, 2.0], (0, None)),
            ([-1.0, 0.0, 0.0], (0, 0.0)),
            ([-1.0, 0.0, 0.75, 1.75], (1, 1.0)),
        ):
            with self.subTest(values=values):
                self.assertEqual(cadence.frame_gaps(values, 0.5), expected)
                if values:
                    self.assertEqual(cadence.frame_gaps([values[0]] * 256 + values, 0.5), expected)

    def test_frame_gaps_fallback(self):
        pts = [0.0] * 256 + [1.0, 1.75, 3.0]
        for library in (None, object()):
            with patch.object(tones, '_library', library):
                self.assertEqual(cadence.frame_gaps(pts, 0.5), (1, 1.25))
        for enter, count in ((1, 0), (0, 0), (0, len(pts) + 1)):
            lib = Mock()
            lib.blood_thread_enter.return_value = enter
            lib.streamapp_frame_gaps_v1.return_value = count
            with patch.object(tones, '_library', lib):
                self.assertEqual(cadence.frame_gaps(pts, 0.5), (1, 1.25))
            self.assertEqual(lib.blood_thread_leave.call_count, int(enter == 0))

    @unittest.skipUnless(hasattr(tones._library, 'streamapp_frame_gaps_v1'), 'requires Blood gap export')
    def test_native_frame_gaps(self):
        raw = [i / 60 for i in range(900) if i % 13]
        lib = tones._library
        deltas = [b - a for a, b in zip(raw, raw[1:]) if a >= raw[0] + 1]
        expected = sum(d > 0.025 for d in deltas), max(deltas)
        self.assertEqual(cadence._frame_gaps(lib, lib.streamapp_frame_gaps_v1, raw, 0.025), expected)

    def test_absent_and_older_library(self):
        for library in (None, object()):
            with patch.object(tones, '_library', library):
                self.assertEqual(cadence.parse(ROWS), EXPECTED)

    def test_late_failure(self):
        for entered, counts in (([0, 1], [1]), ([0, 0], [1, 0]), ([0, 0], [1, 6])):
            lib = Mock()
            lib.blood_thread_enter.side_effect = entered
            lib.streamapp_cadence_v1.side_effect = counts
            with patch.object(tones, '_library', lib), patch.object(cadence, '_CHUNK', len(ROWS)):
                self.assertEqual(cadence.parse(ROWS * 2), tuple(sorted(x * 2) for x in EXPECTED))
                self.assertEqual(lib.blood_thread_leave.call_count, len(counts))

    def test_python_chunks_preserve_whitespace_keys_and_final_row(self):
        raw = b'2.0,K_\r\nN/A,__ 1.0,__\t' * 8000 + b'-1.0,K_'
        with patch.object(tones, '_library', None):
            self.assertEqual(cadence.parse(raw),
                             ([-1.] + [1.] * 8000 + [2.] * 8000, [-1.] + [2.] * 8000))
            with self.assertRaises(ValueError):
                cadence.parse(raw + b'\nbroken,K')

    def test_unusual_and_incomplete(self):
        with patch.object(cadence, '_CHUNK', len(ROWS)):
            for tail in (b'N/A,K__\n', b'4.000000,_K_\n', b'4.000000,K__', b'4e0,K\n',
                         b'4.000000,K__,extra\n', b'4,' + b'_' * 60, b'\n', b'1000000000.000001,K_\n'):
                raw = ROWS + tail
                with self.subTest(tail=tail):
                    self.assertIsNone(cadence._decode(raw))
                    with patch.object(tones, '_library', None):
                        expected = cadence.parse(raw)
                    self.assertEqual(cadence.parse(raw), expected)
            for bad in (b'broken,K__\n', b'0.000000\n', b'0.0000x0,___\n'):
                with self.assertRaises(ValueError):
                    cadence.parse(ROWS + bad)
        self.assertEqual(cadence.parse(b''), ([], []))

    @unittest.skipUnless(hasattr(tones._library, 'streamapp_cadence_v1'), 'requires Blood cadence export')
    def test_native_chunks(self):
        with patch.object(cadence, '_CHUNK', 32):
            pts, keys = cadence._decode(ROWS * 10)
            self.assertEqual(pts, sorted(EXPECTED[0] * 10))
            self.assertEqual(keys, sorted(EXPECTED[1] * 10))
            self.assertEqual(pts[10].hex(), (-0.0).hex())

    @unittest.skipUnless(shutil.which('ffmpeg') and shutil.which('ffprobe'), 'requires FFmpeg and FFprobe')
    def test_complete_capture(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'capture.flv'
            subprocess.run([media.FFMPEG, '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=s=64x64:r=30',
                            '-f', 'lavfi', '-i', 'anullsrc', '-t', '3', '-c:v', 'flv', '-g', '15',
                            '-c:a', 'aac', str(path)], check=True)
            with patch.object(tones, '_library', None):
                expected = media.probe_capture(path)
            self.assertEqual(len(expected.times), 90)
            self.assertIsNotNone(expected.info['cadence']['keyframe_interval_s'])
            decode = cadence._decode

            def checked_decode(raw):
                result = decode(raw)
                if hasattr(tones._library, 'streamapp_cadence_v1'):
                    self.assertIsNotNone(result)
                return result

            with patch.object(cadence, '_CHUNK', 256), patch.object(cadence, '_decode', checked_decode):
                self.assertEqual(media.probe_capture(path), expected)


if __name__ == '__main__':
    unittest.main()
