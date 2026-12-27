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
    # Split bounded groups of complete lines. Keep no per-packet tuple
    # or full list of text rows for long recordings.
    pts, keys = [], []
    start = 0
    while start < len(raw):
        newline = raw.find('\n', start + 65536)
        end = len(raw) if newline < 0 else newline + 1
        for row in raw[start:end].split():
            if row.startswith('N/A'):
                continue
            text, flags = row.split(',', 1)
            value = float(text)
            pts.append(value)
            if 'K' in flags:
                keys.append(value)
        start = end
    pts.sort()
    keys.sort()
    return pts, keys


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


def frame_gaps(pts, period):
    """Count long intervals and find the largest after the first second."""
    if len(pts) < 2:
        return 0, None
    threshold = 1.5 * period
    if len(pts) >= 256:
        from . import _library
        fn = getattr(_library, 'streamapp_frame_gaps_v1', None)
        if fn is not None:
            result = _frame_gaps(_library, fn, pts, threshold)
            if result is not None:
                return result

    cutoff = pts[0] + 1
    points = iter(pts)
    previous = next(points)
    gaps, largest = 0, None
    for current in points:
        if previous >= cutoff:
            delta = current - previous
            if largest is None or delta > largest:
                largest = delta
            if delta > threshold:
                gaps += 1
        previous = current
    return gaps, largest


def _frame_gaps(lib, fn, pts, threshold):
    import array
    import ctypes as c
    span = [c.c_void_p, c.c_uint64]
    fn.argtypes = span + [c.c_double] + span * 2
    fn.restype = c.c_uint64
    times = array.array('d', pts)
    over, peak = c.c_uint64(), c.c_double()
    if lib.blood_thread_enter() != 0:
        return None
    try:
        count = fn(*times.buffer_info(), threshold, c.byref(over), 1, c.byref(peak), 1) - 1
    finally:
        lib.blood_thread_leave()
    if not over.value <= count < len(times):
        return None
    return over.value, peak.value if count else None
