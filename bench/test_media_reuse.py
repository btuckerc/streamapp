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
    r.copy, r.error, r.audio = path, None, []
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

    def test_short_probe_selects_first_video_and_sorts_pts_and_keys(self):
        streams = [dict(AUDIO, index=0), dict(VIDEO, index=1), dict(VIDEO, index=2)]
        packets = [
            {'stream_index': 0, 'pts_time': '7', 'flags': 'K_'},
            {'stream_index': 2, 'pts_time': '3', 'flags': 'K_'},
            {'stream_index': 1, 'flags': 'K_'},
            {'stream_index': 1, 'pts_time': '2', 'flags': 'K_'},
            {'stream_index': 1, 'pts_time': '1', 'flags': '__'},
            {'stream_index': 1, 'pts_time': '0', 'flags': 'K_'},
        ]
        info = {'streams': streams, 'format': {}}
        with patch.object(subprocess, 'check_output', side_effect=[json.dumps(info), b'2,K_ 1,__ 0,K_']):
            expected = media.probe_capture(self.path)
        with patch.object(media, 'MAX_PROBE_PACKETS', len(packets)), patch.object(
                subprocess, 'check_output', return_value=json.dumps(dict(info, packets=packets))) as probe:
            self.assertEqual(media.probe_capture(self.path, short=True), expected)
            probe.assert_called_once()
            self.assertIn('%+#7', probe.call_args.args[0])

    def test_short_probe_restarts_on_overflow_or_bad_packet_layout(self):
        info = {'streams': [dict(VIDEO, index=0)], 'format': {}}
        for trial in (subprocess.CalledProcessError(1, 'ffprobe'), b'{', json.dumps(info),
                      json.dumps(dict(info, packets=[{'bad': 1}])),
                      json.dumps(dict(info, packets=[{}] * 3))):
            with self.subTest(trial=trial), patch.object(media, 'MAX_PROBE_PACKETS', 2), patch.object(
                    subprocess, 'check_output', side_effect=[trial, json.dumps(info), b'1,K_ 0,__']) as probe:
                self.assertEqual(media.probe_capture(self.path, short=True).times, [0., 1.])
                self.assertEqual(probe.call_count, 3)

    def test_large_receiver_uses_video_only_packet_scan(self):
        r = receiver(self.path, 100)
        r.audio = [(0, 0)] * media.MAX_PROBE_PACKETS
        with patch.object(media, 'probe_capture') as probe, patch.object(media, 'decode_gray', return_value=[]):
            r.latency(self.log, None)
            probe.assert_called_once_with(self.path, short=False)

    def test_mask_includes_boundary_centres_in_row_order(self):
        header = {'screen': {'w': 64, 'h': 36}, 'rect': [27, 13, 10, 10]}
        # A six-cell square centred at (32, 18) in the 64 x 36 grid.
        self.assertEqual(media.mask(header, 640, 360),
                         [64 * r + c for r in range(15, 21) for c in range(29, 35)])
        header['rect'] = [27.5, 13.5, 10, 10]
        self.assertEqual(media.mask(header, 640, 360),
                         [64 * r + c for r in range(15, 22) for c in range(29, 36)])
        header['rect'] = [-100, -100, 1, 1]
        with self.assertRaisesRegex(ValueError, 'no grid cells'):
            media.mask(header, 640, 360)

    def test_decoder_diagnostics_and_unavailable_temporary_directory(self):
        command = [sys.executable, '-c',
                   'import sys; sys.stderr.buffer.write(b"E" * 200000); '
                   'sys.stdout.buffer.write(b"partial"); sys.exit(7)']
        for unavailable in (False, True):
            with self.subTest(unavailable=unavailable), patch.object(
                    media.tempfile, 'TemporaryFile', wraps=tempfile.TemporaryFile,
                    side_effect=OSError if unavailable else None):
                with self.assertRaises(subprocess.CalledProcessError) as raised:
                    media._decode(command)
                self.assertEqual(raised.exception.cmd, command)
                self.assertEqual(raised.exception.returncode, 7)
                self.assertEqual(raised.exception.stderr, b'E' * 200000)
                self.assertEqual(raised.exception.output, b'partial')

    def test_invisible_stimulus_skips_audio_decode(self):
        capture = media.Capture(self.path, {'video': VIDEO, 'audio': AUDIO}, [0, 1])
        with patch.object(media, '_decode') as decode:
            self.assertEqual(media.capture_offset(capture, HEADER, ([90, 90], None)),
                             {'error': 'stimulus square not visible in video'})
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
                standalone = [media.FFPROBE] * 2 + [media.FFMPEG] * 2
                received = [media.FFPROBE] + [media.FFMPEG] * 2
                commands = standalone + received if combined else received
                self.assertEqual([c.args[0][0] for c in run.call_args_list], commands)
                self.assertEqual(levels.call_count, analyses)
                log.assert_called_once_with(self.log)


if __name__ == '__main__':
    unittest.main()
