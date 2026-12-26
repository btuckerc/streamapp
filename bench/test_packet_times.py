"""Run with python3 -IB bench/test_packet_times.py."""
import json
from pathlib import Path
import random
import subprocess
import sys
import unittest
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
from packet_times import chronology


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


if __name__ == '__main__':
    unittest.main()
