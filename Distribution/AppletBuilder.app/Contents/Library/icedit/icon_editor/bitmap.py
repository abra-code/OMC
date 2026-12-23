"""PNG and JPEG files, read with the standard library alone: their size and orientation, a copy
without metadata, and for PNG its transparency and a copy in other colors.

The pixels of a JPEG are never read. A JPEG has no transparency, so its colors are all there is.
"""

import math
import re
import struct
import zlib
from functools import lru_cache
from itertools import accumulate
from typing import Iterator, List, Optional, Sequence, Tuple

from icon_editor.svg_geometry import Matrix, Point

PNG_START = b"\x89PNG\r\n\x1a\n"
JPEG_START = b"\xff\xd8\xff"

# Reading pixels takes about a second for every few million of them. A picture in which one color
# stands for clear counts once for each byte of a pixel, as all of them are read then.
MAX_PIXELS = 4096 * 4096
# The desktop that shows an icon decodes its bitmaps in full, however small their files are
MAX_SIDE = 8192
# An alpha up to this is too faint to see
FAINT = 8

# What a viewer needs to draw the picture; the rest is text, dates, thumbnails and the like
_PNG_KEPT = {b"IHDR", b"PLTE", b"tRNS", b"gAMA", b"cHRM", b"sRGB", b"iCCP", b"IDAT", b"IEND"}
_PNG_CHANNELS = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}
_PNG_DEPTHS = {0: (1, 2, 4, 8, 16), 2: (8, 16), 3: (1, 2, 4, 8), 4: (8, 16), 6: (8, 16)}
_PNG_MAX_SIDE = 2 ** 31 - 1

# In the data of a JPEG scan FF comes before a zero, a restart marker or more FF; before anything
# else it starts the marker that ends the scan
_JPEG_SCAN_END = re.compile(rb"\xff[^\x00\xd0-\xd7\xff]")
_JFIF_LENGTH = 14

_OUTLINE_OUT_OF_RANGE = "the outline around the bitmap is out of range"

# (x of the first pixel, y of the first, step in x, step in y) of the passes of an interlaced PNG
_ADAM7 = ((0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2))

Rgba = Tuple[float, float, float, float]


class BitmapError(ValueError):
    pass


class Bitmap:
    """A PNG or JPEG picture. width and height count its stored pixels, before orientation."""

    def __init__(self, data: bytes, any_size: bool = False):
        """any_size takes a bitmap of more than MAX_SIDE pixels, whose size alone is wanted."""
        self.orientation = 1
        # The alpha of each pixel, row by row, once read; None for a picture with no see-through part
        self._alpha: Optional[List[bytes]] = None
        self._alpha_known = False
        if data.startswith(PNG_START):
            self.mime_type = "image/png"
            self._read_png(data)
        elif data.startswith(JPEG_START):
            self.mime_type = "image/jpeg"
            self._alpha_known = True
            self._read_jpeg(data)
        else:
            raise BitmapError("only PNG and JPEG bitmaps are supported")
        if self.width < 1 or self.height < 1:
            raise BitmapError("the bitmap has no size")
        if max(self.width, self.height) > MAX_SIDE and not any_size:
            raise BitmapError("the bitmap is %d by %d pixels, larger than %d by %d" % (self.width, self.height, MAX_SIDE, MAX_SIDE))

    @property
    def turned_size(self) -> Tuple[int, int]:
        """The size as shown, after orientation."""
        return (self.height, self.width) if self.orientation >= 5 else (self.width, self.height)

    def turn(self) -> Matrix:
        """Places the stored pixels, one unit each, as they are shown: from (0, 0) to turned_size."""
        w, h = float(self.width), float(self.height)
        return {
            1: (1.0, 0.0, 0.0, 1.0, 0.0, 0.0),
            2: (-1.0, 0.0, 0.0, 1.0, w, 0.0),
            3: (-1.0, 0.0, 0.0, -1.0, w, h),
            4: (1.0, 0.0, 0.0, -1.0, 0.0, h),
            5: (0.0, 1.0, 1.0, 0.0, 0.0, 0.0),
            6: (0.0, 1.0, -1.0, 0.0, h, 0.0),
            7: (0.0, -1.0, -1.0, 0.0, h, w),
            8: (0.0, -1.0, 1.0, 0.0, 0.0, w),
        }[self.orientation]

    # Reading files

    def _read_png(self, data: bytes) -> None:
        # One growing piece, as a file can hold a million small chunks
        kept = bytearray(PNG_START)
        self._pixel_data: List[bytes] = []
        self._transparency = b""
        position = len(PNG_START)
        first = True
        ended = False
        while position + 12 <= len(data) and not ended:
            length, kind = struct.unpack(">I4s", data[position:position + 8])
            end = position + 12 + length
            if end > len(data):
                raise BitmapError("the PNG file is cut short")
            body = data[position + 8:end - 4]
            # One header, first. A second one could give another size than the one a viewer goes by.
            if first != (kind == b"IHDR") or (first and length != 13):
                raise BitmapError("the PNG file is damaged")
            if first:
                first = False
                self.width, self.height, self._depth, self._color_type, packing, filtering, self._interlaced = struct.unpack(">IIBBBBB", body)
                if (self._depth not in _PNG_DEPTHS.get(self._color_type, ()) or packing or filtering or self._interlaced > 1
                        or max(self.width, self.height) > _PNG_MAX_SIDE):
                    raise BitmapError("the PNG file is damaged")
            elif kind == b"IDAT":
                self._pixel_data.append(body)
            elif kind == b"tRNS":
                self._transparency = body
            elif kind == b"eXIf":
                self.orientation = _exif_orientation(body)
            if kind in _PNG_KEPT:
                kept += data[position:end - 4]
                # Its own checksum, as macOS shows a file with a wrong one and libpng refuses it
                kept += struct.pack(">I", zlib.crc32(body, zlib.crc32(kind)))
            ended = kind == b"IEND"
            position = end
        if not ended or not self._pixel_data:
            raise BitmapError("the PNG file is cut short")
        self.data = bytes(kept)
        if self._color_type not in (4, 6) and not self._transparency:
            self._alpha_known = True

    def _read_jpeg(self, data: bytes) -> None:
        kept = bytearray(data[:2])
        position = 2
        self.width = self.height = 0
        exif = None
        in_picture = False
        while position + 2 <= len(data):
            if data[position] != 0xFF:
                break
            marker = data[position + 1]
            if marker == 0xFF:  # filling
                position += 1
                continue
            if marker == 0xD9 and in_picture:
                # The end of the picture. What follows it, such as a second picture or a film, is left out.
                kept += data[position:position + 2]
                self.data = bytes(kept)
                return
            if position + 4 > len(data):
                break
            length = struct.unpack(">H", data[position + 2:position + 4])[0]
            end = position + 2 + length
            if length < 2 or end > len(data):
                break
            body = data[position + 4:end]
            if marker == 0xDA:  # a scan: the picture itself, or a part of it
                if not self.width:
                    break
                in_picture = True
                after = _JPEG_SCAN_END.search(data, end)
                if after is None:
                    break
                kept += data[position:after.start()]
                position = after.start()
                continue
            if not in_picture:
                if 0xC0 <= marker <= 0xCF and marker not in (0xC4, 0xC8, 0xCC) and len(body) >= 5:
                    self.height, self.width = struct.unpack(">HH", body[1:5])
                if marker == 0xE1 and body.startswith(b"Exif\0\0") and exif is None:
                    exif = body[6:]
                    self.orientation = _exif_orientation(exif)
            kept += _jpeg_kept(marker, body, data[position:end])
            position = end
        if not in_picture:
            raise BitmapError("the JPEG file is damaged")
        # A picture cut short, which viewers show as far as it goes
        kept += data[position:]
        self.data = bytes(kept)

    # Transparency

    @property
    def pixels_to_read(self) -> int:
        """How many pixels are read to tell the picture's see-through parts, and again to fill it or
        to look outside an outline: none when it is known to be opaque, or is too large to read."""
        if (self._alpha_known and self._alpha is None) or self._too_large():
            return 0
        return self.width * self.height

    def alpha(self) -> Optional[List[bytes]]:
        """The alpha of each stored pixel, a row of bytes per line, or None when all are opaque."""
        if not self._alpha_known:
            rows = self._read_alpha()
            self._alpha = None if all(row.count(255) == len(row) for row in rows) else rows
            self._alpha_known = True
        return self._alpha

    def _alpha_bytes(self) -> Sequence[int]:
        """Where, among the bytes of a pixel, those that tell its alpha are. The bytes of a pixel are
        stored independently of each other, so only these are read: the high byte of the alpha
        channel, or all when a color stands for clear."""
        channels, depth = _PNG_CHANNELS[self._color_type], self._depth
        if self._color_type in (4, 6):
            return ((channels - 1) * (depth // 8),)
        return range(max(1, channels * depth // 8))

    def _too_large(self) -> bool:
        return self.width * self.height * len(self._alpha_bytes()) > MAX_PIXELS

    def _read_alpha(self) -> List[bytes]:
        if self._too_large():
            raise BitmapError("the bitmap is too large to read its pixels")
        channels, depth = _PNG_CHANNELS[self._color_type], self._depth
        pixel_bytes = max(1, channels * depth // 8)
        wanted = self._alpha_bytes()
        passes = [(x, y, dx, dy, (self.width - x + dx - 1) // dx, (self.height - y + dy - 1) // dy)
                  for x, y, dx, dy in (_ADAM7 if self._interlaced else ((0, 0, 1, 1),))]
        passes = [p for p in passes if p[4] > 0 and p[5] > 0]
        expected = sum(h * (1 + (w * channels * depth + 7) // 8) for _, _, _, _, w, h in passes)
        try:
            pixels = zlib.decompressobj().decompress(b"".join(self._pixel_data), expected)
        except zlib.error:
            raise BitmapError("the PNG file is damaged") from None
        if len(pixels) < expected:
            raise BitmapError("the PNG file is cut short")
        if not self._interlaced:
            return [self._row_alpha(lanes, self.width) for lanes in _unfiltered(pixels, 0, passes[0], channels * depth, pixel_bytes, wanted)]
        rows = [bytearray(self.width) for _ in range(self.height)]
        start = 0
        for one_pass in passes:
            x, y, dx, dy, w, h = one_pass
            for i, lanes in enumerate(_unfiltered(pixels, start, one_pass, channels * depth, pixel_bytes, wanted)):
                rows[y + i * dy][x::dx] = self._row_alpha(lanes, w)
            start += h * (1 + (w * channels * depth + 7) // 8)
        return [bytes(row) for row in rows]

    def _row_alpha(self, lanes: List[bytes], width: int) -> bytes:
        if self._color_type in (4, 6):
            return lanes[0]
        if self._depth < 8:
            values = _unpacked(lanes[0], self._depth, width)
        else:
            values = lanes[0]
        if self._color_type == 3:
            table = (self._transparency + b"\xff" * 256)[:256]
            return values.translate(table)
        # One gray or RGB color, in two bytes per channel, stands for clear
        key = self._transparency
        if self._depth != 16:
            key = key[1::2]
        if len(key) < len(lanes):
            return b"\xff" * width
        if len(lanes) == 1:
            return values.translate(bytes(0 if v == key[0] else 255 for v in range(256)))
        clear = tuple(key[:len(lanes)])
        return bytes([0 if pixel == clear else 255 for pixel in zip(*lanes)])

    def shows_outside(self, polygon: Sequence[Point]) -> bool:
        """Whether anything visible lies outside a convex polygon, given in stored pixels."""
        if not all(math.isfinite(v) for point in polygon for v in point):
            raise BitmapError(_OUTLINE_OUT_OF_RANGE)
        rows = self.alpha()
        if rows is None:
            return True
        for y, row in enumerate(rows):
            left, right = _span(polygon, y + 0.5)
            first, last = max(0, math.floor(left)), min(self.width, math.ceil(right))
            if first >= last:
                outside = row
            else:
                outside = row[:first] + row[last:]
            if outside and max(outside) > FAINT:
                return True
        return False

    # Other colors

    def in_color(self, color: Rgba) -> "Bitmap":
        """The picture's see-through shape in one opaque color, as a small PNG: the palette holds the
        color once for each alpha, so a pixel is just its alpha. Not for an opaque picture."""
        rows = self.alpha() or []
        palette = bytes(_byte(v) for v in color[:3]) * 256
        return self._made(rows, 3, [(b"PLTE", palette), (b"tRNS", bytes(range(256)))], rows)

    def in_gradient(self, start: Point, stop: Point, stops: Sequence[Tuple[float, Rgba]]) -> "Bitmap":
        """The picture's see-through shape in a linear gradient between two points, given in stored
        pixels. Not for an opaque picture."""
        rows = self.alpha() or []
        colors = _gradient_colors(tuple((offset, tuple(color)) for offset, color in stops))
        steps = len(colors) - 1
        channels = [[c[k] for c in colors] for k in range(4)]
        see_through = min(channels[3]) < 255
        dx, dy = stop[0] - start[0], stop[1] - start[1]
        length = dx * dx + dy * dy or 1.0
        across, down = dx / length * steps, dy / length * steps
        begin = ((0.5 - start[0]) * dx + (0.5 - start[1]) * dy) / length * steps
        # The gradient changes evenly, so with its values at the corners every value in between is a number too
        corners = [begin + y * down + x * across for y in (0, self.height - 1) for x in (0, self.width - 1)]
        if not all(math.isfinite(v) for v in corners):
            raise BitmapError("the gradient across the bitmap is out of range")
        level = abs(across) * self.width < 0.5
        pixels: List[bytes] = []
        alphas: List[bytes] = []
        for y, row in enumerate(rows):
            line = bytearray(4 * self.width)
            at = begin + y * down
            if level:
                color = colors[min(steps, max(0, round(at)))]
                for k in range(3):
                    line[k::4] = color[k:k + 1] * self.width
                if see_through:
                    row = row.translate(bytes(_times(v, color[3]) for v in range(256)))
            else:
                places = [min(steps, max(0, int(at + x * across + 0.5))) for x in range(self.width)]
                for k in range(3):
                    line[k::4] = bytes(map(channels[k].__getitem__, places))
                if see_through:
                    row = bytes(map(_times, row, map(channels[3].__getitem__, places)))
            line[3::4] = row
            pixels.append(bytes(line))
            alphas.append(row)
        return self._made(pixels, 6, [], alphas)

    def _made(self, lines: List[bytes], color_type: int, chunks: List[Tuple[bytes, bytes]], alphas: List[bytes]) -> "Bitmap":
        header = struct.pack(">IIBBBBB", self.width, self.height, 8, color_type, 0, 0, 0)
        packed = zlib.compress(b"".join(b"\0" + line for line in lines), 6)
        made = Bitmap(PNG_START + b"".join(_chunk(kind, body) for kind, body in
                                           [(b"IHDR", header), *chunks, (b"IDAT", packed), (b"IEND", b"")]))
        made.orientation = self.orientation
        made._alpha, made._alpha_known = alphas, True
        return made


def _chunk(kind: bytes, body: bytes) -> bytes:
    return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))


def _byte(value: float) -> int:
    if not math.isfinite(value):
        raise BitmapError("a color is not a number")
    return min(255, max(0, round(value * 255)))


@lru_cache(maxsize=8)
def _gradient_colors(stops: Tuple[Tuple[float, Rgba], ...]) -> List[bytes]:
    """The colors along a gradient, in 1024 steps. Kept, as many small bitmaps can share a gradient."""
    steps = 1023
    return [bytes(_byte(v) for v in _color_at(stops, i / steps)) for i in range(steps + 1)]


def _jpeg_kept(marker: int, body: bytes, segment: bytes) -> bytes:
    """A segment of a JPEG as it is kept: whole, or nothing of it when it only holds notes. Of the
    application data only JFIF without its thumbnail, a color profile and Adobe's color transform
    matter; other data under the same markers is thumbnails, more pictures and editors' notes."""
    if not (0xE0 <= marker <= 0xEF or marker == 0xFE):
        return segment
    if marker == 0xE0 and body.startswith(b"JFIF\0"):
        if len(body) <= _JFIF_LENGTH:
            return segment
        return segment[:2] + struct.pack(">H", _JFIF_LENGTH + 2) + body[:_JFIF_LENGTH - 2] + b"\0\0"
    if (marker == 0xE2 and body.startswith(b"ICC_PROFILE\0")) or (marker == 0xEE and body.startswith(b"Adobe")):
        return segment
    return b""


def _times(a: int, b: int) -> int:
    return (a * b + 127) // 255


def _color_at(stops: Sequence[Tuple[float, Rgba]], t: float) -> Rgba:
    before = stops[0]
    for after in stops:
        if t <= after[0]:
            span = after[0] - before[0]
            part = (t - before[0]) / span if span > 0 and t > before[0] else 0.0
            r, g, b, a = (p + (q - p) * part for p, q in zip(before[1], after[1]))
            return (r, g, b, a)
        before = after
    return before[1]


def _exif_orientation(data: bytes) -> int:
    """The orientation in Exif data, 1 to 8; 1 when it says none that is valid."""
    order = {b"II": "<", b"MM": ">"}.get(data[:2])
    if order is None or len(data) < 8:
        return 1
    directory = struct.unpack(order + "I", data[4:8])[0]
    if directory + 2 > len(data):
        return 1
    count = struct.unpack(order + "H", data[directory:directory + 2])[0]
    for i in range(count):
        entry = data[directory + 2 + 12 * i:directory + 14 + 12 * i]
        if len(entry) < 12:
            break
        tag, kind = struct.unpack(order + "HH", entry[:4])
        if tag == 274 and kind == 3:
            value = struct.unpack(order + "H", entry[8:10])[0]
            return value if 1 <= value <= 8 else 1
    return 1


def _unfiltered(pixels: bytes, start: int, one_pass: Tuple[int, int, int, int, int, int], pixel_bits: int,
                pixel_bytes: int, wanted: Sequence[int]) -> Iterator[List[bytes]]:
    """For each row of a pass, the wanted bytes of its pixels: one string for each place in wanted."""
    width, height = one_pass[4], one_pass[5]
    row_bytes = (width * pixel_bits + 7) // 8
    above = [bytes(len(range(k, row_bytes, pixel_bytes))) for k in wanted]
    for y in range(height):
        at = start + y * (row_bytes + 1)
        kind, row = pixels[at], pixels[at + 1:at + 1 + row_bytes]
        above = [_unfilter(kind, row[k::pixel_bytes], up) for k, up in zip(wanted, above)]
        yield above


def _unfilter(kind: int, row: bytes, above: bytes) -> bytes:
    """Undoes a PNG row filter for one byte of every pixel."""
    if kind == 0:
        return row
    if kind == 1:
        return bytes([v & 255 for v in accumulate(row)])
    if kind == 2:
        return bytes([(v + up) & 255 for v, up in zip(row, above)])
    left = 0
    out = bytearray()
    if kind == 3:
        for v, up in zip(row, above):
            left = (v + (left + up) // 2) & 255
            out.append(left)
        return bytes(out)
    if kind == 4:
        corner = 0
        for v, up in zip(row, above):
            to_left, to_up = abs(up - corner), abs(left - corner)
            to_corner = abs(left + up - 2 * corner)
            if to_left <= to_up and to_left <= to_corner:
                near = left
            elif to_up <= to_corner:
                near = up
            else:
                near = corner
            left = (v + near) & 255
            out.append(left)
            corner = up
        return bytes(out)
    raise BitmapError("the PNG file is damaged")


def _unpacked(row: bytes, depth: int, width: int) -> bytes:
    """Pixels of 1, 2 or 4 bits as one byte each."""
    mask = (1 << depth) - 1
    shifts = range(8 - depth, -1, -depth)
    return bytes([(v >> shift) & mask for v in row for shift in shifts][:width])


def _span(polygon: Sequence[Point], y: float) -> Tuple[float, float]:
    """Where a horizontal line enters and leaves a convex polygon; an empty span when it misses."""
    crossings = []
    for i, p in enumerate(polygon):
        q = polygon[i - 1]
        if (p[1] <= y) != (q[1] <= y):
            crossings.append(q[0] + (y - q[1]) / (p[1] - q[1]) * (p[0] - q[0]))
    # Points too far apart for arithmetic give no place; min and max would pass over that
    if not all(math.isfinite(x) for x in crossings):
        raise BitmapError(_OUTLINE_OUT_OF_RANGE)
    return (min(crossings), max(crossings)) if crossings else (0.0, 0.0)
