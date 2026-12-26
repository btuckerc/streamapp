"""Collect per-stream packet timing for scripts/verify-media.py."""
import io
import json
import re
import subprocess

if __package__:
    from .tones import packets as native_packets
else:
    from tones import packets as native_packets

# Key names make an unexpected field order detectable. Some muxers emit an
# empty final section for packet side data, followed by a blank line.
_PACKET = re.compile(
    rb'stream_index=([0-9]+)\|pts_time=(-?[0-9]+\.[0-9]+|N/A)'
    rb'\|dts_time=(-?[0-9]+\.[0-9]+|N/A)\|?'
)


def _compact(raw):
    if raw and not raw.endswith(b'\n'):
        raise ValueError('incomplete FFprobe output')
    for line in io.BytesIO(raw):
        line = line.rstrip(b'\r\n')
        if not line:
            continue
        match = _PACKET.fullmatch(line)
        if not match:
            raise ValueError('unexpected FFprobe packet fields')
        index, pts, dts = match.groups()
        yield int(index), None if pts == b'N/A' else float(pts), None if dts == b'N/A' else float(dts)


def _summarize(streams, packets):
    times = {s['index']: [] for s in streams}
    counts, previous, backwards = {}, {}, {}
    for index, pts, dts in packets:
        if index not in times:
            continue
        counts[index] = counts.get(index, 0) + 1
        if pts is not None:
            times[index].append(pts)
        if dts is not None:
            if index in previous and dts < previous[index]:
                backwards[index] = backwards.get(index, 0) + 1
            previous[index] = dts

    result = {}
    for stream in streams:
        index = stream['index']
        pts = times[index]
        pts.sort()
        duplicates = 0
        largest = 0
        for i in range(1, len(pts)):
            gap = pts[i] - pts[i - 1]
            if gap == 0:
                duplicates += 1
            if i == 1 or gap > largest:
                largest = gap
        result[stream['codec_type']] = {
            'packets': counts.get(index, 0), 'first_pts': pts[0] if pts else None,
            'last_pts': pts[-1] if pts else None, 'backward_dts': backwards.get(index, 0),
            'duplicate_pts': duplicates, 'max_pts_gap': largest,
        }
    return result


def chronology(run, path, streams):
    args = ('ffprobe', '-v', 'error', '-show_packets', '-show_entries')
    try:
        raw = run(*args, 'packet=stream_index,pts_time,dts_time:packet_side_data=',
                  '-of', 'compact=p=0:nk=0', path)
        try:
            result = native_packets.summarize(raw, streams)
            if result is not None:
                return result
            packets = native_packets.decode(raw)
            if packets is not None:
                return _summarize(streams, packets)
        except native_packets.UnsupportedPackets:
            # Even a late failure invalidates every previously decoded row.
            pass
        return _summarize(streams, _compact(raw))
    except (ValueError, subprocess.CalledProcessError):
        # Restart from scratch if the installed FFprobe uses a different layout.
        pass
    rows = json.loads(run(*args, 'packet=stream_index,pts_time,dts_time', '-of', 'json', path))['packets']
    return _summarize(streams, (
        (p['stream_index'], float(p['pts_time']) if 'pts_time' in p else None,
         float(p['dts_time']) if 'dts_time' in p else None) for p in rows
    ))
