"""Compare float PCM energy and RMS with the original Python expression."""
import array
import math
from pathlib import Path
import random
import sys
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import tones
from tones import energy


class EnergyTests(unittest.TestCase):
    def test_finite(self):
        native = energy._COMPENSATED and hasattr(tones._library, 'streamapp_energy_v1')
        rng = random.Random(409)
        for n in (1, 2, 95, 96, 97, 48000):
            pcm = array.array('f', (math.ldexp(rng.uniform(-1, 1), rng.randint(-149, 127))
                                    for _ in range(n)))
            expected = sum(x * x for x in pcm)
            self.assertEqual(energy._energy(pcm), expected if native else None)
            self.assertEqual(energy.rms(pcm), math.sqrt(expected / n))
        self.assertEqual(energy.rms(array.array('f', [0, -0.0])), 0)
        # Each small square rounds away in a naive running sum.
        pcm = array.array('f', [1] + [2 ** -27] * 16)
        self.assertEqual(energy.rms(pcm), math.sqrt(sum(x * x for x in pcm) / len(pcm)))

    def test_empty_and_nonfinite(self):
        self.assertIsNone(energy.rms(array.array('f')))
        for value in (math.inf, -math.inf, math.nan):
            pcm = array.array('f', [1, value, 2])
            self.assertIsNone(energy._energy(pcm))
            if math.isnan(value):
                self.assertTrue(math.isnan(energy.rms(pcm)))
            else:
                self.assertEqual(energy.rms(pcm), math.inf)

    def test_fallback(self):
        pcm = array.array('f', [-2])
        lib = Mock()
        with patch.object(tones, '_library', lib):
            with patch.object(energy, '_COMPENSATED', False):
                self.assertEqual(energy.rms(pcm), 2)
            with patch.object(energy, '_COMPENSATED', True):
                self.assertEqual(energy.rms([2]), 2)
                self.assertEqual(energy.rms(array.array('d', [2])), 2)
                self.assertIsNone(energy.rms(array.array('f')))
                lib.blood_thread_enter.assert_not_called()
                lib.blood_thread_enter.return_value = 1
                self.assertEqual(energy.rms(pcm), 2)
                lib.streamapp_energy_v1.assert_not_called()
                lib.blood_thread_leave.assert_not_called()
                lib.blood_thread_enter.return_value = 0
                lib.streamapp_energy_v1.return_value = 0
                self.assertEqual(energy.rms(pcm), 2)
                lib.blood_thread_leave.assert_called_once()
                del lib.streamapp_energy_v1
                self.assertEqual(energy.rms(pcm), 2)
                self.assertEqual(lib.blood_thread_enter.call_count, 2)


if __name__ == '__main__':
    unittest.main()
