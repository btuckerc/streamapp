"""Optional Goertzel kernels for offline checks. See README.md for the ABI."""
import array
import math
import os
from typing import NamedTuple


def _load(path):
    if not path or not os.path.isabs(path):
        return None
    try:
        import ctypes as c
        lib = c.CDLL(path)
        lib.blood_thread_enter.argtypes = []
        lib.blood_thread_enter.restype = c.c_int
        lib.blood_thread_leave.argtypes = []
        lib.blood_thread_leave.restype = None
        for fn in (lib.streamapp_windows_v1, lib.streamapp_power_v1):
            fn.argtypes = [c.c_void_p, c.c_uint64, c.c_double, c.c_void_p, c.c_uint64]
            fn.restype = c.c_uint64
        return lib
    except (ImportError, OSError, AttributeError, ValueError):
        return None


_library = _load(os.environ.get('STREAMAPP_TONES_LIB'))


def _calculate(samples, coefficient, windows):
    lib = _library
    if lib is None or type(samples) is not array.array or not samples:
        return None
    expected = ('h', 2) if windows else ('f', 4)
    if (samples.typecode, samples.itemsize) != expected or not math.isfinite(coefficient):
        return None

    import ctypes as c
    # Pin the input while ctypes releases the GIL. The output is private.
    source = c.c_char.from_buffer(samples)
    return _run(lib, c.byref(source), len(samples), coefficient, windows)


class BurstRanges(NamedTuple):
    powers: object
    ranges: list[tuple[int, int]]


def _bursts(lib, powers):
    """Called on an entered Blood thread with a private power buffer."""
    import ctypes as c
    fn = getattr(lib, 'streamapp_bursts_v1', None)
    if fn is None:
        return None
    fn.argtypes = [c.c_void_p, c.c_uint64, c.c_void_p, c.c_uint64]
    fn.restype = c.c_uint64
    # Allow one burst per 64 windows. Dense audio uses the normal path.
    edges = (c.c_uint64 * max(16, len(powers) // 32))()
    used = fn(powers, len(powers), edges, len(edges)) - 1
    if used < 0 or used > len(edges) or used % 2:
        return None
    ranges = []
    for i in range(0, used, 2):
        start, end = edges[i], edges[i + 1]
        if not start < end <= len(powers) or (ranges and start <= ranges[-1][1]):
            return None
        ranges.append((start, end))
    return BurstRanges(powers, ranges)


def _run(lib, source, size, coefficient, windows, *, bursts=False):
    import ctypes as c
    count = size // 96 if windows else 1
    if not count:
        return []
    output = (c.c_double * count)()
    fn = lib.streamapp_windows_v1 if windows else lib.streamapp_power_v1
    if lib.blood_thread_enter() != 0:
        return None
    try:
        written = fn(source, size, coefficient, output, count)
        if written == count and bursts and count >= 512:
            sparse = _bursts(lib, output)
            if sparse is not None:
                return sparse
    finally:
        lib.blood_thread_leave()
    if written != count:
        return None
    values = output[:]
    return values if all(map(math.isfinite, values)) else None


_SILENCE = array.array('h', [0]) * 96
_BLOCK_WINDOWS = 64
_ZERO_BLOCK = bytes(2 * 96 * _BLOCK_WINDOWS)


def pcm_window_powers(pcm: bytes, coefficient: float, *, bursts=False):
    """Return complete 96-sample powers, or BurstRanges when requested and available."""
    size = len(pcm) // 2
    if size < 96:
        return []
    lib = _library
    finite = math.isfinite(coefficient)
    if lib is not None and type(pcm) is bytes and finite:
        import ctypes as c
        # Borrow immutable bytes for the synchronous call. Embedded zeros
        # are samples, not terminators. The ABI takes an explicit length.
        source = c.c_char_p(pcm)
        if c.cast(source, c.c_void_p).value % c.alignment(c.c_int16) == 0:
            values = _run(lib, source, size, coefficient, True, bursts=bursts)
            if values is not None:
                return values

    # Bound the Python conversion, and skip full blocks of digital silence.
    view = memoryview(pcm)
    power = []
    end = size // 96 * 192
    for start in range(0, end, len(_ZERO_BLOCK)):
        if finite and pcm.startswith(_ZERO_BLOCK, start):
            power.extend([0.0] * _BLOCK_WINDOWS)
        else:
            block = array.array('h')
            block.frombytes(view[start:min(end, start + len(_ZERO_BLOCK))])
            power.extend(_python_windows(block, coefficient, 96))
    return power


def window_powers(samples, coefficient, width):
    if width == 96:
        values = _calculate(samples, coefficient, windows=True)
        if values is not None:
            return values
    return _python_windows(samples, coefficient, width)


def _python_windows(samples, coefficient, width):
    # The integer PCM recurrence starts from zero in every window. Only
    # take this shortcut when zero times the coefficient is exactly zero.
    skip_silence = (width == 96 and type(samples) is array.array and samples.typecode == 'h'
                    and type(coefficient) is float and math.isfinite(coefficient))
    power = []
    for start in range(0, len(samples) - width + 1, width):
        window = samples[start:start + width]
        if skip_silence and window == _SILENCE:
            power.append(0.0)
            continue
        s1 = s2 = 0.0
        for v in window:
            s1, s2 = v + coefficient * s1 - s2, s1
        power.append(s1 * s1 + s2 * s2 - coefficient * s1 * s2)
    return power


def amplitude(pcm, frequency):
    coefficient = 2 * math.cos(2 * math.pi * frequency / 48000)
    values = _calculate(pcm, coefficient, windows=False)
    if values is None:
        previous = before_previous = 0
        for sample in pcm:
            current = sample + coefficient * previous - before_previous
            before_previous, previous = previous, current
        power = previous * previous + before_previous * before_previous - coefficient * previous * before_previous
    else:
        power = values[0]
    return 2 * math.sqrt(max(0, power)) / len(pcm) if pcm else None
