"""Optional float PCM energy for verify-media."""
import array
import math
import sys

# Other runtimes may use a different summation algorithm.
_COMPENSATED = sys.implementation.name == 'cpython' and (3, 12) <= sys.version_info[:2] <= (3, 14)


def _supports_pcm(pcm):
    return (_COMPENSATED and type(pcm) is array.array and pcm.typecode == 'f'
            and pcm.itemsize == 4 and bool(pcm))


def _energy(pcm):
    from . import _library as lib
    if lib is None or not _supports_pcm(pcm):
        return None
    fn = getattr(lib, 'streamapp_energy_v1', None)
    if fn is None:
        return None

    import ctypes as c
    fn.argtypes = [c.c_void_p, c.c_uint64, c.c_void_p, c.c_uint64]
    fn.restype = c.c_uint64
    source = c.c_char.from_buffer(pcm)
    output = c.c_double()
    if lib.blood_thread_enter() != 0:
        return None
    try:
        written = fn(c.byref(source), len(pcm), c.byref(output), 1)
    finally:
        lib.blood_thread_leave()
    if written == 1 and math.isfinite(output.value) and output.value >= 0:
        return output.value
    return None


def rms(pcm):
    if not pcm:
        return None
    total = _energy(pcm)
    if total is None:
        total = sum(x * x for x in pcm)
    return math.sqrt(total / len(pcm))
