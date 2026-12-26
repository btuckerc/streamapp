"""Fixture tone amplitudes and RMS for one 48 kHz mono buffer."""
import math

from . import amplitude, energy

_FREQUENCIES = (440, 880, 1500)


def _powers_and_energy(pcm):
    from . import _library as lib
    if lib is None or not energy._supports_pcm(pcm):
        return None
    fn = getattr(lib, 'streamapp_verify_v1', None)
    if fn is None:
        return None

    import ctypes as c
    fn.argtypes = [c.c_void_p, c.c_uint64] * 3
    fn.restype = c.c_uint64
    source = c.c_char.from_buffer(pcm)
    coefficients = (c.c_double * 3)(*(2 * math.cos(2 * math.pi * f / 48000) for f in _FREQUENCIES))
    output = (c.c_double * 4)()
    if lib.blood_thread_enter() != 0:
        return None
    try:
        written = fn(c.byref(source), len(pcm), coefficients, len(coefficients), output, len(output))
    finally:
        lib.blood_thread_leave()
    if written == len(output) and all(map(math.isfinite, output)) and output[3] >= 0:
        return output[:]
    return None


def verify_audio(pcm):
    values = _powers_and_energy(pcm)
    if values is None:
        return {str(f): amplitude(pcm, f) for f in _FREQUENCIES}, energy.rms(pcm)
    amplitudes = {str(f): 2 * math.sqrt(max(0, power)) / len(pcm)
                  for f, power in zip(_FREQUENCIES, values[:3])}
    return amplitudes, math.sqrt(values[3] / len(pcm))
