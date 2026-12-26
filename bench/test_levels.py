"""Masked brightness checks for ordinary frame sequences."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import media


class LevelsTests(unittest.TestCase):
    def test_empty(self):
        for cells in ([], [0], [0, 1]):
            self.assertEqual(media.levels((), cells), ([], None))
        with self.assertRaises(ZeroDivisionError):
            media.levels((b'',), [])

    def test_single_and_repeated_cells(self):
        frames = (bytes([0, 30]), bytes([90, 210]))
        means, threshold = media.levels(frames, [-1])
        self.assertEqual((means, threshold), ([30, 210], 120))
        self.assertIsInstance(means[0], float)
        self.assertEqual(media.levels(frames, [0, -1, 0]), ([10, 130], 70))

    def test_invalid_indices(self):
        for cells in ([1], [0, 1]):
            with self.assertRaises(IndexError):
                media.levels((b'ab', b'a'), cells)
        for cells in ([0.5], [0, 0.5]):
            with self.assertRaises(TypeError):
                media.levels((b'a',), cells)


if __name__ == '__main__':
    unittest.main()
