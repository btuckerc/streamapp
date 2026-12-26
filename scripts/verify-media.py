#!/usr/bin/env python3
"""Verify actual media decode, timestamp continuity and selected fixture tones."""
import argparse
import array
import json
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bench'))
try:
    from packet_times import chronology as packet_chronology
    from tones import amplitude as tone_amplitude
    from tones.energy import rms
finally:
    sys.path.pop(0)

parser = argparse.ArgumentParser()
parser.add_argument('media')
parser.add_argument('--output', required=True)
parser.add_argument('--audio-at', type=float, default=1.0)
a = parser.parse_args()

def run(*args):
    return subprocess.check_output(args, stderr=subprocess.PIPE)

probe = json.loads(run('ffprobe', '-v', 'error', '-count_frames', '-show_streams', '-show_format', '-of', 'json', a.media))
chronology = packet_chronology(run, a.media, probe['streams'])
decode = subprocess.run(['ffmpeg', '-v', 'error', '-i', a.media, '-f', 'null', '-'], capture_output=True)
pcm = array.array('f')
pcm.frombytes(run('ffmpeg', '-v', 'error', '-ss', str(a.audio_at), '-i', a.media, '-t', '1', '-vn', '-ac', '1', '-ar', '48000', '-f', 'f32le', '-'))

def amplitude(frequency):
    return tone_amplitude(pcm, frequency)

result = {
    'media': a.media, 'probe': probe, 'chronology': chronology,
    'decode_exit': decode.returncode, 'decode_errors': decode.stderr.decode(),
    'audio_sample_at': a.audio_at, 'audio_samples': len(pcm),
    'audio_tone_amplitude': {str(f): amplitude(f) for f in (440, 880, 1500)},
    'audio_rms': rms(pcm),
}
Path(a.output).write_text(json.dumps(result, indent=2))
print(json.dumps({key: value for key, value in result.items() if key != 'probe'}, indent=2))
if decode.returncode or decode.stderr or any(value['backward_dts'] or value['duplicate_pts'] or not value['packets'] for value in chronology.values()):
    raise SystemExit(1)
