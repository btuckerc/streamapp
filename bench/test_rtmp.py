"""Run with python3 bench/test_rtmp.py or append --benchmark for synthetic timings."""
import random
import statistics
import sys
import timeit
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rtmp

SECOND = 1_000_000_000


def scan(video, means, events):
    """Original presentation-order scan, returning unsummarized samples."""
    ordered = sorted(video, key=lambda f: f['pts_ms'])
    first = ordered[0]['arrival_ns'] + SECOND
    last = ordered[-1]['arrival_ns'] - SECOND
    samples, missed = [], 0
    for event in events:
        t = event['t_ns']
        if not first <= t <= last: continue
        light = event['level'] == 'light'
        hit = next((f for f, m in zip(ordered, means)
                    if f['arrival_ns'] >= t and (m >= 128) == light), None)
        if hit and hit['arrival_ns'] - t < 850_000_000:
            samples.append((hit['arrival_ns'] - t) / 1e6)
        else:
            missed += 1
    return samples, missed


def receiver(video, means, events, threshold=128):
    # Skip the listener and isolate latency from FFmpeg and file I/O.
    rx = object.__new__(rtmp.Receiver)
    rx.video, rx.copy, rx.error, rx.audio = video, None, None, []
    return rx, patch.multiple(rtmp.media,
        probe_capture=lambda p, **kw: rtmp.media.Capture(p, {'video': {'width': 1920, 'height': 1080}}, []),
        decode_gray=lambda _: range(len(means)), stimulus_log=lambda _: ({}, events),
        mask=lambda *_: None, levels=lambda *_: (means, threshold),
        summary=lambda samples: samples, capture_offset=lambda *_: None)


def synthetic(rng, n):
    video = sorted((dict(pts_ms=i * 1000 / 30, arrival_ns=i * 33_333_333 + rng.randrange(180_000_000))
                    for i in range(n)), key=lambda f: f['arrival_ns'])
    means = [240 if (i // 39) % 2 else 0 for i in range(n)]
    events = [dict(t_ns=i * 1_300_000_000 + rng.randrange(300_000_000),
                   level='light' if i % 2 else 'dark') for i in range(n // 39)]
    return video, means, events


class LatencyTests(unittest.TestCase):
    def check_matches(self, video, means, events):
        rx, stubs = receiver(video, means, events)
        with stubs:
            result = rx.latency(None, None)
        samples, missed = scan(video, means, events)
        self.assertEqual(result['glass_to_receiver_ms'], samples)
        self.assertEqual(result['flips_measured'], len(samples))
        self.assertEqual(result['flips_missed'], missed)
        return samples, missed

    def test_boundaries_and_reordered_arrivals(self):
        arrivals = [0] * 26 + [1_850_000_000, SECOND, SECOND, 3 * SECOND, 4 * SECOND]
        video = [dict(pts_ms=i, arrival_ns=t) for i, t in enumerate(arrivals)]
        means = [0] * 26 + [128, 200, 0, 128, 0]
        events = [dict(level='light', t_ns=t) for t in
                  (SECOND - 1, SECOND, SECOND + 1, 3 * SECOND, 3 * SECOND + 1)]
        events.append(dict(level='dark', t_ns=SECOND))
        # At the first flip the earlier presentation wins even though it times out.
        self.assertEqual(self.check_matches(video, means, events), ([849.999999, 0, 0], 1))
        self.assertEqual(self.check_matches(video, [0] * len(video), events), ([], 4))

    def test_randomized_scan_parity(self):
        rng = random.Random(23)
        for case in range(200):
            with self.subTest(case=case):
                video, _, events = synthetic(rng, rng.randint(70, 1000))
                for frame in video:
                    frame['pts_ms'] //= 100
                    frame['arrival_ns'] = frame['arrival_ns'] // 50_000_000 * 50_000_000
                means = rng.choices([0, 128, 200], k=len(video))
                events += [dict(level=rng.choice(['light', 'dark']), t_ns=f['arrival_ns'])
                           for f in rng.choices(video, k=20)]
                rng.shuffle(events)
                self.check_matches(video, means, events)

    def test_errors(self):
        video, means, events = synthetic(random.Random(23), 30)
        rx, stubs = receiver(video, means, events, threshold=None)
        with stubs:
            self.assertEqual(rx.latency(None, None), {'error': 'stimulus square not visible in received stream'})
            means.pop()
            self.assertEqual(rx.latency(None, None), {'error': 'decoded 29 frames but received 30'})
            video.pop()
            self.assertEqual(rx.latency(None, None), {'error': 'only 29 frames received'})
            rx.error = 'failed'
            self.assertEqual(rx.latency(None, None), {'error': 'failed'})


def benchmark():
    for n in (300, 5400, 10800):
        data = synthetic(random.Random(23), n)
        rx, stubs = receiver(*data)
        with stubs:
            result = rx.latency(None, None)
            assert scan(*data) == (result['glass_to_receiver_ms'], result['flips_missed'])
            for name, run in [('scan', lambda: scan(*data)), ('index', lambda: rx.latency(None, None))]:
                seconds = statistics.median(timeit.repeat(run, number=5, repeat=7)) / 5
                print(f'{n} frames, {len(data[2])} events, {name}: {seconds * 1000:.3f} ms')


if __name__ == '__main__':
    if sys.argv[1:] == ['--benchmark']:
        benchmark()
    else:
        unittest.main()
