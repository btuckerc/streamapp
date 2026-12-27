# Optional offline audio, brightness and packet checks

Both `bench/media.py` and `scripts/verify-media.py` use Python by default.
To opt in, set `STREAMAPP_TONES_LIB` before starting either tool to the
absolute path of your own trusted build. Unset it to disable acceleration.
The normal app build and Swift package have no dependency on this directory.

From the checkout root with Blood 0.0.24 or 0.0.23 on PATH, run these synthetic checks.
With burst detection on Linux x86-64 the 0.0.24 standalone build took
92,264 bytes versus 92,184 with 0.0.23. The shared five-project 0.0.24
library remained 161,896 bytes with the additional export.
The temporary directory can be removed after use.

```sh
unset STREAMAPP_TONES_LIB
python3 -I bench/tones/test_tones.py
python3 -I bench/tones/test_energy.py
python3 -I bench/tones/test_verify.py
python3 -I bench/tones/test_masked.py
python3 -IB bench/test_packet_times.py
python3 -IB bench/test_cadence.py
scratch=$(mktemp -d)
lib="$scratch/tones.so"
if [ "$(uname)" = Darwin ]; then lib="$scratch/tones.dylib"; fi
(
  cd bench/tones &&
  BLOOD_TOOLCHAIN=local blood --db "$scratch/db" build streamapp_tones \
    --release --opt z --emit cdylib -o "$lib"
)
export STREAMAPP_TONES_LIB="$lib"
python3 -I bench/tones/test_tones.py
python3 -I bench/tones/test_energy.py
python3 -I bench/tones/test_verify.py
python3 -I bench/tones/test_masked.py
python3 -IB bench/test_packet_times.py
python3 -IB bench/test_cadence.py
python3 -I bench/tones/test_tones.py --benchmark
```

For raw PCM with at least 512 complete windows the optional
`streamapp_bursts_v1` export takes f64 powers and a writable u64 edge
buffer, each followed by its length. It returns one plus the count of
written start/end indices (exclusive ends). Zero requests normal Python
grouping, including when the buffer is too small. A strict majority of
zeros gives an exact zero median, so the threshold is 2% of peak power.
Peaks at or below 1,000 produce no bursts. Python still computes the
centroids in their original order. Older libraries keep working.

The single-frequency Goertzel exports take an input pointer and u64 element count, an f64
coefficient, then an output pointer and u64 capacity. They return the number
of f64 powers written. Integer PCM uses complete nonoverlapping 96-sample
windows. Blood advances four independent windows together, keeping sample
order within each recurrence. Entirely silent blocks return zero directly.
Python skips individual silent windows for signed 16-bit PCM with a finite
float coefficient. Float PCM uses the entire buffer for each frequency. Python still
computes coefficients, amplitudes, thresholds, grouping and timestamps.

For RMS, `streamapp_energy_v1` takes the same float PCM and output arguments
without a coefficient. It writes one compensated sum of squares for nonempty
input. Python performs the division and square root. Only CPython 3.12–3.14
uses this export. Other runtimes, older libraries without this symbol and
nonfinite results use Python's original sum without affecting tone checks.

On the same CPython versions, verification prefers `streamapp_verify_v1`.
It takes three pointer and u64 length pairs for nonempty f32 PCM, three
f64 coefficients (440, 880 and 1500 Hz in order) and four f64 outputs.
It returns four on success, writing three powers and the compensated sum
of squares in one pass. Python normalizes the results. If unavailable or
invalid, verification uses the separate tone and RMS paths above.

For audio, native-endian Python arrays of signed 16-bit shorts or 32-bit floats
can use the native path. The capture analyzer also lends aligned, immutable
FFmpeg PCM bytes directly to the 16-bit kernel. It ignores any trailing
partial sample or window. The Python fallback converts up to 64 windows
at a time and skips silent blocks. Keep samples unchanged during calls. Missing libraries,
missing exports, failed thread entry, incorrect result counts and nonfinite
powers fall back to Python. Loading a shared library executes native code.
The wrapper cannot protect against a broken ABI behind matching symbol names.

For brightness, `streamapp_masked_v1` accepts three pointer and u64 length
pairs for contiguous grayscale bytes, u64 cell indices and u64 output sums.
Each complete 64 × 36 frame contributes one sum. Python computes the means
and threshold. Ordinary frame lists and older libraries use the Python path.
For at least 128 complete contiguous frames and an increasing mask, Python
reads the selected pixels directly with one reusable struct layout.

Capture analysis reads each FFmpeg output through a single pipe. Only
decoder diagnostics use a temporary file, with ordinary two-pipe capture
if that file cannot be created. The receiver releases the decoded grayscale
frames before decoding audio. An invisible stimulus still skips audio.

On Linux x86-64 with Python 3.13.17 the library was 79,896 bytes. Nine
interleaved trials gave median CPU times of 62.54 ms in Python and 6.85 ms
with Blood for 30 seconds of signed PCM, and 4.81 ms and 0.40 ms for
three frequencies over one second of float PCM. All 30 onsets and three
amplitudes matched exactly. Timings include per-call Python work, buffer
handling, thread entry and exit, and FFI. They exclude module and library
loading, fixture generation, decode, I/O and report serialization. Run the
parity checks before use on other targets, especially macOS, where this
build and floating-point behavior have not been verified.

For verification on Linux x86-64 with CPython 3.13.17 and Blood 0.0.23
(`--release --opt z`), adding the combined export increased library size
from 79,896 to 83,992 bytes. On 48,000 mono samples decoded from a synthetic
three-tone AAC fixture, median CPU time per audio report fell from 0.469 ms
with separate native calls to 0.143 ms combined (21 interleaved trials of
30 calls, excluding decode and serialization).

## Packet chronology

`streamapp_packets_v1` takes five pointer and u64 element-count pairs for
compact bytes, concatenated field keys, u8 stream IDs and f64 PTS and DTS
columns. It returns the row count plus one on success or zero on failure.
The decoder accepts one-digit stream IDs and signed timestamps with one
to nine whole digits and exactly six decimals. Integer microseconds fit
exactly in f64 before division. Each call covers at most 512 KiB ending
on a newline, with room for at most 10,280 rows. This bounds temporary
columns and Python conversions. The original FFprobe bytes and the PTS
lists used for sorting still scale with recording length.

For streams 0 and 1, two optional exports use the same pointer/count ABI.
`streamapp_split_pts_v1` takes the three decoded columns, two f64 output
columns each large enough for the entire chunk, two previous f64 DTS
values and six u64 counters. Initialize the last two arrays to zero once
per file. The counter pairs hold cumulative packet counts, cumulative
backward DTS counts and output lengths for this chunk. Success returns 1.
Python sorts each PTS list stably to retain signed zero order. For two or
more timestamps, `streamapp_pts_gaps_v1` takes the sorted f64 column and
one f64 output for the largest gap, returning the duplicate count plus one.
Packing the sorted list temporarily costs eight bytes per timestamp for
one stream at a time. Both exports return zero on failure.

Other stream layouts and older libraries retain the row decoder. Missing
decoders and rejected chunks (including N/A or unexpected stream IDs)
restart in the Python compact parser at byte zero. Invalid compact output
still triggers JSON. Tests include a generated FLV with FFmpeg and FFprobe.

On Linux x86-64 with Blood 0.0.23, 11 alternating trials after warmup
compared the native row decoder plus Python summary with the new exports.
For synthetic 60 fps H.264 and silent AAC in FLV, median CPU time fell
from 0.49 to 0.16 ms for 20 seconds and 63.41 to 20.64 ms for 48 loops
(102,672 rows). Including FFprobe, median wall times were 61.38 vs 60.45 ms
and 464.50 vs 407.21 ms respectively. All summaries matched Python.
The library grew from 88,088 to 92,184 bytes. macOS remains unverified.

### Capture cadence

For `probe_capture`, `streamapp_cadence_v1` takes three pointer and u64
length pairs for CSV bytes, f64 presentation times and f64 keyframe times.
Both output lengths equal the number of rows. It returns the keyframe count
plus one, or zero on failure. Only complete LF or CRLF rows with six-decimal
timestamps and flags `K_`, `K__`, `__` or `___` are accepted. Python sorts both
lists. Temporary native outputs cover at most 512 KiB of input per call.
A missing export or any rejected chunk restarts Python parsing from the
original CSV, preserving N/A handling and malformed-row errors.

For at least 256 timestamps the optional `streamapp_frame_gaps_v1` export
takes sorted f64 timestamps, the long-interval threshold in seconds, and
one u64 count and one f64 maximum as output slices. It returns the number
of eligible intervals plus one, or zero to retry in Python. Both paths
exclude intervals starting before the first second and avoid retaining
a list of deltas. The native input copy costs eight bytes per timestamp.
