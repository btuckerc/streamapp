"""Differential tests for the optional combined verification pass."""
import array
import json
import math
from pathlib import Path
import random
import sys
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import tones
from tones import energy, verify


class VerifyTests(unittest.TestCase):
    def check_report(self, pcm):
        with patch.object(tones, '_library', None):
            expected = ({str(f): tones.amplitude(pcm, f) for f in (440, 880, 1500)},
                        energy.rms(pcm))
        # Compare serialized values including NaN, signed zero and key order.
        self.assertEqual(json.dumps(verify.verify_audio(pcm)), json.dumps(expected))

    def test_finite(self):
        native = energy._COMPENSATED and hasattr(tones._library, 'streamapp_verify_v1')
        rng = random.Random(619)
        for n in (*range(100), 960, 15360, 48000):
            for pcm in (array.array('f', [0]) * n,
                        array.array('f', (rng.uniform(-1, 1) for _ in range(n)))):
                self.assertEqual(verify._powers_and_energy(pcm) is not None, native and n > 0)
                self.check_report(pcm)
        self.check_report(array.array('f', [1] + [2 ** -27] * 16))

    def test_nonfinite(self):
        for value in (math.nan, math.inf, -math.inf):
            pcm = array.array('f', [1, value, 2])
            self.assertIsNone(verify._powers_and_energy(pcm))
            self.check_report(pcm)

    def test_fallback(self):
        pcm = array.array('f', [0.25, -1])
        lib = Mock(spec=['blood_thread_enter', 'blood_thread_leave', 'streamapp_verify_v1'])
        with patch.object(tones, '_library', lib):
            with patch.object(energy, '_COMPENSATED', False):
                self.assertIsNone(verify._powers_and_energy(pcm))
            with patch.object(energy, '_COMPENSATED', True):
                for other in ([], [1], array.array('d', [1]), array.array('f')):
                    self.assertIsNone(verify._powers_and_energy(other))
                lib.blood_thread_enter.assert_not_called()
                lib.blood_thread_enter.return_value = 1
                self.assertIsNone(verify._powers_and_energy(pcm))
                lib.streamapp_verify_v1.assert_not_called()
                lib.blood_thread_leave.assert_not_called()
                lib.blood_thread_enter.return_value = 0
                lib.streamapp_verify_v1.return_value = 3
                self.assertIsNone(verify._powers_and_energy(pcm))
                lib.blood_thread_leave.assert_called_once()
                del lib.streamapp_verify_v1
                self.assertIsNone(verify._powers_and_energy(pcm))
                self.assertEqual(lib.blood_thread_enter.call_count, 2)


if __name__ == '__main__':
    unittest.main()
