"""Offline capture analysis checks. Run with python3 -B bench/test_media_reuse.py."""
import json
import math
import random
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import media
import rtmp

HEADER = {'screen': {'w': 320, 'h': 180}, 'rect': [100, 30, 120, 120]}
VIDEO = {'codec_type': 'video', 'width': 320, 'height': 180, 'r_frame_rate': '30/1'}
AUDIO = {'codec_type': 'audio'}


def receiver(path, count):
    r = object.__new__(rtmp.Receiver)
    r.copy, r.error = path, None
    r.video = [dict(pts_ms=i * 1000 / 30, arrival_ns=i * 33333333 + 40000000) for i in range(count)]
    return r


def reference_offsets(rises, onsets):
    offsets = []
    for rise in rises:
        nearest = min(onsets, key=lambda a: abs(a - rise), default=None)
        if nearest is not None and abs(nearest - rise) < 0.4:
            offsets.append((nearest - rise) * 1000)
    return offsets


class FlashOffsetTests(unittest.TestCase):
    def test_boundaries_and_exceptional_times(self):
        rises = [0., .25, -.25, .125, 0., math.nan, math.inf, -math.inf]
        inside = math.nextafter(.4, 0.)
        for onsets in ([], [-.25, .25], [.25, -.25], [.4], [-.4], [inside], [-inside],
                       [.25, .25, .5], [math.nan, .1], [.1, math.nan, 0.], [-math.inf, .1, math.inf]):
            with self.subTest(onsets=onsets):
                self.assertEqual(media._flash_offsets(rises, onsets), reference_offsets(rises, onsets))

    def test_against_scan(self):
        rng = random.Random(1214)
        for _ in range(100):
            rises = [rng.randrange(-100, 100) / 16 for _ in range(rng.randrange(80))]
            onsets = [rng.randrange(-100, 100) / 16 for _ in range(rng.randrange(80))]
            for bursts in (sorted(onsets), onsets):
                self.assertEqual(media._flash_offsets(rises, bursts), reference_offsets(rises, bursts))


class MediaReuseTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / 'capture.flv'
        self.log = self.path.with_suffix('.jsonl')
        events = [{'level': 'light' if i % 2 else 'dark', 't_ns': i * 10**9} for i in range(4)]
        self.log.write_text('\n'.join(map(json.dumps, [HEADER, *events])))

    def test_sorted_skipped_and_unequal_counts(self):
        info = json.dumps({'format': {}, 'streams': [VIDEO, AUDIO]})
        for rows in ('2,K 0,K N/A,__ 1,__ 3,__', '1,__ N/A,K 0,K'):
            with self.subTest(rows=rows), patch.object(subprocess, 'check_output', side_effect=[info, rows]) as probe, \
                    patch.object(media, 'decode_gray', return_value=[bytes([v]) * media.GRID_W * media.GRID_H for v in (0, 255, 0)]), \
                    patch.object(subprocess, 'run', return_value=subprocess.CompletedProcess([], 0, b'')), \
                    patch.object(media, 'tone_onsets', return_value=[1.025]):
                result = media.av_offset(self.path, self.log)
                self.assertEqual(probe.call_count, 2)
                self.assertEqual(result['paired'], 1)
                self.assertEqual(result['offset_ms']['median'], 25)

    def test_missing_stream_and_malformed_probe(self):
        with patch.object(media, 'decode_gray') as decode:
            for streams in ([], [AUDIO], [VIDEO]):
                info = json.dumps({'format': {}, 'streams': streams})
                with patch.object(subprocess, 'check_output', side_effect=[info, '']):
                    self.assertEqual(media.av_offset(self.path, self.log), {'error': 'missing video or audio stream'})
            malformed = json.dumps({'format': {}, 'streams': [{}]})
            with patch.object(subprocess, 'check_output', return_value=malformed):
                with self.assertRaises(KeyError):
                    media.av_offset(self.path, self.log)
            with patch.object(subprocess, 'check_output', side_effect=[info, 'broken,K']):
                with self.assertRaises(ValueError):
                    media.av_offset(self.path, self.log)
            decode.assert_not_called()

    def test_error_order(self):
        self.log.unlink()
        with patch.object(media, 'probe_capture') as probe, patch.object(media, 'decode_gray', return_value=[]):
            with self.assertRaises(FileNotFoundError):
                media.av_offset(self.path, self.log)
            r = receiver(self.path, 29)
            self.assertEqual(r.latency(self.log, None), {'error': 'only 29 frames received'})
            probe.assert_not_called()
            r = receiver(self.path, 30)
            self.assertEqual(r.latency(self.log, None), {'error': 'decoded 0 frames but received 30'})

    @unittest.skipUnless(shutil.which(media.FFMPEG) and shutil.which(media.FFPROBE), 'requires FFmpeg')
    def test_real_capture_reuses_work_only_within_call(self):
        subprocess.run([media.FFMPEG, '-v', 'error', '-f', 'rawvideo', '-pix_fmt', 'gray', '-s', '320x180',
                        '-r', '30', '-i', '-', '-f', 'lavfi', '-i',
                        r'aevalsrc=if(lt(mod(t+1\,2)\,0.01)\,0.5*sin(2*PI*2000*t)\,0):s=48000:d=4',
                        '-c:v', 'libx264', '-threads', '2', '-pix_fmt', 'yuv420p', '-bf', '0', '-c:a', 'aac',
                        str(self.path)], input=(bytes([20]) * (320*180*30) + bytes([225]) * (320*180*30)) * 2,
                       check=True)
        r = receiver(self.path, 120)
        facts = media.facts(self.path)
        offset = media.av_offset(self.path, self.log)
        self.assertEqual(offset['paired'], 2)
        for combined in (False, True):
            with patch.object(subprocess, 'run', wraps=subprocess.run) as run, \
                    patch.object(media, 'levels', wraps=media.levels) as levels, \
                    patch.object(media, 'stimulus_log', wraps=media.stimulus_log) as log:
                parsed = None
                if combined:
                    capture = media.probe_capture(self.path)
                    parsed = media.stimulus_log(self.log)
                    self.assertEqual(media.capture_offset(capture, parsed[0]), offset)
                result = r.latency(self.log, None, parsed_stimulus=parsed)
                self.assertEqual(result['received'], facts)
                self.assertEqual(result['av_offset'], offset)
                analyses = 2 if combined else 1
                commands = [media.FFPROBE] * 2 + [media.FFMPEG] * 2
                self.assertEqual([c.args[0][0] for c in run.call_args_list], commands * analyses)
                self.assertEqual(levels.call_count, analyses)
                log.assert_called_once_with(self.log)


if __name__ == '__main__':
    unittest.main()
