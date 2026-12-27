"""Optional Goertzel kernels for offline checks. See README.md for the ABI."""
import array
import math
import os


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
    count = len(samples) // 96 if windows else 1
    if not count:
        return []
    output = (c.c_double * count)()
    fn = lib.streamapp_windows_v1 if windows else lib.streamapp_power_v1
    if lib.blood_thread_enter() != 0:
        return None
    try:
        written = fn(c.byref(source), len(samples), coefficient, output, count)
    finally:
        lib.blood_thread_leave()
    if written != count:
        return None
    values = output[:]
    return values if all(map(math.isfinite, values)) else None


_SILENCE = array.array('h', [0]) * 96


def window_powers(samples, coefficient, width):
    if width == 96:
        values = _calculate(samples, coefficient, windows=True)
        if values is not None:
            return values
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
