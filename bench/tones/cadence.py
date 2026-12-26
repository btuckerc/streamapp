"""FFprobe pts_time,flags CSV for capture cadence."""
import locale

_CHUNK = 512 * 1024
_MIN_ROW = len(b'0.000000,__\n')


def parse(raw):
    decoded = _decode(raw)
    if decoded is not None:
        return decoded

    # Retry the complete original text, including any previously accepted chunks.
    if isinstance(raw, bytes):
        raw = raw.decode(locale.getpreferredencoding(False))
    rows = raw.split()
    packets = [(float(pts), 'K' in flags) for pts, flags in
               (r.split(',', 1) for r in rows if not r.startswith('N/A'))]
    return sorted(p for p, _ in packets), sorted(p for p, k in packets if k)


def _decode(raw):
    from . import _library
    fn = getattr(_library, 'streamapp_cadence_v1', None)
    if fn is None or type(raw) is not bytes or not raw:
        return None

    import ctypes as c
    fn.argtypes = [c.c_char_p, c.c_uint64] + [c.c_void_p, c.c_uint64] * 2
    fn.restype = c.c_uint64
    pts, keys = [], []
    start = 0
    while start < len(raw):
        end = raw.rfind(b'\n', start, start + _CHUNK) + 1
        if not end:
            return None
        chunk = raw[start:end]
        count = chunk.count(b'\n')
        if count * _MIN_ROW > len(chunk):
            return None
        column = c.c_double * count
        times, key_times = column(), column()
        if _library.blood_thread_enter() != 0:
            return None
        try:
            # Zero rejects the chunk. Success requires exactly count timestamps.
            nkeys = fn(chunk, len(chunk), times, count, key_times, count) - 1
        finally:
            _library.blood_thread_leave()
        if not 0 <= nkeys <= count:
            return None
        pts.extend(times[:])
        keys.extend(key_times[:nkeys])
        start = end
    pts.sort()
    keys.sort()
    return pts, keys
