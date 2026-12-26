"""Contiguous FFmpeg gray frames and optional masked luminance sums."""
from collections.abc import Sequence


class GrayFrames(Sequence[bytes]):
    """Keep FFmpeg's bytes intact and expose only complete frames."""

    def __init__(self, raw: bytes, stride: int):
        self.raw = raw
        self.stride = stride

    def __len__(self):
        return len(self.raw) // self.stride

    def __getitem__(self, index):
        indices = range(len(self))
        if isinstance(index, slice):
            return [self[i] for i in indices[index]]
        start = indices[index] * self.stride
        return self.raw[start:start + self.stride]


def masked_means(frames, cells):
    from . import _library
    fn = getattr(_library, 'streamapp_masked_v1', None)
    if (fn is None or not isinstance(frames, GrayFrames) or frames.stride != 2304
            or not frames or not cells or any(type(i) is not int or not 0 <= i < 2304 for i in cells)):
        return None

    import ctypes as c
    # Three pointer/length pairs. The immutable bytes stay alive throughout the call.
    fn.argtypes = [c.c_char_p, c.c_uint64, c.c_void_p, c.c_uint64, c.c_void_p, c.c_uint64]
    fn.restype = c.c_uint64
    indices = (c.c_uint64 * len(cells))(*cells)
    sums = (c.c_uint64 * len(frames))()
    if _library.blood_thread_enter() != 0:
        return None
    try:
        written = fn(frames.raw, len(frames.raw), indices, len(indices), sums, len(sums))
    finally:
        _library.blood_thread_leave()
    if written != len(sums):
        return None
    return [total / len(indices) for total in sums[:]]
