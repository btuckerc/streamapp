"""Synthetic parity checks and optional CPU benchmark, runnable from any directory."""
import array
import io
import json
import math
import os
from pathlib import Path
import random
import runpy
import statistics
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

BENCH = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(BENCH))
import media
import tones

LIB = tones._library


def amplitudes(pcm):
    return [tones.amplitude(pcm, f) for f in (440, 880, 1500)]


def fixture():
    rng = random.Random(23)
    samples = array.array('h', rng.choices(range(-3, 4), k=30 * 48000))
    for start in range(23141, len(samples), 48000):
        for i in range(480):
            samples[start + i] += round(16000 * (1 - math.cos(math.tau * i / 479))
                                        * math.sin(math.tau * i / 24))
    pcm = array.array('f', (s / 32768 for s in samples[:48000]))
    return samples, pcm


class ToneTests(unittest.TestCase):
    def test_library(self):
        if os.environ.get('STREAMAPP_TONES_LIB'):
            self.assertIsNotNone(LIB)
        for path in (None, 'relative.so', '/missing/tones.so', __file__):
            self.assertIsNone(tones._load(path))
        with patch('ctypes.CDLL', return_value=object()):
            self.assertIsNone(tones._load('/unsupported.so'))

    def test_fallback(self):
        lib = Mock()
        lib.blood_thread_enter.return_value = 0
        lib.streamapp_windows_v1.return_value = 0
        with patch.object(tones, '_library', lib):
            self.assertEqual(tones.window_powers(array.array('i', [1] * 96), 0, 96), [0])
            self.assertEqual(tones.amplitude([1], 440), 2)
            self.assertEqual(tones.window_powers([1, 2, 3], 0, 2), [5])
            lib.blood_thread_enter.assert_not_called()
            x = array.array('h', [0] * 95 + [10])
            self.assertEqual(tones.window_powers(x, 0, 96), [100])
            lib.blood_thread_leave.assert_called_once()
            lib.blood_thread_enter.return_value = 1
            self.assertEqual(tones.amplitude(array.array('f', [1]), 440), 2)
            lib.streamapp_power_v1.assert_not_called()
        for v in (math.nan, math.inf, -math.inf):
            self.assertEqual(tones.amplitude(array.array('f', [v]), 440), 0)

    def test_boundaries(self):
        rng = random.Random(42)
        for n in (0, 1, 95, 96, 97, 191, 192, 193, 5837, 48000, 96007):
            for x in (array.array('h', [0]) * n,
                      array.array('h', (rng.randint(-32768, 32767) for _ in range(n)))):
                pcm = array.array('f', (s / 32768 for s in x))
                coeff = 2 * math.cos(math.tau / 24)
                with patch.object(tones, '_library', None):
                    powers = tones.window_powers(x, coeff, 96)
                    onsets = media.tone_onsets(x)
                    amps = amplitudes(pcm)
                self.assertEqual(len(powers), n // 96)
                self.assertEqual(tones.window_powers(x, coeff, 96), powers)
                self.assertEqual(media.tone_onsets(x), onsets)
                self.assertEqual(amplitudes(pcm), amps)
                if LIB and n:
                    self.assertEqual(tones._calculate(x, coeff, True), powers)
                    self.assertIsNotNone(tones._calculate(pcm, coeff, False))
        self.assertEqual(amplitudes(array.array('f')), [None] * 3)

    def test_independent_windows_silence_and_remainders(self):
        coeff = 2 * math.cos(math.tau / 24)
        for count in range(4, 13):
            samples = array.array('h', [0]) * (96 * count + 95)
            for i in range(4, count):
                samples[96 * i] = -32768 if i % 2 else 32767
                samples[96 * i + 95] = i * 701
            samples[-1] = 123
            # Lists use the original recurrence without either fast path.
            expected = tones.window_powers(list(samples), coeff, 96)
            with patch.object(tones, '_library', None):
                self.assertEqual(tones.window_powers(samples, coeff, 96), expected)
            if LIB:
                self.assertEqual(tones._calculate(samples, coeff, True), expected)
            samples[383] = 1
            self.assertEqual(tones.window_powers(samples, coeff, 96),
                             tones.window_powers(list(samples), coeff, 96))

    def test_pcm_bytes_cover_odd_tails_block_edges_and_fallbacks(self):
        coeff = 2 * math.cos(math.tau / 24)
        rng = random.Random(298)
        lib = Mock()
        lib.blood_thread_enter.return_value = 0
        lib.streamapp_windows_v1.return_value = 0
        for n in (0, 1, 95, 96, 97, 383, 384, 385, 6143, 6144, 6145, 12500):
            for raw in (bytes(n * 2), rng.randbytes(n * 2)):
                samples = array.array('h', raw)
                with patch.object(tones, '_library', None):
                    expected = tones.window_powers(samples, coeff, 96)
                    onsets = media.tone_onsets(samples)
                for backend in (None, lib, LIB):
                    with patch.object(tones, '_library', backend):
                        for pcm in (raw, raw + b'X'):
                            self.assertEqual(tones.pcm_window_powers(pcm, coeff), expected)
                            self.assertEqual(media.tone_onsets(pcm, raw_pcm=True), onsets)
        lib.streamapp_windows_v1.assert_called()

    def test_every_lane_breaks_silence(self):
        coefficient = 1.9
        for i in range(384):
            samples = array.array('h', [0]) * 384
            samples[i] = -32768 if i % 2 else 32767
            expected = tones.window_powers(list(samples), coefficient, 96)
            self.assertEqual(tones.pcm_window_powers(samples.tobytes(), coefficient), expected)

    def test_sparse_pcm_and_dense_fallback(self):
        for size in (511, 512, 513, 2048):
            samples = array.array('h', [0]) * (size * 96 + 7)
            for stride in (size, 65, 4, 1):
                for index in range(0, size, stride):
                    samples[index * 96] = -32768
                samples[size * 96 - 1] = 32767
                with patch.object(tones, '_library', None):
                    expected = media.tone_onsets(samples)
                raw = samples.tobytes() + b'x'
                self.assertEqual(media.tone_onsets(raw, raw_pcm=True), expected)

    @unittest.skipUnless(hasattr(LIB, 'streamapp_bursts_v1'), 'needs burst ranges')
    def test_native_range_boundaries(self):
        import ctypes as c
        def project(values):
            return tones._bursts(LIB, (c.c_double * len(values))(*values))
        self.assertEqual(LIB.blood_thread_enter(), 0)
        try:
            self.assertEqual(project([1000., 0., 0.]).ranges, [])
            powers = [50000., 1000., math.nextafter(1000., 0.)] + [0.] * 6 + [1000.]
            self.assertEqual(project(powers).ranges, [(0, 2), (9, 10)])
            self.assertIsNone(project([0., 2000.] * 2))  # Exactly half silent.
            self.assertIsNone(project([0., 0., 2000.] * 9))  # Edge buffer exhausted.
            for invalid in (math.nan, math.inf, -1.):
                self.assertIsNone(project([invalid, 0., 0.]))
        finally:
            LIB.blood_thread_leave()

    def test_silent_windows_with_nonfinite_coefficient(self):
        samples = array.array('h', [0]) * 384
        for coefficient in (math.nan, math.inf, -math.inf):
            self.assertTrue(all(math.isnan(p) for p in tones.window_powers(samples, coefficient, 96)))

    def test_frequencies(self):
        for index, frequency in enumerate((440, 880, 1500)):
            pcm = array.array('f', (0.5 * math.sin(math.tau * frequency * i / 48000)
                                    for i in range(48000)))
            with patch.object(tones, '_library', None):
                expected = amplitudes(pcm)
            self.assertEqual(amplitudes(pcm), expected)
            for i, value in enumerate(expected):
                self.assertAlmostEqual(value, 0.5 if i == index else 0)

    def test_threshold_and_groups(self):
        # At 8 kHz, a final pair (10, 10) has power 200, exactly 2% of peak.
        x = array.array('h', [0]) * (96 * 10 + 95)
        x[95] = 100
        x[190] = x[191] = 10
        x[383] = 14
        x[479] = 15
        x[-1] = 32767
        self.assertEqual(media.tone_onsets(x, 8000),
                         [5300 / 10200 * 96 / 8000 - .005, 4.5 * 96 / 8000 - .005])

    def test_report(self):
        pcm = array.array('f', [0.25, -0.5, 0.75])
        script = BENCH.parent / 'scripts/verify-media.py'
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'report.json'
            reports = []
            for lib in (None, LIB):
                with patch.object(tones, '_library', lib), patch('sys.stdout', io.StringIO()), \
                     patch('sys.argv', [str(script), 'synthetic', '--output', str(path)]), \
                     patch('subprocess.run', return_value=Mock(returncode=0, stderr=b'')), \
                     patch('subprocess.check_output', side_effect=[
                         b'{"streams":[]}', b'', pcm.tobytes()]):
                    runpy.run_path(str(script), run_name='__main__')
                    reports.append(path.read_bytes())
            with patch('sys.argv', [str(script), 'synthetic', '--output', str(path)]), \
                 patch('subprocess.run'), patch('subprocess.check_output', side_effect=[
                     b'{"streams":[]}', b'', b'abc']), self.assertRaises(ValueError):
                runpy.run_path(str(script), run_name='__main__')
            self.assertEqual(*reports)
            self.assertEqual(json.loads(reports[0])['audio_tone_amplitude'],
                             dict(zip(('440', '880', '1500'), amplitudes(pcm))))


def benchmark():
    if not LIB:
        raise SystemExit('Set STREAMAPP_TONES_LIB to the compiled library')
    samples, pcm = fixture()
    print('Library bytes', Path(LIB._name).stat().st_size)
    for label, call in [('30 s onsets', lambda: media.tone_onsets(samples)),
                        ('1 s amplitudes', lambda: amplitudes(pcm))]:
        with patch.object(tones, '_library', None):
            expected = call()
        times = [[], []]
        for i in range(9):
            for j in (i % 2, 1 - i % 2):
                with patch.object(tones, '_library', (None, LIB)[j]):
                    start = time.process_time_ns()
                    result = call()
                    times[j].append((time.process_time_ns() - start) / 1e6)
                    if result != expected:
                        raise AssertionError(label)
        print(label, len(expected), 'matched, Python/Blood median CPU ms',
              *(round(statistics.median(t), 4) for t in times))


if __name__ == '__main__':
    if sys.argv[1:] == ['--benchmark']:
        benchmark()
    else:
        unittest.main()
