"""Parity checks for contiguous grayscale frames, with or without Blood."""
from pathlib import Path
import random
import sys
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import media
import tones
from tones.masked import masked_means

SIZE = media.GRID_W * media.GRID_H


def decode(raw):
    with patch('subprocess.run', return_value=Mock(stdout=raw)):
        frames = media.decode_gray(Path('fixture'))
    assert frames.raw is raw
    return frames


class MaskedTests(unittest.TestCase):
    def test_sequence(self):
        rng = random.Random(23)
        for n in (0, SIZE - 1, SIZE, SIZE + 1, SIZE * 4 - 1):
            raw = rng.randbytes(n)
            frames = decode(raw)
            expected = [raw[i:i + SIZE] for i in range(0, n - SIZE + 1, SIZE)]
            self.assertEqual(len(frames), len(expected))
            self.assertEqual(list(frames), expected)
            self.assertEqual(frames[::-1], expected[::-1])
            if expected:
                self.assertEqual(frames[-1], expected[-1])
            for i in (len(expected), -len(expected) - 1):
                with self.assertRaises(IndexError):
                    frames[i]
            cells = [SIZE - 1, 0, 0, 77, 3, 9]
            reference = media.levels(expected, cells)
            self.assertEqual(media.levels(frames, cells), reference)
            if expected and hasattr(tones._library, 'streamapp_masked_v1'):
                self.assertEqual(masked_means(frames, cells), reference[0])

    def test_long_masks_keep_gaps_repeats_and_partial_frame_handling(self):
        rng = random.Random(793)
        raw = rng.randbytes(SIZE * 129 + 17)
        frames = decode(raw)
        for cells in ([0], [SIZE - 1], [0, 1, 2, 3, 4, 511, SIZE - 1],
                      [7, 6, 5, 4], [3, 3, 3, 3, 3], range(40, 200, 3), [-1]):
            expected = media.levels(list(frames), cells)
            self.assertEqual(media.levels(frames, cells), expected)
            with patch.object(tones, '_library', None):
                self.assertEqual(media.levels(frames, cells), expected)

    def test_threshold(self):
        for value, threshold in ((59, None), (60, 30), (255, 127.5)):
            frames = decode(bytes(SIZE) + bytes([value]) * SIZE + bytes(SIZE - 1))
            self.assertEqual(media.levels(frames, [0, SIZE - 1]), ([0, value], threshold))

    def test_reference_indexing(self):
        frames = decode(bytes(SIZE - 1) + b'\xff')
        with patch.object(tones, '_library', Mock()) as lib:
            self.assertEqual(media.levels(frames, [-1]), ([255], None))
            with self.assertRaises(IndexError):
                media.levels(frames, [SIZE])
            with self.assertRaises(ZeroDivisionError):
                media.levels(frames, [])
            lib.blood_thread_enter.assert_not_called()

    def test_fallback(self):
        frames = decode(bytes(SIZE - 1) + b'\xff')
        for lib in (None, object()):
            with patch.object(tones, '_library', lib):
                self.assertEqual(media.levels(frames, [0, SIZE - 1]), ([127.5], None))

        with patch.object(tones, '_library', Mock()) as lib:
            lib.blood_thread_enter.return_value = 1
            self.assertEqual(media.levels(frames, [0]), ([0], None))
            lib.blood_thread_leave.assert_not_called()
            lib.blood_thread_enter.return_value = 0
            lib.streamapp_masked_v1.return_value = 0
            self.assertEqual(media.levels(frames, [0, SIZE - 1]), ([127.5], None))
            lib.blood_thread_leave.assert_called_once()


if __name__ == '__main__':
    unittest.main()
