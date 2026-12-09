"""Result previews: Windows' own thumbnails (the same cache and thumbnail handlers Explorer uses), as data: URLs.

Only for photos, videos and PDFs, only for files in the index (the page asks by result id, never by path), only
when the file is still there. Nothing is decoded by NOBAD Find itself. Kept in a small memory cache.
"""
import base64
import collections
import os
import threading

LARGE_SIZE = 384
LARGE_MAX_BYTES = 640 * 1024                    # stays below the 1 MiB pipe limit after base64
SIZE = 96                                       # px; shown at 48 px, sharp on high-DPI screens
KINDS = {"image", "video", "pdf"}
TYPES = {"image/bmp", "image/png", "image/jpeg"}
MAX_BYTES = 256 * 1024
_cache = collections.OrderedDict()              # (path, mtime) -> data URL ("" = Windows has no preview)
_lock = threading.Lock()
CACHE_SIZE = 400
_large_cache = collections.OrderedDict()
LARGE_CACHE_SIZE = 12


def clear():
    """Every preview out of memory (Wipe)."""
    with _lock:
        _cache.clear()
        _large_cache.clear()


def data_url(path, mtime, *, large=False):
    cache = _large_cache if large else _cache
    limit = LARGE_CACHE_SIZE if large else CACHE_SIZE
    key = (path, mtime)
    with _lock:
        if key in cache:
            cache.move_to_end(key)
            return cache[key]
    url = (_make(path, LARGE_SIZE, LARGE_MAX_BYTES) or data_url(path, mtime)) if large else _make(path)
    with _lock:
        cache[key] = url
        while len(cache) > limit:
            cache.popitem(last=False)
    return url


def _make(path, size=SIZE, limit=MAX_BYTES):
    if not os.path.isfile(path):
        return ""
    try:
        from winrt.windows.storage import StorageFile
        from winrt.windows.storage.fileproperties import ThumbnailMode, ThumbnailOptions
        from winrt.windows.storage.streams import DataReader
        f = StorageFile.get_file_from_path_async(path).get()
        th = f.get_thumbnail_async(ThumbnailMode.SINGLE_ITEM, size, ThumbnailOptions.RESIZE_THUMBNAIL).get()
        if th is None or th.content_type not in TYPES or not 0 < th.size <= limit:
            return ""
        r = DataReader(th.get_input_stream_at(0))
        n = r.load_async(th.size).get()
        buf = bytearray(n)
        r.read_bytes(buf)
        return f"data:{th.content_type};base64," + base64.b64encode(bytes(buf)).decode("ascii")
    except Exception:                           # no preview: the result keeps its kind badge
        return ""
