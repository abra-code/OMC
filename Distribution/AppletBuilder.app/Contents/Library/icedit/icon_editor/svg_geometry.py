"""Plane geometry for SVG artwork: transforms, path data, outlines, bounds, and cutting to a
convex shape. Standard library only.

A matrix is the tuple (a, b, c, d, e, f) of SVG's matrix(a b c d e f).

An outline is a list of contours. A contour is (start, segments, closed), where a segment is
(end,) for a straight line or (control1, control2, end) for a cubic curve, and points are (x, y).
"""

import math
import re
from typing import List, Optional, Sequence, Tuple

Matrix = Tuple[float, float, float, float, float, float]
Point = Tuple[float, float]
Contour = Tuple[Point, List[Tuple[Point, ...]], bool]
Bounds = Tuple[float, float, float, float]

IDENTITY: Matrix = (1.0, 0.0, 0.0, 1.0, 0.0, 0.0)

# Coordinates beyond this are not artwork, and their products could overflow.
MAX_COORDINATE = 1e9

NUMBER = re.compile(r"[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?")
_SEPARATOR = re.compile(r"[\s,]*")


def number_text(value: float) -> str:
    """value as plain decimal text, never in exponent form (SVG Tiny viewers may not read that)."""
    # What is left over from rounding, far below anything visible
    if abs(value) < 1e-9:
        return "0"
    text = "%.9g" % value
    if "e" in text:
        text = "%.12f" % value
    if "." in text:
        text = text.rstrip("0").rstrip(".")
    return "0" if text in ("-0", "") else text


def multiply(m: Matrix, n: Matrix) -> Matrix:
    """The matrix that applies n first, then m."""
    return (
        m[0] * n[0] + m[2] * n[1],
        m[1] * n[0] + m[3] * n[1],
        m[0] * n[2] + m[2] * n[3],
        m[1] * n[2] + m[3] * n[3],
        m[0] * n[4] + m[2] * n[5] + m[4],
        m[1] * n[4] + m[3] * n[5] + m[5],
    )


def translation(x: float, y: float) -> Matrix:
    return (1.0, 0.0, 0.0, 1.0, x, y)


def scaling(x: float, y: Optional[float] = None) -> Matrix:
    return (x, 0.0, 0.0, x if y is None else y, 0.0, 0.0)


def inverse(m: Matrix) -> Optional[Matrix]:
    """The inverse of m, or None when m flattens everything to a line or a point."""
    det = m[0] * m[3] - m[1] * m[2]
    if not math.isfinite(det) or abs(det) < 1e-18:
        return None
    return (
        m[3] / det,
        -m[1] / det,
        -m[2] / det,
        m[0] / det,
        (m[2] * m[5] - m[3] * m[4]) / det,
        (m[1] * m[4] - m[0] * m[5]) / det,
    )


def apply(m: Matrix, p: Point) -> Point:
    return (m[0] * p[0] + m[2] * p[1] + m[4], m[1] * p[0] + m[3] * p[1] + m[5])


def matrix_text(m: Matrix) -> str:
    """m as an SVG transform value, in the simplest form that says the same."""
    a, b, c, d, e, f = (number_text(v) for v in m)
    if b != "0" or c != "0":
        return "matrix(%s)" % " ".join((a, b, c, d, e, f))
    parts = []
    if (e, f) != ("0", "0"):
        parts.append("translate(%s, %s)" % (e, f))
    if (a, d) != ("1", "1"):
        parts.append("scale(%s)" % a if a == d else "scale(%s, %s)" % (a, d))
    return " ".join(parts)


def parse_numbers(text: str) -> List[float]:
    """Every number of a list separated by spaces or commas. ValueError when it is anything else."""
    numbers = []
    position = _SEPARATOR.match(text).end()  # type: ignore[union-attr]
    while position < len(text):
        match = NUMBER.match(text, position)
        if not match:
            raise ValueError("not a list of numbers: %r" % text[:40])
        value = float(match.group())
        if not abs(value) <= MAX_COORDINATE:
            raise ValueError("number out of range: %r" % match.group())
        numbers.append(value)
        position = _SEPARATOR.match(text, match.end()).end()  # type: ignore[union-attr]
    return numbers


_TRANSFORM = re.compile(r"[\s,]*(matrix|translate|scale|rotate|skewX|skewY)\s*\(([^()]*)\)")


def parse_transform(text: Optional[str]) -> Matrix:
    """The matrix of an SVG transform attribute. ValueError when it cannot be read."""
    result = IDENTITY
    if not text or text.strip() == "none":
        return result
    position = 0
    end = len(text.rstrip())
    while position < end:
        match = _TRANSFORM.match(text, position)
        if not match:
            raise ValueError("transform not understood: %r" % text[:60])
        name, v = match.group(1), parse_numbers(match.group(2))
        if name == "matrix" and len(v) == 6:
            step: Matrix = (v[0], v[1], v[2], v[3], v[4], v[5])
        elif name == "translate" and len(v) in (1, 2):
            step = translation(v[0], v[1] if len(v) == 2 else 0.0)
        elif name == "scale" and len(v) in (1, 2):
            step = scaling(v[0], v[-1])
        elif name == "rotate" and len(v) in (1, 3):
            angle = math.radians(v[0])
            cos, sin = math.cos(angle), math.sin(angle)
            step = (cos, sin, -sin, cos, 0.0, 0.0)
            if len(v) == 3:
                step = multiply(translation(v[1], v[2]), multiply(step, translation(-v[1], -v[2])))
        elif name == "skewX" and len(v) == 1:
            step = (1.0, 0.0, math.tan(math.radians(v[0])), 1.0, 0.0, 0.0)
        elif name == "skewY" and len(v) == 1:
            step = (1.0, math.tan(math.radians(v[0])), 0.0, 1.0, 0.0, 0.0)
        else:
            raise ValueError("transform not understood: %r" % text[:60])
        result = multiply(result, step)
        position = match.end()
    if not all(abs(v) <= MAX_COORDINATE for v in result):
        raise ValueError("transform out of range: %r" % text[:60])
    return result


def _arc_curves(p0: Point, rx: float, ry: float, turn: float, large: bool, sweep: bool, p1: Point) -> List[Tuple[Point, ...]]:
    """An SVG elliptical arc as cubic curves, by the conversion in the SVG specification."""
    if p0 == p1:
        return []
    rx, ry = abs(rx), abs(ry)
    if rx == 0 or ry == 0:
        return [(p1,)]
    try:
        curves = _arc_curves_of_radii(p0, rx, ry, turn, large, sweep, p1)
    except (OverflowError, ZeroDivisionError):
        # Radii so far below the distance of the ends that the numbers overflow: no artwork has
        # them, and a line will do
        return [(p1,)]
    if not all(math.isfinite(v) for segment in curves for point in segment for v in point):
        return [(p1,)]
    return curves


def _arc_curves_of_radii(p0: Point, rx: float, ry: float, turn: float, large: bool, sweep: bool,
                         p1: Point) -> List[Tuple[Point, ...]]:
    phi = math.radians(turn % 360)
    cos, sin = math.cos(phi), math.sin(phi)
    dx, dy = (p0[0] - p1[0]) / 2, (p0[1] - p1[1]) / 2
    x, y = cos * dx + sin * dy, -sin * dx + cos * dy
    over = (x / rx) ** 2 + (y / ry) ** 2
    if over > 1:
        rx, ry = rx * math.sqrt(over), ry * math.sqrt(over)
    bottom = (rx * y) ** 2 + (ry * x) ** 2
    root = math.sqrt(max(0.0, ((rx * ry) ** 2 - bottom) / bottom)) if bottom else 0.0
    if large == sweep:
        root = -root
    cx, cy = root * rx * y / ry, -root * ry * x / rx
    start = math.atan2((y - cy) / ry, (x - cx) / rx)
    sweep_angle = math.atan2((-y - cy) / ry, (-x - cx) / rx) - start
    if sweep and sweep_angle < 0:
        sweep_angle += 2 * math.pi
    elif not sweep and sweep_angle > 0:
        sweep_angle -= 2 * math.pi
    unit: Matrix = (cos * rx, sin * rx, -sin * ry, cos * ry,
                    cos * cx - sin * cy + (p0[0] + p1[0]) / 2, sin * cx + cos * cy + (p0[1] + p1[1]) / 2)
    count = max(1, math.ceil(abs(sweep_angle) / (math.pi / 2) - 1e-9))
    step = sweep_angle / count
    k = 4 / 3 * math.tan(step / 4)
    curves: List[Tuple[Point, ...]] = []
    for i in range(count):
        a, b = start + i * step, start + (i + 1) * step
        ca, sa, cb, sb = math.cos(a), math.sin(a), math.cos(b), math.sin(b)
        end = p1 if i == count - 1 else apply(unit, (cb, sb))
        curves.append((apply(unit, (ca - k * sa, sa + k * ca)), apply(unit, (cb + k * sb, sb - k * cb)), end))
    return curves


_ARGUMENT_COUNT = {"M": 2, "L": 2, "H": 1, "V": 1, "C": 6, "S": 4, "Q": 4, "T": 2, "A": 7, "Z": 0}


def parse_path(text: str) -> Tuple[str, List[Contour], bool]:
    """Path data as (the same data with one space between all parts, its outline, whether all of
    it was read). As the SVG specification says, a path with an error is drawn up to the error.
    The rewritten data keeps the numbers as given; it only separates them, since viewers differ in
    reading packed arc flags such as "a1 1 0 01.5.5"."""
    out: List[str] = []
    contours: List[Contour] = []
    position = _SEPARATOR.match(text).end()  # type: ignore[union-attr]
    current: Point = (0.0, 0.0)
    start: Point = (0.0, 0.0)
    segments: Optional[List[Tuple[Point, ...]]] = None
    last_control: Optional[Tuple[str, Point]] = None
    command = ""

    def read_arguments(kind: str, at: int) -> Optional[Tuple[List[str], int]]:
        found: List[str] = []
        for index in range(_ARGUMENT_COUNT[kind]):
            at = _SEPARATOR.match(text, at).end()  # type: ignore[union-attr]
            if kind == "A" and index in (3, 4):
                if text[at:at + 1] not in ("0", "1"):
                    return None
                found.append(text[at])
                at += 1
                continue
            match = NUMBER.match(text, at)
            if not match or not abs(float(match.group())) <= MAX_COORDINATE:
                return None
            found.append(match.group())
            at = match.end()
        return found, at

    complete = True
    while position < len(text):
        letter = text[position]
        if letter.upper() in _ARGUMENT_COUNT:
            command = letter
            position += 1
            repeated = False
        elif command and command not in "Zz":
            repeated = True
        else:
            complete = False
            break
        kind = command.upper()
        if not out and kind != "M":
            complete = False
            break
        read = read_arguments(kind, position)
        if read is None:
            complete = False
            break
        words, position = read
        # Further pairs after a move are lines, so a repeated move is written as one.
        if repeated and kind == "M":
            command = "l" if command == "m" else "L"
            kind = "L"
        out.append(" ".join([command] + words))
        v = [float(w) for w in words]
        relative = command.islower()
        ox, oy = current if relative else (0.0, 0.0)
        if kind == "M":
            start = current = (v[0] + ox, v[1] + oy)
            segments = None
            last_control = None
        elif kind == "Z":
            if segments is None:
                contours.append((start, [], True))
            else:
                contours[-1] = (contours[-1][0], segments, True)
            current = start
            segments = None
            last_control = None
        else:
            if segments is None:
                segments = []
                contours.append((current, segments, False))
            before = current
            control: Optional[Tuple[str, Point]] = None
            if kind == "L":
                current = (v[0] + ox, v[1] + oy)
                segments.append((current,))
            elif kind == "H":
                current = (v[0] + ox, before[1])
                segments.append((current,))
            elif kind == "V":
                current = (before[0], v[0] + oy)
                segments.append((current,))
            elif kind in "CS":
                if kind == "C":
                    c1 = (v[0] + ox, v[1] + oy)
                    v = v[2:]
                elif last_control and last_control[0] == "cubic":
                    c1 = (2 * before[0] - last_control[1][0], 2 * before[1] - last_control[1][1])
                else:
                    c1 = before
                c2 = (v[0] + ox, v[1] + oy)
                current = (v[2] + ox, v[3] + oy)
                segments.append((c1, c2, current))
                control = ("cubic", c2)
            elif kind in "QT":
                if kind == "Q":
                    q = (v[0] + ox, v[1] + oy)
                    v = v[2:]
                elif last_control and last_control[0] == "quadratic":
                    q = (2 * before[0] - last_control[1][0], 2 * before[1] - last_control[1][1])
                else:
                    q = before
                current = (v[0] + ox, v[1] + oy)
                segments.append((
                    (before[0] + 2 / 3 * (q[0] - before[0]), before[1] + 2 / 3 * (q[1] - before[1])),
                    (current[0] + 2 / 3 * (q[0] - current[0]), current[1] + 2 / 3 * (q[1] - current[1])),
                    current,
                ))
                control = ("quadratic", q)
            else:
                current = (v[5] + ox, v[6] + oy)
                segments.extend(_arc_curves(before, v[0], v[1], v[2], v[3] != 0, v[4] != 0, current))
            last_control = control
        if not (abs(current[0]) <= MAX_COORDINATE and abs(current[1]) <= MAX_COORDINATE):
            out.pop()
            complete = False
            if segments:
                segments.pop()
            break
        position = _SEPARATOR.match(text, position).end()  # type: ignore[union-attr]
    return " ".join(out), contours, complete


def ellipse_outline(cx: float, cy: float, rx: float, ry: float) -> List[Contour]:
    right, left = (cx + rx, cy), (cx - rx, cy)
    curves = _arc_curves(right, rx, ry, 0, False, True, left) + _arc_curves(left, rx, ry, 0, False, True, right)
    return [(right, curves, True)]


def rect_outline(x: float, y: float, w: float, h: float, rx: float = 0.0, ry: float = 0.0) -> List[Contour]:
    if rx <= 0 or ry <= 0:
        return [((x, y), [((x + w, y),), ((x + w, y + h),), ((x, y + h),)], True)]
    segments: List[Tuple[Point, ...]] = []
    for line_end, arc_end in (
        ((x + w - rx, y), (x + w, y + ry)),
        ((x + w, y + h - ry), (x + w - rx, y + h)),
        ((x + rx, y + h), (x, y + h - ry)),
        ((x, y + ry), (x + rx, y)),
    ):
        segments.append((line_end,))
        segments.extend(_arc_curves(line_end, rx, ry, 0, False, True, arc_end))
    return [((x + rx, y), segments, True)]


def flatten(contour: Contour, matrix: Matrix, tolerance: float) -> List[Point]:
    """The contour's points after matrix, its curves as lines at most tolerance away from them."""
    previous = apply(matrix, contour[0])
    points = [previous]
    for segment in contour[1]:
        placed = [apply(matrix, p) for p in segment]
        if len(placed) == 3:
            p0, (p1, p2, p3) = previous, placed
            bend = max(math.hypot(p0[0] - 2 * p1[0] + p2[0], p0[1] - 2 * p1[1] + p2[1]),
                       math.hypot(p1[0] - 2 * p2[0] + p3[0], p1[1] - 2 * p2[1] + p3[1]))
            # A tolerance can underflow to 0 for artwork of a near-zero size
            steps = math.sqrt(0.75 * bend / tolerance) if tolerance > 0 else math.inf
            count = max(1, math.ceil(steps)) if steps < 200 else 200
            for i in range(1, count):
                t = i / count
                u = 1 - t
                a, b, c, d = u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t
                points.append((a * p0[0] + b * p1[0] + c * p2[0] + d * p3[0],
                               a * p0[1] + b * p1[1] + c * p2[1] + d * p3[1]))
        previous = placed[-1]
        points.append(previous)
    return points


def outline_bounds(outline: Sequence[Contour], matrix: Matrix = IDENTITY) -> Optional[Bounds]:
    """The exact box around the outline after matrix, or None when there is nothing in it."""
    xs: List[float] = []
    ys: List[float] = []
    for contour in outline:
        if not contour[1]:
            continue
        previous = apply(matrix, contour[0])
        xs.append(previous[0])
        ys.append(previous[1])
        for segment in contour[1]:
            placed = [apply(matrix, p) for p in segment]
            for axis, values in ((0, xs), (1, ys)):
                values.append(placed[-1][axis])
                if len(placed) == 3:
                    p0, p1, p2, p3 = previous[axis], placed[0][axis], placed[1][axis], placed[2][axis]
                    # Where the curve turns back: the roots of its derivative
                    a, b, c = p3 - 3 * p2 + 3 * p1 - p0, 2 * (p2 - 2 * p1 + p0), p1 - p0
                    roots: List[float] = []
                    if abs(a) < 1e-12:
                        if abs(b) > 1e-12:
                            roots = [-c / b]
                    else:
                        under = b * b - 4 * a * c
                        if under >= 0:
                            root = math.sqrt(under)
                            roots = [(-b + root) / (2 * a), (-b - root) / (2 * a)]
                    for t in roots:
                        if 0 < t < 1:
                            u = 1 - t
                            values.append(u * u * u * p0 + 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t * p3)
            previous = placed[-1]
    if not xs:
        return None
    return (min(xs), min(ys), max(xs), max(ys))


def join_bounds(first: Optional[Bounds], second: Optional[Bounds]) -> Optional[Bounds]:
    if first is None or second is None:
        return first or second
    return (min(first[0], second[0]), min(first[1], second[1]), max(first[2], second[2]), max(first[3], second[3]))


def _area(polygon: Sequence[Point]) -> float:
    total = 0.0
    for i, p in enumerate(polygon):
        q = polygon[i - 1]
        total += q[0] * p[1] - p[0] * q[1]
    return total / 2


def convex_polygon(points: Sequence[Point]) -> Optional[List[Point]]:
    """points as a polygon with positive area, or None unless it is convex."""
    polygon: List[Point] = []
    for p in points:
        if not polygon or math.hypot(p[0] - polygon[-1][0], p[1] - polygon[-1][1]) > 1e-9:
            polygon.append(p)
    while len(polygon) > 1 and math.hypot(polygon[0][0] - polygon[-1][0], polygon[0][1] - polygon[-1][1]) <= 1e-9:
        polygon.pop()
    area = _area(polygon)
    if len(polygon) < 3 or abs(area) < 1e-12:
        return None
    if area < 0:
        polygon.reverse()
    turned = 0.0
    for i, p in enumerate(polygon):
        before, after = polygon[i - 1], polygon[(i + 1) % len(polygon)]
        angle = math.atan2(after[1] - p[1], after[0] - p[0]) - math.atan2(p[1] - before[1], p[0] - before[0])
        while angle <= -math.pi:
            angle += 2 * math.pi
        while angle > math.pi:
            angle -= 2 * math.pi
        if angle < -0.01:
            return None
        turned += angle
    # A star also turns one way only, but goes around more than once
    return polygon if abs(turned - 2 * math.pi) < 0.1 else None


def _edges(polygon: Sequence[Point]) -> List[Tuple[float, float, float]]:
    """(nx, ny, offset) per side, where nx*x + ny*y + offset is the distance inside of it."""
    edges = []
    for i, p in enumerate(polygon):
        q = polygon[i - 1]
        length = math.hypot(p[0] - q[0], p[1] - q[1])
        if length > 0:
            nx, ny = -(p[1] - q[1]) / length, (p[0] - q[0]) / length
            edges.append((nx, ny, -(nx * q[0] + ny * q[1])))
    return edges


def relation(points: Sequence[Point], polygon: Sequence[Point], margin: Matrix, tolerance: float) -> str:
    """Where points lie against a convex polygon: "inside", "outside" (all beyond one side) or
    "crossing". margin is the matrix that turns a unit circle into the space each point needs
    around it, such as half of a stroke's width; all zeros for none."""
    inside = True
    for nx, ny, offset in _edges(polygon):
        reach = math.hypot(margin[0] * nx + margin[1] * ny, margin[2] * nx + margin[3] * ny)
        distances = [nx * x + ny * y + offset for x, y in points]
        if not distances or max(distances) + reach <= 1e-6:
            return "outside"
        if min(distances) - reach < -tolerance:
            inside = False
    return "inside" if inside else "crossing"


def cut_polygon(points: Sequence[Point], polygon: Sequence[Point]) -> List[Point]:
    """The part of a closed line of points inside a convex polygon (Sutherland-Hodgman). Sides that
    only join separate parts run along the polygon's edge and enclose nothing."""
    result = list(points)
    for nx, ny, offset in _edges(polygon):
        if not result:
            break
        kept: List[Point] = []
        previous = result[-1]
        before = nx * previous[0] + ny * previous[1] + offset
        for p in result:
            distance = nx * p[0] + ny * p[1] + offset
            if (distance >= 0) != (before >= 0):
                t = before / (before - distance)
                kept.append((previous[0] + t * (p[0] - previous[0]), previous[1] + t * (p[1] - previous[1])))
            if distance >= 0:
                kept.append(p)
            previous, before = p, distance
        result = kept
    return result if abs(_area(result)) > 1e-12 or len(result) > 2 else []
