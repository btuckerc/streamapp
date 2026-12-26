"""Run with python3 -IB bench/test_packet_times.py."""
import json
from pathlib import Path
import random
import shutil
import tempfile
import subprocess
import sys
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import packet_times
from packet_times import chronology
import tones
from tones import packets


def reference(streams, rows):
    result = {}
    for stream in streams:
        selected = [p for p in rows if p['stream_index'] == stream['index']]
        pts = sorted(float(p['pts_time']) for p in selected if 'pts_time' in p)
        dts = [float(p['dts_time']) for p in selected if 'dts_time' in p]
        result[stream['codec_type']] = {
            'packets': len(selected), 'first_pts': pts[0] if pts else None, 'last_pts': pts[-1] if pts else None,
            'backward_dts': sum(b < a for a, b in zip(dts, dts[1:])),
            'duplicate_pts': len(pts) - len(set(pts)),
            'max_pts_gap': max((b - a for a, b in zip(pts, pts[1:])), default=0),
        }
    return result


class PacketTimes(unittest.TestCase):
    streams = [{'index': 0, 'codec_type': 'video'}, {'index': 2, 'codec_type': 'audio'}]

    def test_packet_order_missing_timestamps_and_repeated_stream_types(self):
        rng = random.Random(26)
        for i in range(100):
            streams = self.streams + ([{'index': 3, 'codec_type': 'audio'}] if i % 2 else [])
            rows, compact = [], []
            for _ in range(rng.randrange(100)):
                index = rng.randrange(4)
                row = {'stream_index': index}
                for key in ('pts_time', 'dts_time'):
                    if rng.randrange(4):
                        row[key] = f'{rng.randrange(-10, 10) / 10:.6f}'
                rows.append(row)
                compact.append(f"stream_index={index}|pts_time={row.get('pts_time', 'N/A')}|dts_time={row.get('dts_time', 'N/A')}")
            run = Mock(return_value=('|\r\n\r\n'.join(compact) + '\r\n').encode())
            self.assertEqual(json.dumps(chronology(run, 'clip', streams)), json.dumps(reference(streams, rows)))
            run.assert_called_once()

    def test_unexpected_format_restarts_with_json(self):
        rows = [{'stream_index': 0, 'dts_time': '0.2'}, {'stream_index': 0, 'pts_time': '0.1'}]
        for raw in (b'stream_index=0|pts_time=0.1|dts_time=0.2\nside_data_type=unknown\n',
                    b'stream_index=0|dts_time=0.1|pts_time=0.2\n',
                    b'stream_index=0|pts_time=0.1|dts_time=0.2', subprocess.CalledProcessError(1, 'ffprobe')):
            run = Mock(side_effect=[raw, json.dumps({'packets': rows}).encode()])
            self.assertEqual(chronology(run, 'file', self.streams), reference(self.streams, rows))
            self.assertEqual(run.call_args.args[-2:], ('json', 'file'))

    def test_failed_json_probe_still_raises(self):
        run = Mock(side_effect=subprocess.CalledProcessError(1, 'ffprobe'))
        with self.assertRaises(subprocess.CalledProcessError):
            chronology(run, 'missing', self.streams)


class PacketDecoder(unittest.TestCase):
    row = b'stream_index=0|pts_time=-0.000000|dts_time=999999999.999999|\r\n'
    native = hasattr(tones._library, 'streamapp_packets_v1')
    summary = hasattr(tones._library, 'streamapp_split_pts_v1')
    pair = [{'index': 1, 'codec_type': 'audio'}, {'index': 0, 'codec_type': 'video'}]

    def test_old_or_missing_library(self):
        for library in (None, object()):
            with patch.object(tones, '_library', library):
                self.assertIsNone(packets.decode(self.row))
                self.assertEqual(chronology(Mock(return_value=self.row), 'clip',
                                            PacketTimes.streams)['video']['packets'], 1)

    @unittest.skipUnless(native and shutil.which('ffmpeg') and shutil.which('ffprobe'),
                         'requires packet export and FFmpeg tools')
    def test_ffprobe_on_generated_flv(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'fixture.flv'
            subprocess.run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'color=s=64x64:r=30',
                            '-f', 'lavfi', '-i', 'anullsrc=r=48000', '-t', '1',
                            '-c:v', 'flv', '-c:a', 'aac', path], check=True)
            streams = [{'index': 0, 'codec_type': 'video'}, {'index': 1, 'codec_type': 'audio'}]

            def probe(*args):
                return subprocess.check_output(args)

            with patch.object(packet_times, '_compact', side_effect=AssertionError):
                actual = chronology(probe, path, streams)
            if self.summary:
                with patch.object(packets, 'decode', side_effect=AssertionError), \
                        patch.object(packet_times, '_compact', side_effect=AssertionError), \
                        patch.object(packets, '_CHUNK', 512):
                    self.assertEqual(chronology(probe, path, streams), actual)
            rows = json.loads(probe('ffprobe', '-v', 'error', '-show_packets', '-show_entries',
                                    'packet=stream_index,pts_time,dts_time', '-of', 'json', path))['packets']
            self.assertEqual(actual, reference(streams, rows))

    @unittest.skipUnless(summary, 'requires packet summary exports')
    def test_stable_zero_duplicates_empty_tracks_and_chunk_boundaries(self):
        zero = b'stream_index=0|pts_time=0.000000|dts_time=0.000000\n'
        negative = zero.replace(b'pts_time=0', b'pts_time=-0')
        audio = zero.replace(b'index=0', b'index=1')
        earlier = audio.replace(b'dts_time=0', b'dts_time=-1')
        for raw in (b'\n', zero, zero + negative, negative + zero, zero * 100,
                    zero + audio + negative + earlier + zero + earlier,
                    audio + zero + earlier + zero.replace(b'pts_time=0', b'pts_time=-1')):
            expected = packet_times._summarize(self.pair, packet_times._compact(raw))
            with patch.object(packets, '_CHUNK', len(negative)):
                self.assertEqual(json.dumps(packets.summarize(raw, self.pair)), json.dumps(expected))

    @unittest.skipUnless(summary, 'requires packet summary exports')
    def test_mixed_streams_match_python_exactly(self):
        rng = random.Random(26)
        raw = b''.join(
            b'stream_index=%d|pts_time=%d.%06d|dts_time=%d.000000|\r\n\n' %
            (rng.randrange(2), rng.randrange(-3, 4), rng.randrange(10), rng.randrange(-10, 10))
            for _ in range(20000))
        for streams in (self.pair, [self.pair[0], dict(index=0, codec_type='audio')]):
            expected = packet_times._summarize(streams, packet_times._compact(raw))
            self.assertEqual(json.dumps(packets.summarize(raw, streams)), json.dumps(expected))

    @unittest.skipUnless(summary, 'requires packet summary exports')
    def test_late_summary_rejection_restarts_at_first_byte(self):
        for last in (self.row.replace(b'index=0', b'index=2'), self.row.replace(b'-0.000000', b'N/A')):
            raw = self.row * 2 + last
            expected = packet_times._summarize(self.pair, packet_times._compact(raw))
            with patch.object(packets, '_CHUNK', len(self.row)):
                with self.assertRaises(packets.UnsupportedPackets):
                    packets.summarize(raw, self.pair)
                run = Mock(return_value=raw)
                self.assertEqual(json.dumps(chronology(run, 'clip', self.pair)), json.dumps(expected))
                run.assert_called_once()

    @unittest.skipUnless(summary, 'requires packet summary exports')
    def test_invalid_split_capacity_and_return_counts(self):
        import ctypes as c
        lib = tones._library
        packets.summarize(self.row, self.pair)  # Configure FFI signatures.
        ids = (c.c_ubyte * 1)()
        pts, dts, first, second = [(c.c_double * 1)() for _ in range(4)]
        previous, state = (c.c_double * 2)(), (c.c_uint64 * 6)()
        for a, b in ((0, 1), (1, 0)):
            self.assertEqual(packets._call(lib, lib.streamapp_split_pts_v1, ids, 1, pts, 1,
                                           dts, 1, first, a, second, b, previous, 2, state, 6), 0)
        for name, count in (('streamapp_split_pts_v1', 1), ('streamapp_pts_gaps_v1', 3)):
            with patch.object(lib, name, return_value=count), self.assertRaises(packets.UnsupportedPackets):
                packets.summarize(self.row * 2, self.pair)

    def test_failed_entry_and_invalid_count(self):
        for status in (1, 0):
            lib = Mock()
            lib.blood_thread_enter.return_value = status
            lib.streamapp_packets_v1.return_value = 3
            with patch.object(tones, '_library', lib), self.assertRaises(packets.UnsupportedPackets):
                list(packets.decode(self.row))
            self.assertEqual(lib.blood_thread_leave.call_count, 1 - status)

    @unittest.skipUnless(native, 'requires packet export')
    def test_exact_conversion(self):
        rng = random.Random(42)
        raw = self.row + b'\r\n' + b''.join(
            b'stream_index=9|pts_time=%d.%06d|dts_time=-0.%06d\n' %
            (rng.randrange(10**9), rng.randrange(10**6), rng.randrange(10**6))
            for _ in range(20000))
        self.assertEqual(list(packets.decode(raw)), list(packet_times._compact(raw)))
        self.assertEqual(next(packets.decode(raw))[1].hex(), (-0.0).hex())

    @unittest.skipUnless(native, 'requires packet export')
    def test_reject_truncations_and_mutations(self):
        for bad in (self.row.replace(b'index=0', b'index=10'), self.row + b'\x00\n',
                    self.row.replace(b'pts_time', b'dts_time')):
            with self.assertRaises(packets.UnsupportedPackets):
                list(packets.decode(bad))
        for i in range(len(self.row)):
            for bad in (self.row[:i], self.row[:i] + b'x' + self.row[i+1:]):
                if bad == self.row or not bad:
                    continue
                with self.subTest(bad=bad), self.assertRaises(packets.UnsupportedPackets):
                    list(packets.decode(self.row + bad))

    @unittest.skipUnless(native, 'requires packet export')
    def test_late_failure_restarts_entire_summary(self):
        with patch.object(packets, '_CHUNK', 100):
            for stamp in (b'N/A', b'1.2', b'1.1234567', b'1000000000.000000'):
                raw = self.row + self.row.replace(b'-0.000000', stamp)
                with self.assertRaises(packets.UnsupportedPackets):
                    list(packets.decode(raw))
                run = Mock(return_value=raw)
                with patch.object(packet_times, '_compact', wraps=packet_times._compact) as compact:
                    result = chronology(run, 'clip', PacketTimes.streams)
                    compact.assert_called_once_with(raw)
                self.assertEqual(result['video']['packets'], 2)
                run.assert_called_once()
            run = Mock(side_effect=[self.row + self.row[:-1], b'{"packets":[]}'])
            self.assertEqual(chronology(run, 'clip', PacketTimes.streams)['video']['packets'], 0)
            self.assertEqual(run.call_args.args[-2:], ('json', 'clip'))


if __name__ == '__main__':
    unittest.main()
