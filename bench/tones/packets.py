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
    for ids, pts, dts, count in _chunks(lib, fn, raw):
        yield from zip(ids[:count], pts[:count], dts[:count])


def _call(lib, fn, *args):
    if lib.blood_thread_enter() != 0:
        raise UnsupportedPackets
    try:
        return fn(*args)
    finally:
        lib.blood_thread_leave()


def _chunks(lib, fn, raw):
    """Yield borrowed columns valid until the next iteration."""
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
        # Zero signals failure, one represents a chunk of blank lines.
        count = _call(lib, fn, chunk, len(chunk), _KEYS, len(_KEYS),
                      ids, capacity, pts, capacity, dts, capacity) - 1
        if not 0 <= count <= min(capacity, len(chunk) // _MIN_ROW):
            raise UnsupportedPackets
        yield ids, pts, dts, count
        start = end


def summarize(raw, streams):
    """Return None for general layouts or libraries with only the row decoder."""
    from . import _library as lib
    if (type(raw) is not bytes or not raw or not isinstance(streams, (list, tuple))
            or len(streams) != 2 or {s['index'] for s in streams} != {0, 1}):
        return None
    try:
        parse = lib.streamapp_packets_v1
        split = lib.streamapp_split_pts_v1
        gaps = lib.streamapp_pts_gaps_v1
    except AttributeError:
        return None

    import ctypes as c
    split.argtypes = [c.c_void_p, c.c_uint64] * 7
    split.restype = c.c_uint64
    gaps.argtypes = [c.c_void_p, c.c_uint64] * 2
    gaps.restype = c.c_uint64
    capacity = min(len(raw), _CHUNK) // _MIN_ROW
    first, second = (c.c_double * capacity)(), (c.c_double * capacity)()
    previous = (c.c_double * 2)()
    state = (c.c_uint64 * 6)()
    times = ([], [])
    for ids, pts, dts, count in _chunks(lib, parse, raw):
        if _call(lib, split, ids, count, pts, count, dts, count, first, capacity,
                 second, capacity, previous, 2, state, 6) != 1:
            raise UnsupportedPackets
        if state[4] + state[5] != count:
            raise UnsupportedPackets
        times[0].extend(first[:state[4]])
        times[1].extend(second[:state[5]])

    result = {}
    for stream in streams:
        index = stream['index']
        values = times[index]
        if state[index] != len(values) or state[index + 2] > max(0, len(values) - 1):
            raise UnsupportedPackets
        values.sort()  # Stable for equal +0.0 and -0.0.
        duplicates, largest = _gaps(lib, gaps, values)
        result[stream['codec_type']] = {
            'packets': len(values), 'first_pts': values[0] if values else None,
            'last_pts': values[-1] if values else None, 'backward_dts': state[index + 2],
            'duplicate_pts': duplicates, 'max_pts_gap': largest,
        }
    return result


def _gaps(lib, fn, values):
    if len(values) < 2:
        return 0, 0
    import array
    import ctypes as c
    packed = array.array('d', values)
    largest = c.c_double()
    duplicates = _call(lib, fn, c.byref(c.c_char.from_buffer(packed)), len(values),
                       c.byref(largest), 1) - 1
    if not 0 <= duplicates < len(values):
        raise UnsupportedPackets
    return duplicates, largest.value
