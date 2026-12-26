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
