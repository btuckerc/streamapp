"""Media measurement shared by bench/run.py; app-agnostic (only files and the stimulus log).

- `facts(path)`: container/stream facts plus video cadence from packet timestamps (no decode).
- `av_offset(path, stimulus)`: tone-burst onset minus dark→light video transition, per flip.
- Stimulus helpers used by bench/rtmp.py for glass→receiver latency.
"""
import array, json, math, shutil, statistics, subprocess, tempfile, time
from bisect import bisect_left
from collections import defaultdict
from collections.abc import Sequence
from operator import itemgetter
from pathlib import Path
from typing import NamedTuple

if __package__:
    from .tones import BurstRanges, cadence, pcm_window_powers, window_powers
    from .tones.masked import GrayFrames, masked_means, packed_means
else:
    import sys
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    try:
        from tones import BurstRanges, cadence, pcm_window_powers, window_powers
        from tones.masked import GrayFrames, masked_means, packed_means
    finally:
        sys.path.pop(0)

FFMPEG = shutil.which('ffmpeg') or '/opt/homebrew/bin/ffmpeg'
FFPROBE = shutil.which('ffprobe') or '/opt/homebrew/bin/ffprobe'
GRID_W, GRID_H = 64, 36          # luminance grid the stimulus is detected on
TONE_WINDOW = 96                 # 2 ms at 48 kHz; Goertzel window for the 2 kHz burst
RTMP_PORT = 19351


def now_ns() -> int:
    return time.clock_gettime_ns(time.CLOCK_UPTIME_RAW)


def summary(values: list[float]) -> dict | None:
    if not values: return None
    ordered = sorted(values)
    return {'n': len(ordered), 'median': round(statistics.median(ordered), 2),
            'p95': round(ordered[min(len(ordered) - 1, math.ceil(0.95 * len(ordered)) - 1)], 2),
            'min': round(ordered[0], 2), 'max': round(ordered[-1], 2)}


class Capture(NamedTuple):
    """Probe results for one analysis of a completed file."""
    path: Path
    info: dict
    times: list[float]


def facts(path: Path) -> dict:
    return probe_capture(path).info


_ENTRIES = ('format=duration,size,bit_rate:stream=index,codec_type,codec_name,profile,width,height,pix_fmt,'
            'color_space,r_frame_rate,has_b_frames,sample_rate,channels,bit_rate,start_time')
MAX_PROBE_PACKETS = 4096


def _short_probe(path):
    """Collect metadata and cadence together, rejecting any truncated packet list."""
    # FFprobe emits the packet array before stream metadata. Retain only
    # timestamps by stream as JSON is decoded, then select the first video.
    times, keys = defaultdict(list), defaultdict(list)

    def collect(obj):
        if 'stream_index' not in obj:
            return obj
        if 'pts_time' in obj:
            index = obj['stream_index']
            ts = float(obj['pts_time'])
            times[index].append(ts)
            if 'K' in obj['flags']:
                keys[index].append(ts)
        return None

    try:
        # One extra packet distinguishes a complete report from a truncated one.
        raw = subprocess.check_output([
            FFPROBE, '-v', 'error', '-read_intervals', f'%+#{MAX_PROBE_PACKETS + 1}',
            '-show_entries', _ENTRIES + ':packet=stream_index,pts_time,flags:packet_side_data=',
            '-of', 'json=compact=1', str(path)], stderr=subprocess.PIPE)
        info = json.loads(raw, object_hook=collect)
        if not isinstance(info, dict) or not isinstance(info.get('format'), dict):
            return None
        packets = info['packets']
        if (not isinstance(packets, list) or len(packets) > MAX_PROBE_PACKETS
                or any(p is not None for p in packets)):
            return None
        del info['packets']
        video = next((s['index'] for s in info['streams'] if s['codec_type'] == 'video'), None)
        return info, sorted(times[video]), sorted(keys[video])
    except (subprocess.CalledProcessError, KeyError, TypeError, ValueError):
        # Older FFprobe versions may not accept this field selection.
        return None


def probe_capture(path: Path, *, short=False) -> Capture:
    combined = _short_probe(path) if short else None
    if combined is not None:
        info, pts, keys = combined
    else:
        info = json.loads(subprocess.check_output([FFPROBE, '-v', 'error', '-show_entries',
                                                  _ENTRIES, '-of', 'json', str(path)]))
        pts = []
    video = next((s for s in info['streams'] if s['codec_type'] == 'video'), None)
    audio = next((s for s in info['streams'] if s['codec_type'] == 'audio'), None)
    result = {'bytes': int(info['format'].get('size', 0)), 'duration_s': float(info['format'].get('duration', 0)),
              'bit_rate': int(info['format'].get('bit_rate', 0) or 0), 'video': video, 'audio': audio}
    if video:
        if combined is None:
            rows = subprocess.check_output([FFPROBE, '-v', 'error', '-select_streams', 'v:0', '-show_entries',
                                            'packet=pts_time,flags', '-of', 'csv=p=0', str(path)])
            pts, keys = cadence.parse(rows)
        num, den = (int(x) for x in video['r_frame_rate'].split('/'))
        period = den / num
        # Steady-state cadence skips the first second (the first frame interval is a start-up artifact).
        gaps, largest = cadence.frame_gaps(pts, period)
        span = pts[-1] - pts[0] + period if pts else 0
        result['cadence'] = {
            'frames': len(pts), 'nominal_fps': num / den, 'effective_fps': round(len(pts) / span, 3) if span else 0,
            'first_interval_ms': round((pts[1] - pts[0]) * 1000, 1) if len(pts) > 1 else None,
            'gaps_over_1_5_frames': gaps,
            'max_gap_ms': round(largest * 1000, 1) if largest is not None else None,
            'keyframe_interval_s': round(statistics.median(b - a for a, b in zip(keys, keys[1:])), 3) if len(keys) > 1 else None,
        }
    return Capture(path, result, pts)


def stimulus_log(path: Path) -> tuple[dict, list[dict]]:
    lines = [json.loads(l) for l in path.read_text().splitlines() if l.strip()]
    return lines[0], lines[1:]


def mask(header: dict, width: int, height: int) -> list[int]:
    """Grid cells inside the central 60% of the stimulus square, assuming the display is fitted and
    centred in the output frame (true for both apps' main-display capture)."""
    sw, sh = header['screen']['w'], header['screen']['h']
    x, y, w, h = header['rect']
    scale = min(width / sw, height / sh)
    ox, oy = (width - sw * scale) / 2, (height - sh * scale) / 2
    cx, cy = ox + (x + w / 2) * scale, oy + (y + h / 2) * scale
    half = 0.3 * w * scale
    gx, gy = GRID_W / width, GRID_H / height
    # Horizontal membership is identical on every row. Keep centre
    # comparisons in display coordinates, including cells on the boundary.
    columns = [c for c in range(GRID_W) if abs((c + 0.5) / gx - cx) <= half]
    cells = [r * GRID_W + c for r in range(GRID_H)
             if columns and abs((r + 0.5) / gy - cy) <= half for c in columns]
    if not cells: raise ValueError('stimulus square maps to no grid cells')
    return cells


def levels(frames: Sequence[bytes], cells: list[int]) -> tuple[list[float], float | None]:
    """Mean masked luminance per frame and the light/dark threshold (None if the square is not visible)."""
    means = masked_means(frames, cells)
    if means is None:
        means = packed_means(frames, cells)
    if means is None:
        if type(cells) not in (list, tuple, range) or not cells:
            # Keep lazy iteration and errors for empty or nonstandard masks.
            means = [sum(f[i] for i in cells) / len(cells) for f in frames]
        else:
            count = len(cells)
            select = itemgetter(*cells)
            if count == 1:
                means = [select(f) / count for f in frames]
            else:
                means = [sum(select(f)) / count for f in frames]
    if not means: return means, None
    low, high = min(means), max(means)
    return means, ((low + high) / 2 if high - low >= 60 else None)


def _decode(command):
    # With a single pipe, subprocess can read stdout directly instead of
    # retaining all the chunks while joining them. Only diagnostics go to
    # the temporary file, so a verbose decoder cannot block on stderr.
    try:
        errors = tempfile.TemporaryFile()
    except OSError:
        return subprocess.run(command, capture_output=True, check=True).stdout
    with errors:
        try:
            return subprocess.run(command, stdout=subprocess.PIPE, stderr=errors, check=True).stdout
        except subprocess.CalledProcessError as exc:
            errors.seek(0)
            exc.stderr = errors.read()
            raise


def decode_gray(path: Path) -> GrayFrames:
    raw = _decode([FFMPEG, '-v', 'error', '-i', str(path), '-map', '0:v:0', '-fps_mode', 'passthrough',
                   '-vf', f'scale={GRID_W}:{GRID_H}:flags=area,format=gray', '-f', 'rawvideo', '-'])
    return GrayFrames(raw, GRID_W * GRID_H)


def _burst_onset(power, first, end, rate):
    group = range(first, end)
    total = sum(power[k] for k in group)
    centre = sum((k + 0.5) * power[k] for k in group) / total * TONE_WINDOW / rate
    return centre - 0.005  # 10 ms Hann burst: its energy centroid is 5 ms after onset


def tone_onsets(samples: array.array | bytes, rate: int = 48_000, *, raw_pcm: bool = False) -> list[float]:
    """2 kHz burst times in seconds. raw_pcm selects FFmpeg's signed 16-bit bytes."""
    coeff = 2 * math.cos(2 * math.pi * 2000 / rate)
    power = (pcm_window_powers(samples, coeff, bursts=True) if raw_pcm
             else window_powers(samples, coeff, TONE_WINDOW))
    if isinstance(power, BurstRanges):
        return [_burst_onset(power.powers, i, j, rate) for i, j in power.ranges]
    if not power: return []
    peak = max(power)
    if peak <= 1e3: return []
    # A strict majority of zero windows fixes both middle ranks at zero.
    mostly_silent = power[0] == 0.0 and power.count(0.0) > len(power) // 2
    floor = 0.0 if mostly_silent else statistics.median(power)
    if peak <= floor * 100: return []
    threshold = max(peak * 0.02, floor * 20)
    onsets, j = [], 0
    for i, value in enumerate(power):
        if value < threshold or i < j: continue
        j = i + 1
        while j < len(power) and power[j] >= threshold: j += 1
        onsets.append(_burst_onset(power, i, j, rate))
    return onsets


def av_offset(path: Path, stimulus: Path) -> dict:
    """Audio minus video time for each dark→light flip within one file (positive: audio late).
    Video transitions are quantised to the 33 ms capture interval; the stimulus's own audio output
    latency is a constant shared by every app, so compare apps rather than reading absolutes."""
    header, _ = stimulus_log(stimulus)
    return capture_offset(probe_capture(path), header)


def capture_offset(capture: Capture, header: dict,
                   measured: tuple[list[float], float | None] | None = None) -> dict:
    """Reuse receiver luminance measurements when latency was measured on this capture."""
    path, info, times = capture
    video, audio = info['video'], info['audio']
    if not video or not audio: return {'error': 'missing video or audio stream'}
    if measured is None:
        measured = levels(decode_gray(path), mask(header, video['width'], video['height']))
    means, threshold = measured
    if threshold is None: return {'error': 'stimulus square not visible in video'}
    rises = [times[i] for i in range(1, min(len(times), len(means))) if means[i - 1] < threshold <= means[i]]
    pcm = _decode([FFMPEG, '-v', 'error', '-i', str(path), '-map', '0:a:0', '-ac', '1', '-ar', '48000',
                   '-f', 's16le', '-'])
    start = float(audio.get('start_time') or 0)
    onsets = [start + t for t in tone_onsets(pcm, raw_pcm=True)]
    result = {'video_flips': len(rises), 'tone_bursts': len(onsets)}
    if len(onsets) > len(rises) * 1.5 + 2:  # other 2 kHz content (e.g. background playback) makes pairing meaningless
        return {**result, 'error': 'captured audio has 2 kHz bursts that the stimulus did not play'}
    offsets = _flash_offsets(rises, onsets)
    return {**result, 'paired': len(offsets), 'offset_ms': summary(offsets)}


def _flash_offsets(rises: list[float], onsets: list[float]) -> list[float]:
    """Match each flash independently, so multiple flashes can use the same burst."""
    if not onsets:
        return []
    ordered = all(math.isfinite(t) and (i == 0 or onsets[i - 1] <= t)
                  for i, t in enumerate(onsets))
    offsets = []
    for rise in rises:
        if ordered:
            i = bisect_left(onsets, rise)
            # The first minimum wins, including a tie across the insertion point.
            if i and (i == len(onsets) or rise - onsets[i - 1] <= onsets[i] - rise):
                i -= 1
            nearest = onsets[i]
        else:
            nearest = min(onsets, key=lambda a: abs(a - rise))
        delta = nearest - rise
        if abs(delta) < 0.4:
            offsets.append(delta * 1000)
    return offsets
