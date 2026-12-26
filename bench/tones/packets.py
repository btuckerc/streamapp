"""Optional decoder for keyed, six-decimal FFprobe packet rows."""

_KEYS = b'stream_index=|pts_time=|dts_time='
_CHUNK = 512 * 1024
# One digit for the stream, two timestamps, and a final LF.
_MIN_ROW = len(_KEYS) + 1 + 2 * len(b'0.000000') + 1


class UnsupportedPackets(Exception):
    """Discard the entire partial summary and retry from byte zero."""


def decode(raw):
    from . import _library
    fn = getattr(_library, 'streamapp_packets_v1', None)
    if fn is None or type(raw) is not bytes or not raw:
        return None
    return _rows(_library, fn, raw)


def _rows(lib, fn, raw):
    import ctypes as c
    fn.argtypes = [c.c_char_p, c.c_uint64] * 2 + [c.c_void_p, c.c_uint64] * 3
    fn.restype = c.c_uint64
    capacity = min(len(raw), _CHUNK) // _MIN_ROW
    ids = (c.c_ubyte * capacity)()
    pts = (c.c_double * capacity)()
    dts = (c.c_double * capacity)()
    start = 0
    while start < len(raw):
        end = raw.rfind(b'\n', start, start + _CHUNK) + 1
        if not end:
            raise UnsupportedPackets
        chunk = raw[start:end]
        if lib.blood_thread_enter() != 0:
            raise UnsupportedPackets
        try:
            # Zero signals failure, one represents a chunk of blank lines.
            count = fn(chunk, len(chunk), _KEYS, len(_KEYS),
                       ids, capacity, pts, capacity, dts, capacity) - 1
        finally:
            lib.blood_thread_leave()
        if not 0 <= count <= len(chunk) // _MIN_ROW:
            raise UnsupportedPackets
        yield from zip(ids[:count], pts[:count], dts[:count])
        start = end
