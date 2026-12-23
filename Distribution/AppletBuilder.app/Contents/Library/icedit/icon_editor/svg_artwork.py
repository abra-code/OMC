"""Reads one layer's SVG file and turns it into plain shapes for a flat SVG icon.

The file may come from anyone, so nothing of it is copied through: each shape is read, checked and
written again from a short list of elements and attributes. Links, scripts, event handlers and
unknown elements therefore cannot reach the icon. A file that declares entities is refused, since
a small one can expand without limit.

What a plain shape cannot show is reported through the warn function given by the caller, by the
name of the SVG feature.
"""

import base64
import binascii
import math
import re
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field, replace
from typing import Callable, Dict, List, Optional, Sequence, Tuple, Union
from xml.parsers import expat

from icon_editor import svg_geometry as geometry
from icon_editor.bitmap import MAX_PIXELS, Bitmap
from icon_editor.flat_color import Color, hex_text, parse_svg_color
from icon_editor.svg_geometry import IDENTITY, Bounds, Contour, Matrix, Point, number_text
from icon_editor.svg_style import StyleSheet, parse_declarations

SVG_NAMESPACE = "http://www.w3.org/2000/svg"
XLINK_HREF = "{http://www.w3.org/1999/xlink}href"

MAX_FILE_BYTES = 16 * 1024 * 1024
MAX_DEPTH = 100
# libxml2, which librsvg reads SVG with, refuses a file with an attribute of 10 million characters.
# A bitmap is written in base64, 4 characters for 3 bytes.
MAX_BITMAP_BYTES = 7000000
# All the layers of an icon together, as they are written
MAX_LAYERS_BYTES = 16 * 1024 * 1024
# From this size a bitmap is worth a note
LARGE_BITMAP_BYTES = 256 * 1024
# The pixels of bitmaps with see-through parts are read to fill and to trim them, each time one is
# drawn. This many pixels may be drawn so in one file: as many as the largest bitmap has.
MAX_SEE_THROUGH_PIXELS = MAX_PIXELS
MAX_SHAPES = 20000
# Counted as drawn, so with every repeat by <use>
MAX_ELEMENTS = 100000
# Curves are cut into lines to measure and trim them, so their number decides time and memory
MAX_CURVES = 100000

# How far apart, in artboard points, two outlines may lie and still count as the same: too small to
# see at 1024 pixels.
CUT_TOLERANCE = 0.5
CURVE_TOLERANCE = 0.05


class ArtworkError(ValueError):
    """The file cannot be drawn at all. The message says why."""


@dataclass(frozen=True)
class Gradient:
    kind: str  # "linear" or "radial"
    geometry: Tuple[Tuple[str, float], ...]  # x1, y1, x2, y2 or cx, cy, r, fx, fy
    in_box: bool  # coordinates are 0 to 1 of the shape's box (objectBoundingBox)
    matrix: Matrix
    spread: str
    stops: Tuple[Tuple[float, Color], ...]


Paint = Union[Color, Gradient]


@dataclass
class Shape:
    """One thing to draw. tag and attributes are its SVG element; outline is the same geometry for
    measuring and cutting. matrix places it on the layer's canvas."""

    tag: str
    attributes: Dict[str, str]
    outline: List[Contour]
    matrix: Matrix
    fill: Optional[Paint] = None
    fill_opacity: float = 1.0
    even_odd: bool = False
    stroke: Optional[Paint] = None
    stroke_opacity: float = 1.0
    stroke_width: float = 1.0
    stroke_attributes: Dict[str, str] = field(default_factory=dict)
    opacity: float = 1.0
    # For text: (position attributes, text) of each part
    runs: List[Tuple[Dict[str, str], str]] = field(default_factory=list)
    bitmap: Optional[Bitmap] = None

    def stroke_margin(self) -> Matrix:
        """Turns a unit circle into the reach of the stroke around the outline, on the canvas."""
        if self.stroke is None:
            return (0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
        half = self.stroke_width / 2
        m = self.matrix
        return (m[0] * half, m[1] * half, m[2] * half, m[3] * half, 0.0, 0.0)

    def bounds(self) -> Optional[Bounds]:
        """The box of what is painted, on the canvas."""
        box = geometry.outline_bounds(self.outline, self.matrix)
        if box is None:
            return None
        m = self.stroke_margin()
        x, y = math.hypot(m[0], m[2]), math.hypot(m[1], m[3])
        return (box[0] - x, box[1] - y, box[2] + x, box[3] + y)

    def fits(self, polygon: Sequence[Point], tolerance: float) -> bool:
        """Whether all of the shape lies inside a convex polygon on the canvas."""
        points = [p for c in self.outline if c[1] for p in geometry.flatten(c, self.matrix, tolerance / 10)]
        return geometry.relation(points, polygon, self.stroke_margin(), tolerance) == "inside"


@dataclass
class _Picture:
    """What an <image> holds, read once however often references draw it."""
    # Its base64 text until it is first drawn; None when it is not a PNG or JPEG inside the file
    text: Optional[str]
    bitmap: Optional[Bitmap] = None
    problem: str = ""


@dataclass
class Group:
    """Shapes that fade together."""

    opacity: float
    items: "List[Item]"


Item = Union[Shape, Group]


@dataclass
class Artwork:
    items: List[Item]
    width: float
    height: float

    def shapes(self) -> List[Shape]:
        return list(all_shapes(self.items))

    def painted_bounds(self) -> Optional[Bounds]:
        box: Optional[Bounds] = None
        for shape in self.shapes():
            box = geometry.join_bounds(box, shape.bounds())
        return box


def all_shapes(items: Sequence[Item]):
    for item in items:
        if isinstance(item, Group):
            yield from all_shapes(item.items)
        else:
            yield item


def parse_svg(data: bytes) -> ET.Element:
    """The root element of an SVG file. ArtworkError when it is not one, or declares entities."""
    if len(data) > MAX_FILE_BYTES:
        raise ArtworkError("the file is larger than %d MB" % (MAX_FILE_BYTES // (1024 * 1024)))
    builder = ET.TreeBuilder()
    depth = 0

    def name_of(name: str) -> str:
        return "{" + name if "}" in name else name

    def start(name: str, attributes: Dict[str, str]) -> None:
        nonlocal depth
        depth += 1
        if depth > MAX_DEPTH:
            raise ArtworkError("its elements are nested more than %d deep" % MAX_DEPTH)
        builder.start(name_of(name), {name_of(k): v for k, v in attributes.items()})

    def end(name: str) -> None:
        nonlocal depth
        depth -= 1
        builder.end(name_of(name))

    def entity(*_: object) -> None:
        raise ArtworkError("it declares XML entities, which are refused")

    parser = expat.ParserCreate(namespace_separator="}")
    parser.buffer_text = True
    parser.StartElementHandler = start
    parser.EndElementHandler = end
    parser.CharacterDataHandler = builder.data
    parser.EntityDeclHandler = entity
    try:
        parser.Parse(data, True)
        root = builder.close()
    except (expat.ExpatError, LookupError, ValueError, AssertionError) as error:
        if isinstance(error, ArtworkError):
            raise
        raise ArtworkError("not a readable SVG file (%s)" % error) from None
    if local_name(root) != "svg":
        raise ArtworkError("not an SVG file")
    return root


def local_name(element: ET.Element) -> str:
    """The element's name when it belongs to SVG (or to no namespace), else an empty string."""
    tag = element.tag
    if not isinstance(tag, str):
        return ""
    if tag.startswith("{"):
        namespace, name = tag[1:].split("}", 1)
        return name if namespace == SVG_NAMESPACE else ""
    return tag


# Icon Composer's own reading of physical units: 72 to an inch, so a point is one unit.
_UNITS = {"": 1.0, "px": 1.0, "pt": 1.0, "pc": 12.0, "in": 72.0, "cm": 72 / 2.54, "mm": 72 / 25.4}
_LENGTH = re.compile(r"\s*(%s)\s*([a-zA-Z]*|%%)\s*" % geometry.NUMBER.pattern)


def parse_length(text: Optional[str], whole: Optional[float]) -> Optional[float]:
    """A length in user units, or None when there is none or it cannot be read. A percentage is of
    whole; without a whole it cannot be read."""
    match = _LENGTH.fullmatch(text or "")
    if not match:
        return None
    value, unit = float(match.group(1)), match.group(2).lower()
    if unit == "%":
        if whole is None:
            return None
        value *= whole / 100
    elif unit in _UNITS:
        value *= _UNITS[unit]
    else:
        return None
    return value if abs(value) <= geometry.MAX_COORDINATE else None


def parse_view_box(text: Optional[str]) -> Optional[Tuple[float, float, float, float]]:
    try:
        v = geometry.parse_numbers(text or "")
    except ValueError:
        return None
    return (v[0], v[1], v[2], v[3]) if len(v) == 4 and v[2] > 0 and v[3] > 0 else None


def view_box_matrix(box: Tuple[float, float, float, float], width: float, height: float, aspect: str) -> Matrix:
    """Places a viewBox in a width x height area, as preserveAspectRatio says."""
    words = [w for w in aspect.split() if w != "defer"] or ["xMidYMid"]
    sx, sy = width / box[2], height / box[3]
    if words[0] == "none":
        return geometry.multiply(geometry.scaling(sx, sy), geometry.translation(-box[0], -box[1]))
    scale = max(sx, sy) if words[1:] == ["slice"] else min(sx, sy)
    share = {"Min": 0.0, "Mid": 0.5, "Max": 1.0}
    x_share, y_share = share.get(words[0][1:4], 0.5), share.get(words[0][5:8], 0.5)
    return (scale, 0.0, 0.0, scale,
            (width - box[2] * scale) * x_share - box[0] * scale,
            (height - box[3] * scale) * y_share - box[1] * scale)


# The properties read from an element, with their values at the root. Those in the first table pass
# to an element's children.
INHERITED = {
    "color": "black",
    "fill": "black",
    "fill-opacity": "1",
    "fill-rule": "nonzero",
    "stroke": "none",
    "stroke-opacity": "1",
    "stroke-width": "1",
    "stroke-linecap": "butt",
    "stroke-linejoin": "miter",
    "stroke-miterlimit": "4",
    "stroke-dasharray": "none",
    "stroke-dashoffset": "0",
    "visibility": "visible",
    "marker-start": "none",
    "marker-mid": "none",
    "marker-end": "none",
    "paint-order": "normal",
    "font-family": "sans-serif",
    "font-size": "16",
    "font-style": "normal",
    "font-weight": "normal",
    "text-anchor": "start",
}
NOT_INHERITED = {
    "display": "inline",
    "opacity": "1",
    "stop-color": "black",
    "stop-opacity": "1",
    "clip-path": "none",
    "mask": "none",
    "filter": "none",
    "overflow": "hidden",
    "mask-type": "luminance",
}
# Properties that change the drawing and have no counterpart here, with the values that do nothing
UNSUPPORTED = {
    "mix-blend-mode": ("normal",),
    "vector-effect": ("none",),
    "transform": ("none",),  # as a style; the attribute is read
    "d": (),
    "clip": ("auto",),
}
Style = Dict[str, str]

_URL = re.compile(r"url\(\s*(['\"]?)#([^'\")]+)\1\s*\)\s*(.*)", re.DOTALL)
_ANIMATION = {"animate", "animateTransform", "animateMotion", "animateColor", "set"}
_CONTAINERS = {"g", "a"}
_DRAWN = {"path", "rect", "circle", "ellipse", "line", "polyline", "polygon"}
# Elements that draw nothing where they stand
_SILENT = {"defs", "title", "desc", "metadata", "linearGradient", "radialGradient", "clipPath", "mask",
           "marker", "pattern", "symbol", "filter", "script", "view", "cursor", "color-profile", "style"} | _ANIMATION


def parse_opacity(text: str) -> float:
    text = text.strip()
    try:
        value = float(text[:-1]) / 100 if text.endswith("%") else float(text)
    except ValueError:
        return 1.0
    return min(1.0, max(0.0, value)) if math.isfinite(value) else 1.0


class ArtworkReader:
    """Turns one SVG file into an Artwork."""

    def __init__(self, data: bytes, warn: Callable[[str], None]):
        self.root = parse_svg(data)
        self.warn = warn
        self.by_id: Dict[str, ET.Element] = {}
        self.parents = {child: parent for parent in self.root.iter() for child in parent}
        self.own_values: Dict[ET.Element, Dict[str, str]] = {}
        # Ids of the elements being drawn through a reference, to notice one that leads to itself
        self.following: List[str] = []
        # True while reading a clip path, where only outlines matter
        self.outlines_only = False
        self.element_count = 0
        self.curve_count = 0
        # How many elements are being drawn, one inside the other
        self.depth = 0
        self.tolerance = CUT_TOLERANCE
        sheets = []
        for element in self.root.iter():
            name = local_name(element)
            if name == "style":
                sheets.append("".join(element.itertext()))
            elif name in _ANIMATION:
                warn("animation is not supported; the artwork is drawn as without it")
            identifier = element.get("id")
            if identifier and identifier not in self.by_id:
                self.by_id[identifier] = element
        self.sheet = StyleSheet("\n".join(sheets), warn)
        self.gradients: Dict[Tuple[int, float, float, str], Optional[Paint]] = {}
        self.shape_count = 0
        self.pictures: Dict[ET.Element, _Picture] = {}
        self.see_through_pixels = 0

    def read(self) -> Artwork:
        root = self.root
        box = parse_view_box(root.get("viewBox"))
        width, height = parse_length(root.get("width"), None), parse_length(root.get("height"), None)
        if width is None or height is None:
            # Icon Composer takes the viewBox's size unless both width and height are given
            width, height = (box[2], box[3]) if box else (None, None)
        elif width <= 0 or height <= 0:
            raise ArtworkError("its width or height is zero")
        matrix = IDENTITY
        viewport = (100.0, 100.0)
        if width is not None and height is not None:
            viewport = (box[2], box[3]) if box else (width, height)
            if box:
                matrix = view_box_matrix(box, width, height, root.get("preserveAspectRatio") or "")
        self.tolerance = CUT_TOLERANCE * max(viewport if width is None or height is None else (width, height)) / 1024
        style = self.style_of(root, dict(INHERITED))
        items = self.contents(root, style, matrix, viewport)
        opacity = parse_opacity(style["opacity"])
        if opacity < 1 and items:
            items = [Group(opacity, items)]
        artwork = Artwork(items, width or 0.0, height or 0.0)
        if width is None or height is None:
            # No size at all: Icon Composer centers what is painted
            bounds = artwork.painted_bounds()
            if bounds is None or bounds[2] <= bounds[0] or bounds[3] <= bounds[1]:
                raise ArtworkError("it has no size and draws nothing")
            for shape in artwork.shapes():
                shape.matrix = geometry.multiply(geometry.translation(-bounds[0], -bounds[1]), shape.matrix)
            artwork.width, artwork.height = bounds[2] - bounds[0], bounds[3] - bounds[1]
        return artwork

    # Style

    def declarations(self, element: ET.Element) -> Dict[str, str]:
        """The element's own property values, before inheritance. Style sheets are stronger than
        attributes, a style attribute is stronger than both, and !important is above all."""
        if element in self.own_values:
            return self.own_values[element]
        values = {k: v.strip() for k, v in element.attrib.items() if k != "transform" and k != "d"}
        important: Dict[str, str] = {}
        for declared in self.sheet.matching(element, self.parents) + [parse_declarations(element.get("style") or "")]:
            for name, (value, is_important) in declared.items():
                (important if is_important else values)[name] = value
        values.update(important)
        for name, harmless in UNSUPPORTED.items():
            if name in values and values[name] not in harmless:
                # %r: the value is the file's and may hold a line break, which would start a line of its own
                self.warn("%s: %r is not supported, and is ignored" % (name, values[name][:40]))
        values = {k: v for k, v in values.items() if k in INHERITED or k in NOT_INHERITED}
        self.own_values[element] = values
        return values

    def style_of(self, element: ET.Element, parent: Style) -> Style:
        style = {k: parent[k] for k in INHERITED}
        style.update(NOT_INHERITED)
        for name, value in self.declarations(element).items():
            if value == "inherit":
                value = parent.get(name, NOT_INHERITED.get(name, ""))
            elif name in ("fill", "stroke", "color", "stop-color"):
                known = value in ("none", "currentColor", "currentcolor") or value.startswith("url(")
                if not known and parse_svg_color(value) is None:
                    self.warn("color %r is not understood, and is ignored" % value[:40])
                    continue
                if name == "color" and value.lower() == "currentcolor":
                    continue
            style[name] = value
        return style

    def href(self, element: ET.Element) -> str:
        return (element.get("href") or element.get(XLINK_HREF) or "").strip()

    # The element tree

    def contents(self, element: ET.Element, style: Style, matrix: Matrix, viewport: Tuple[float, float]) -> List[Item]:
        items: List[Item] = []
        for child in element:
            items.extend(self.element(child, style, matrix, viewport))
        return items

    def element(self, element: ET.Element, parent: Style, matrix: Matrix, viewport: Tuple[float, float]) -> List[Item]:
        """What an element draws, with the opacity of the element itself."""
        # The file's own nesting is limited when it is read; references can nest what they draw
        # deeper than that, and each level costs a few stack frames here and when it is written.
        self.depth += 1
        try:
            if self.depth > MAX_DEPTH:
                raise ArtworkError("what it draws is nested more than %d deep, counting references" % MAX_DEPTH)
            return self._element(element, parent, matrix, viewport)
        finally:
            self.depth -= 1

    def _element(self, element: ET.Element, parent: Style, matrix: Matrix, viewport: Tuple[float, float]) -> List[Item]:
        name = local_name(element)
        if not name or name in _SILENT:
            return []
        self.element_count += 1
        if self.element_count > MAX_ELEMENTS:
            raise ArtworkError("it draws more than %d elements" % MAX_ELEMENTS)
        style = self.style_of(element, parent)
        if style["display"] == "none":
            return []
        try:
            matrix = geometry.multiply(matrix, geometry.parse_transform(element.get("transform")))
        except ValueError as error:
            self.warn("<%s> is not drawn: %s" % (name, error))
            return []
        if not all(abs(v) <= geometry.MAX_COORDINATE for v in matrix):
            self.warn("<%s> is not drawn: its transforms are out of range" % name)
            return []
        items = self.drawing(name, element, style, matrix, viewport)
        if not items:
            return []
        items = self.with_effects(items, style, matrix, viewport)
        opacity = parse_opacity(style["opacity"])
        if opacity < 1 and items:
            if len(items) == 1:
                items[0].opacity *= opacity
            else:
                items = [Group(opacity, items)]
        return items

    def drawing(self, name: str, element: ET.Element, style: Style, matrix: Matrix,
                viewport: Tuple[float, float]) -> List[Item]:
        if name in _CONTAINERS:
            return self.contents(element, style, matrix, viewport)
        if name in _DRAWN:
            return self.shape(name, element, style, matrix, viewport)
        if name == "use":
            return self.use(element, style, matrix, viewport)
        if name == "svg":
            x, y = parse_length(element.get("x"), viewport[0]) or 0.0, parse_length(element.get("y"), viewport[1]) or 0.0
            return self.inner_canvas(element, element, style, geometry.multiply(matrix, geometry.translation(x, y)), viewport)
        if name == "switch":
            for child in element:
                kind = local_name(child)
                if kind and kind != "foreignObject" and child.get("requiredExtensions") is None:
                    return self.element(child, style, matrix, viewport)
            return []
        if name == "image":
            return self.image(element, style, matrix, viewport)
        if name == "text":
            return self.text(element, style, matrix, viewport)
        self.warn("<%s> is not supported, and is not drawn" % name)
        return []

    def referred(self, target: str) -> Optional[ET.Element]:
        """The element of "#id", unless it is being drawn already."""
        identifier = target[1:] if target.startswith("#") else ""
        if identifier in self.following:
            self.warn("a reference to %r leads back to itself, and is not drawn" % identifier[:40])
            return None
        found = self.by_id.get(identifier)
        if found is None:
            self.warn("a reference to %r is not followed: it is not in the file" % target[:40])
        return found

    def use(self, element: ET.Element, style: Style, matrix: Matrix, viewport: Tuple[float, float]) -> List[Item]:
        target = self.href(element)
        found = self.referred(target)
        if found is None:
            return []
        x, y = parse_length(element.get("x"), viewport[0]) or 0.0, parse_length(element.get("y"), viewport[1]) or 0.0
        matrix = geometry.multiply(matrix, geometry.translation(x, y))
        self.following.append(target[1:])
        try:
            if len(self.following) > MAX_DEPTH // 4:
                raise ArtworkError("its references are nested more than %d deep" % (MAX_DEPTH // 4))
            if local_name(found) in ("symbol", "svg"):
                inner = self.style_of(found, style)
                items = self.inner_canvas(found, element, inner, matrix, viewport)
                opacity = parse_opacity(inner["opacity"])
                return [Group(opacity, items)] if opacity < 1 and items else items
            return self.element(found, style, matrix, viewport)
        finally:
            self.following.pop()

    def inner_canvas(self, element: ET.Element, sized_by: ET.Element, style: Style, matrix: Matrix,
                     viewport: Tuple[float, float]) -> List[Item]:
        """A nested <svg>, or a <symbol> or <svg> drawn by the <use> that gives its size, as shapes on
        the outer canvas."""
        size = []
        for key, whole in (("width", viewport[0]), ("height", viewport[1])):
            value = parse_length(sized_by.get(key), whole)
            if value is None:
                value = parse_length(element.get(key), whole) if local_name(element) == "svg" else None
            size.append(whole if value is None else value)
        width, height = size
        if width <= 0 or height <= 0:
            return []
        box = parse_view_box(element.get("viewBox"))
        inside = matrix
        if box:
            inside = geometry.multiply(matrix, view_box_matrix(box, width, height, element.get("preserveAspectRatio") or ""))
        items = self.contents(element, style, inside, (box[2], box[3]) if box else (width, height))
        if style["overflow"] in ("visible", "auto"):
            return items
        edge = [geometry.apply(matrix, p) for p in ((0.0, 0.0), (width, 0.0), (width, height), (0.0, height))]
        return cut_items(items, edge, self.tolerance, lambda shape: self.warn(
            "the part of a <%s> outside its <%s> is not cut off" % (shape.tag, local_name(element))))

    # Clipping and masks

    def with_effects(self, items: List[Item], style: Style, matrix: Matrix, viewport: Tuple[float, float]) -> List[Item]:
        if style["filter"] != "none":
            self.warn("a filter (such as a shadow or blur) is not supported; the shape is drawn without it")
        for name, what in (("clip-path", "clipping (clip-path)"), ("mask", "a mask")):
            if style[name] == "none" or not items:
                continue
            match = _URL.fullmatch(style[name])
            found = self.referred("#" + match.group(2).strip()) if match else None
            kind = "clipPath" if name == "clip-path" else "mask"
            if match and found is None:
                continue  # reported, and with no such clip path everything is drawn
            polygons = None
            if match and found is not None and local_name(found) == kind:
                self.following.append(match.group(2).strip())
                try:
                    polygons = self.windows(found, items, style, matrix, viewport)
                finally:
                    self.following.pop()
            if polygons is None:
                self.warn("%s is not supported here; the shape is drawn without it" % what)
                continue
            items = self.through_windows(items, polygons, what)
        return items

    def windows(self, element: ET.Element, items: List[Item], style: Style, matrix: Matrix,
                viewport: Tuple[float, float]) -> Optional[List[List[Point]]]:
        """The convex shapes that a <clipPath> or <mask> lets its contents through, on the canvas.
        None when it is anything else, such as a hollow shape or a fading mask."""
        is_clip = local_name(element) == "clipPath"
        own = self.style_of(element, self.inherited_style(self.parents[element])) if element in self.parents else {}
        if not own or own["clip-path"] != "none" or own["mask"] != "none":
            return None
        try:
            matrix = geometry.multiply(matrix, geometry.parse_transform(element.get("transform") if is_clip else None))
        except ValueError:
            return None
        if element.get("clipPathUnits" if is_clip else "maskContentUnits") == "objectBoundingBox":
            back = geometry.inverse(matrix)
            box: Optional[Bounds] = None
            for shape in all_shapes(items):
                if back is not None:
                    box = geometry.join_bounds(box, geometry.outline_bounds(
                        shape.outline, geometry.multiply(back, shape.matrix)))
            if box is None:
                return None
            matrix = geometry.multiply(matrix, (box[2] - box[0], 0.0, 0.0, box[3] - box[1], box[0], box[1]))
        before = self.outlines_only
        self.outlines_only = is_clip
        try:
            shapes = list(self.contents(element, own, matrix, viewport))
        finally:
            self.outlines_only = before
        if not is_clip and len(shapes) != 1:
            return None
        polygons = []
        for shape in shapes:
            if isinstance(shape, Group) or shape.tag in ("text", "image"):
                return None
            if not is_clip:
                # Only a mask that is all there or not there at all does what a clip path does
                if not isinstance(shape.fill, tuple) or shape.stroke is not None:
                    return None
                if shape.opacity * shape.fill_opacity * shape.fill[3] < 0.999:
                    return None
                if own["mask-type"] != "alpha" and min(shape.fill[:3]) < 0.999:
                    return None
            contours = [c for c in shape.outline if c[1]]
            if len(contours) != 1:
                return None
            polygon = geometry.convex_polygon(geometry.flatten(contours[0], shape.matrix, self.tolerance / 10))
            if polygon is None:
                return None
            polygons.append(polygon)
        return polygons

    def through_windows(self, items: List[Item], polygons: List[List[Point]], what: str) -> List[Item]:
        if not polygons:
            return []
        if len(polygons) == 1:
            return cut_items(items, polygons[0], self.tolerance, lambda shape: self.warn(
                "%s of a <%s> is not supported here; it is drawn whole" % (what, shape.tag)))
        for shape in all_shapes(items):
            if not any(shape.fits(polygon, self.tolerance) for polygon in polygons):
                self.warn("%s by several shapes is not supported; the artwork is drawn without it" % what)
                break
        return items

    # Shapes

    def shape(self, name: str, element: ET.Element, style: Style, matrix: Matrix,
              viewport: Tuple[float, float]) -> List[Item]:
        if style["visibility"] != "visible":
            return []
        self.count_shape()
        outline, tag, attributes = self.outline(name, element, viewport)
        if not outline or geometry.inverse(matrix) is None:
            return []
        self.curve_count += sum(len(segment) == 3 for contour in outline for segment in contour[1])
        if self.curve_count > MAX_CURVES:
            raise ArtworkError("it draws more than %d curves" % MAX_CURVES)
        shape = Shape(tag, attributes, outline, matrix)
        if self.outlines_only:
            shape.fill = (0.0, 0.0, 0.0, 1.0)
            return [shape]
        self.paint(shape, style, viewport)
        if name in ("path", "line", "polyline", "polygon"):
            if any(style[k] != "none" for k in ("marker-start", "marker-mid", "marker-end")):
                self.warn("line markers (marker) are not supported, and are not drawn")
        if shape.fill is None and shape.stroke is None:
            return []
        order = style["paint-order"].split()
        if shape.fill is not None and shape.stroke is not None and "stroke" in order:
            if "fill" not in order or order.index("stroke") < order.index("fill"):
                return [replace(shape, fill=None), replace(shape, stroke=None)]
        return [shape]

    def image(self, element: ET.Element, style: Style, matrix: Matrix, viewport: Tuple[float, float]) -> List[Item]:
        """A PNG or JPEG inside the file. A link to a picture elsewhere is not followed."""
        picture = self.pictures.get(element)
        if picture is None:
            href = self.href(element)
            match = re.match(r"data:image/(?:png|jpe?g)\s*;\s*base64\s*,", href[:100], re.IGNORECASE)
            picture = self.pictures[element] = _Picture(href[match.end():] if match else None)
        if picture.text is None and picture.bitmap is None and not picture.problem:
            self.warn("an <image> that is not a PNG or JPEG inside the file is not supported, and is not drawn")
            return []
        if style["visibility"] != "visible":
            return []
        self.count_shape()
        if picture.text is not None:
            text, picture.text = picture.text, None
            try:
                picture.bitmap = Bitmap(base64.b64decode("".join(text.split()), validate=True))
            except (ValueError, binascii.Error) as error:
                picture.problem = "an <image> is not drawn: %s" % error
        bitmap = picture.bitmap
        if bitmap is None:
            self.warn(picture.problem)
            return []
        if bitmap.pixels_to_read:
            self.see_through_pixels += bitmap.pixels_to_read
            if self.see_through_pixels > MAX_SEE_THROUGH_PIXELS:
                self.warn("an <image> is not drawn: the file's bitmaps with see-through parts hold more than %d million "
                          "pixels together, counting each time one is drawn" % (MAX_SEE_THROUGH_PIXELS // 1000000))
                return []
        wide, high = bitmap.turned_size
        width = parse_length(element.get("width"), viewport[0])
        height = parse_length(element.get("height"), viewport[1])
        if width is None:
            width = wide if height is None else height * wide / high
        if height is None:
            height = width * high / wide
        if width <= 0 or height <= 0 or geometry.inverse(matrix) is None:
            return []
        x, y = parse_length(element.get("x"), viewport[0]) or 0.0, parse_length(element.get("y"), viewport[1]) or 0.0
        area = geometry.multiply(matrix, geometry.translation(x, y))
        aspect = element.get("preserveAspectRatio") or ""
        placed = geometry.multiply(area, view_box_matrix((0.0, 0.0, wide, high), width, height, aspect))
        edge = [geometry.apply(area, p) for p in ((0.0, 0.0), (width, 0.0), (width, height), (0.0, height))]
        return cut_items([bitmap_shape(bitmap, placed)], edge, self.tolerance, lambda _: self.warn(
            "the part of an <image> outside its own area is not cut off"))

    def text(self, element: ET.Element, style: Style, matrix: Matrix, viewport: Tuple[float, float]) -> List[Item]:
        """Text stays text. Its font is whatever the viewer has under that name, so it is reported."""
        if style["visibility"] != "visible" or geometry.inverse(matrix) is None:
            return []
        self.count_shape()
        size = parse_length(style["font-size"], None) or 16.0
        runs: List[Tuple[Dict[str, str], str]] = []

        def positions(e: ET.Element) -> Dict[str, str]:
            found = {}
            for name in ("x", "y", "dx", "dy"):
                words = (e.get(name) or "").replace(",", " ").split()
                value = parse_length(words[0], viewport[name[-1] == "y"]) if words else None
                if value is not None:
                    found[name] = number_text(value)
                if len(words) > 1:
                    self.warn("places for single letters of a text are not supported")
            return found

        def add(at: Dict[str, str], text: Optional[str]) -> None:
            words = re.sub(r"\s+", " ", text or "")
            if words.strip() or (words and runs):
                runs.append((at, words))

        add({}, element.text)
        for child in element:
            if local_name(child) == "tspan" and len(child) == 0:
                if any(self.declarations(child).get(k, style[k]) != style[k] for k in ("fill", "stroke", "font-size", "font-weight")):
                    self.warn("a <tspan> with a style of its own is drawn in the style of its text")
                add(positions(child), child.text)
            elif local_name(child):
                self.warn("<%s> inside a text is not supported, and is not drawn" % local_name(child))
            add({}, child.tail)
        if not runs:
            return []
        runs[0] = (runs[0][0], runs[0][1].lstrip())
        runs[-1] = (runs[-1][0], runs[-1][1].rstrip())
        attributes = positions(element)
        attributes["font-size"] = number_text(size)
        for name in ("font-family", "font-style", "font-weight", "text-anchor"):
            if style[name] != INHERITED[name] or name == "font-family":
                attributes[name] = style[name]
        # The real width is known only where it is drawn. This guess serves the size of a gradient.
        width = 0.6 * size * max(len(text) for _, text in runs)
        first = {**attributes, **runs[0][0]}
        x, y = float(first.get("x", "0")), float(first.get("y", "0"))
        x -= width * {"middle": 0.5, "end": 1.0}.get(style["text-anchor"], 0.0)
        shape = Shape("text", attributes, geometry.rect_outline(x, y - 0.8 * size, width, size), matrix, runs=runs)
        if self.outlines_only:
            shape.fill = (0.0, 0.0, 0.0, 1.0)
            return [shape]
        self.paint(shape, style, viewport)
        if shape.fill is None and shape.stroke is None:
            return []
        self.warn("text is drawn in the fonts of the system that shows it; turn it into outlines to keep its look")
        return [shape]

    def count_shape(self) -> None:
        self.shape_count += 1
        if self.shape_count > MAX_SHAPES:
            raise ArtworkError("it draws more than %d shapes" % MAX_SHAPES)

    def outline(self, name: str, element: ET.Element,
                viewport: Tuple[float, float]) -> Tuple[List[Contour], str, Dict[str, str]]:
        """An element's outline, and the tag and attributes that draw it."""

        def length(key: str, whole: float, default: float = 0.0) -> float:
            text = element.get(key)
            if text is None or text.strip() == "auto":
                return default
            value = parse_length(text, whole)
            if value is None:
                self.warn("%s=%r of <%s> is not understood" % (key, text[:40], name))
                return default
            return value

        width, height = viewport
        diagonal = math.hypot(width, height) / math.sqrt(2)
        if name == "path":
            text, outline, complete = geometry.parse_path(element.get("d") or "")
            if not complete:
                self.warn("path data has an error; the path is drawn up to it")
            return outline, "path", {"d": text}
        if name == "rect":
            x, y = length("x", width), length("y", height)
            w, h = length("width", width), length("height", height)
            if w <= 0 or h <= 0:
                return [], "rect", {}
            rx, ry = length("rx", width, -1.0), length("ry", height, -1.0)
            rx, ry = (ry if rx < 0 else rx), (rx if ry < 0 else ry)
            rx, ry = min(max(rx, 0.0), w / 2), min(max(ry, 0.0), h / 2)
            attributes = {"x": x, "y": y, "width": w, "height": h}
            if rx > 0 and ry > 0:
                attributes.update(rx=rx, ry=ry)
            return geometry.rect_outline(x, y, w, h, rx, ry), "rect", _numbers(attributes)
        if name in ("circle", "ellipse"):
            cx, cy = length("cx", width), length("cy", height)
            if name == "circle":
                rx = ry = length("r", diagonal)
                attributes = {"cx": cx, "cy": cy, "r": rx}
            else:
                rx, ry = length("rx", width, -1.0), length("ry", height, -1.0)
                rx, ry = (ry if rx < 0 else rx), (rx if ry < 0 else ry)
                attributes = {"cx": cx, "cy": cy, "rx": rx, "ry": ry}
            if rx <= 0 or ry <= 0:
                return [], name, {}
            return geometry.ellipse_outline(cx, cy, rx, ry), name, _numbers(attributes)
        if name == "line":
            points = [(length("x1", width), length("y1", height)), (length("x2", width), length("y2", height))]
            attributes = dict(zip(("x1", "y1", "x2", "y2"), points[0] + points[1]))
            return [(points[0], [(points[1],)], False)], "line", _numbers(attributes)
        try:
            v = geometry.parse_numbers(element.get("points") or "")
        except ValueError:
            self.warn("points of <%s> are not understood; it is not drawn" % name)
            return [], name, {}
        points = list(zip(v[0::2], v[1::2]))
        if len(points) < 2:
            return [], name, {}
        text = " ".join("%s,%s" % (number_text(x), number_text(y)) for x, y in points)
        return [(points[0], [(p,) for p in points[1:]], name == "polygon")], name, {"points": text}

    # Paint

    def paint(self, shape: Shape, style: Style, viewport: Tuple[float, float]) -> None:
        shape.even_odd = style["fill-rule"] == "evenodd"
        if shape.tag != "line":
            shape.fill = self.resolve_paint(style["fill"], style, viewport)
            shape.fill_opacity = parse_opacity(style["fill-opacity"])
            if shape.fill_opacity == 0 or _is_clear(shape.fill):
                shape.fill = None
        diagonal = math.hypot(*viewport) / math.sqrt(2)
        stroke_width = parse_length(style["stroke-width"], diagonal)
        shape.stroke_width = 1.0 if stroke_width is None else stroke_width
        shape.stroke_opacity = parse_opacity(style["stroke-opacity"])
        if shape.stroke_width > 0 and shape.stroke_opacity > 0:
            shape.stroke = self.resolve_paint(style["stroke"], style, viewport)
            if _is_clear(shape.stroke):
                shape.stroke = None
        if shape.stroke is None:
            return
        attributes = shape.stroke_attributes
        if style["stroke-linecap"] in ("round", "square"):
            attributes["stroke-linecap"] = style["stroke-linecap"]
        if style["stroke-linejoin"] in ("round", "bevel"):
            attributes["stroke-linejoin"] = style["stroke-linejoin"]
        limit = parse_length(style["stroke-miterlimit"], None)
        if limit is not None and limit >= 1 and limit != 4:
            attributes["stroke-miterlimit"] = number_text(limit)
        if style["stroke-dasharray"] != "none":
            words = [w for w in re.split(r"[\s,]+", style["stroke-dasharray"]) if w]
            dashes = [parse_length(w, diagonal) for w in words]
            lengths = [d for d in dashes if d is not None and d >= 0]
            if len(lengths) != len(dashes):
                self.warn("stroke-dasharray is not understood; the line is drawn solid")
            elif sum(lengths) > 0:
                attributes["stroke-dasharray"] = " ".join(number_text(d) for d in lengths)
                offset = parse_length(style["stroke-dashoffset"], diagonal)
                if offset:
                    attributes["stroke-dashoffset"] = number_text(offset)

    def resolve_paint(self, text: str, style: Style, viewport: Tuple[float, float]) -> Optional[Paint]:
        match = _URL.fullmatch(text)
        if match:
            target = self.by_id.get(match.group(2).strip())
            kind = local_name(target) if target is not None else ""
            if target is not None and kind in ("linearGradient", "radialGradient"):
                key = (id(target), viewport[0], viewport[1], style["color"])
                if key not in self.gradients:
                    self.gradients[key] = self.gradient(target, viewport)
                return self.gradients[key]
            if target is not None:
                self.warn("a <%s> fill is not supported, and is not drawn" % (kind or "foreign"))
            else:
                self.warn("a fill or stroke refers to %r, which is not in the file" % match.group(2)[:40])
            text = match.group(3).strip() or "none"
        if text == "none" or text.startswith("url("):
            if text != "none":
                self.warn("a fill or stroke outside the file is not supported, and is not drawn")
            return None
        if text.lower() == "currentcolor":
            text = style["color"]
        return parse_svg_color(text)

    def gradient(self, element: ET.Element, viewport: Tuple[float, float]) -> Optional[Paint]:
        """The gradient of a <linearGradient> or <radialGradient>, with what it takes from the
        gradients it refers to. A gradient of one color is that color."""
        kind = "linear" if local_name(element) == "linearGradient" else "radial"
        chain = [element]
        while True:
            target = self.href(chain[-1])
            following = self.by_id.get(target[1:]) if target.startswith("#") else None
            if following is None or any(following is e for e in chain):
                break
            if local_name(following) not in ("linearGradient", "radialGradient"):
                break
            chain.append(following)

        def value(name: str) -> Optional[str]:
            own_kind_only = name in ("x1", "y1", "x2", "y2", "cx", "cy", "r", "fx", "fy", "fr")
            for e in chain:
                if own_kind_only and local_name(e) != local_name(element):
                    continue
                if e.get(name) is not None:
                    return e.get(name)
            return None

        in_box = value("gradientUnits") != "userSpaceOnUse"
        width, height = (1.0, 1.0) if in_box else viewport
        diagonal = math.hypot(width, height) / math.sqrt(2)

        def length(name: str, whole: float, default: float) -> float:
            found = parse_length(value(name), whole)
            return default if found is None else found

        try:
            matrix = geometry.parse_transform(value("gradientTransform"))
        except ValueError as error:
            self.warn("a gradient's %s" % error)
            matrix = IDENTITY
        stops: List[Tuple[float, Color]] = []
        for e in chain:
            found = [child for child in e if local_name(child) == "stop"]
            if not found:
                continue
            # Colors of stops are inherited from where the gradient stands, not from where it is used
            inherited = self.inherited_style(e)
            for stop in found:
                style = self.style_of(stop, inherited)
                text = style["stop-color"]
                color = parse_svg_color(style["color"] if text.lower() == "currentcolor" else text) or (0.0, 0.0, 0.0, 1.0)
                offset = parse_opacity(stop.get("offset") or "0")
                if stops:
                    offset = max(offset, stops[-1][0])
                stops.append((offset, color[:3] + (color[3] * parse_opacity(style["stop-opacity"]),)))
            break
        if not stops:
            return None
        if len({color for _, color in stops}) == 1 or geometry.inverse(matrix) is None:
            return stops[-1][1]
        spread = value("spreadMethod") or "pad"
        if kind == "linear":
            x1, y1 = length("x1", width, 0.0), length("y1", height, 0.0)
            x2, y2 = length("x2", width, width), length("y2", height, 0.0)
            if (x1, y1) == (x2, y2):
                return stops[-1][1]
            coordinates = (("x1", x1), ("y1", y1), ("x2", x2), ("y2", y2))
        else:
            cx, cy = length("cx", width, width / 2), length("cy", height, height / 2)
            r = length("r", diagonal, diagonal / 2)
            if r <= 0:
                return stops[-1][1]
            if (parse_length(value("fr"), diagonal) or 0) > 0:
                self.warn("the inner circle (fr) of a radial gradient is not supported")
            coordinates = (("cx", cx), ("cy", cy), ("r", r),
                           ("fx", length("fx", width, cx)), ("fy", length("fy", height, cy)))
        return Gradient(kind, coordinates, in_box, matrix,
                        spread if spread in ("reflect", "repeat") else "pad", tuple(stops))

    def inherited_style(self, element: ET.Element) -> Style:
        """The style an element's children inherit, found from the root down."""
        line = [element]
        while line[-1] in self.parents:
            line.append(self.parents[line[-1]])
        style: Style = dict(INHERITED)
        for e in reversed(line):
            style = self.style_of(e, style)
        return style


def _numbers(values: Dict[str, float]) -> Dict[str, str]:
    return {k: number_text(v) for k, v in values.items()}


def _is_clear(paint: Optional[Paint]) -> bool:
    if isinstance(paint, Gradient):
        return all(color[3] == 0 for _, color in paint.stops)
    return paint is None or paint[3] == 0


def bitmap_shape(bitmap: Bitmap, matrix: Matrix) -> Shape:
    """bitmap with one unit for each pixel, turned as it is to be shown."""
    area = {"x": 0.0, "y": 0.0, "width": float(bitmap.width), "height": float(bitmap.height)}
    return Shape("image", _numbers(area), geometry.rect_outline(*area.values()),
                 geometry.multiply(matrix, bitmap.turn()), bitmap=bitmap)


# Changes to finished artwork

def _recolored_bitmap(shape: Shape, bitmap: Bitmap, paint: Paint) -> Shape:
    """A bitmap in one paint keeps only its transparency. With none it is a plain rectangle."""
    if bitmap.alpha() is None:
        return replace(shape, tag="rect", bitmap=None, fill=paint, opacity=1.0)
    if isinstance(paint, Gradient):
        ends = dict(paint.geometry)
        back = geometry.inverse(shape.matrix) or IDENTITY
        # The gradient's line on the canvas, as distances along it, taken back to the pixels
        dx, dy = ends["x2"] - ends["x1"], ends["y2"] - ends["y1"]
        m = shape.matrix
        across, down = dx * m[0] + dy * m[1], dx * m[2] + dy * m[3]
        span, turned = dx * dx + dy * dy, across * across + down * down
        if span > 0 and turned > 0:
            size = turned / span
            start = geometry.apply(back, (ends["x1"], ends["y1"]))
            made = bitmap.in_gradient(start, (start[0] + across / size, start[1] + down / size), paint.stops)
        else:
            # Ends too close to tell apart: one color, the last, as for a gradient whose ends are the same
            made = bitmap.in_color(paint.stops[-1][1])
    else:
        made = bitmap.in_color(paint)
    return replace(shape, bitmap=made, opacity=1.0)


def recolor(items: Sequence[Item], paint: Paint) -> List[Item]:
    """Every shape painted with one paint. As in Icon Composer, the shapes' own opacity goes with
    their own colors, and what is not painted stays so."""
    shapes: List[Item] = []
    for shape in all_shapes(items):
        if shape.bitmap is not None:
            shapes.append(_recolored_bitmap(shape, shape.bitmap, paint))
            continue
        shapes.append(replace(
            shape, opacity=1.0, fill_opacity=1.0, stroke_opacity=1.0,
            fill=None if shape.fill is None else paint,
            stroke=None if shape.stroke is None else paint,
        ))
    return shapes


def gradient_across(bounds: Bounds, start: Point, stop: Point, stops: Tuple[Tuple[float, Color], ...]) -> Paint:
    """A linear gradient over bounds, in the canvas's coordinates; start and stop are 0 to 1 of it."""
    w, h = bounds[2] - bounds[0], bounds[3] - bounds[1]
    x1, y1 = bounds[0] + start[0] * w, bounds[1] + start[1] * h
    x2, y2 = bounds[0] + stop[0] * w, bounds[1] + stop[1] * h
    if (x1, y1) == (x2, y2):
        return stops[-1][1]
    return Gradient("linear", (("x1", x1), ("y1", y1), ("x2", x2), ("y2", y2)), False, IDENTITY, "pad", stops)


def cut_items(items: Sequence[Item], polygon: Sequence[Point], tolerance: float,
              failed: Callable[[Shape], None]) -> List[Item]:
    """items without what lies outside a convex polygon on the canvas. Shapes that cannot be cut
    are kept whole and given to failed. Uncut shapes are left as they are."""
    result: List[Item] = []
    for item in items:
        if isinstance(item, Group):
            inner = cut_items(item.items, polygon, tolerance, failed)
            if inner:
                result.append(Group(item.opacity, inner))
            continue
        shape = _cut_shape(item, polygon, tolerance)
        if shape is None:
            failed(item)
            result.append(item)
        elif shape.outline:
            result.append(shape)
    return result


def _cut_shape(shape: Shape, polygon: Sequence[Point], tolerance: float) -> Optional[Shape]:
    """shape inside polygon: itself when it fits, one with no outline when nothing is left, or None
    when it cannot be cut."""
    curve = tolerance * CURVE_TOLERANCE / CUT_TOLERANCE
    contours = [geometry.flatten(c, shape.matrix, curve) for c in shape.outline if c[1]]
    points = [p for c in contours for p in c]
    where = geometry.relation(points, polygon, shape.stroke_margin(), tolerance)
    if where == "inside":
        return shape
    if where == "outside":
        return replace(shape, outline=[])
    if shape.stroke is not None or shape.tag == "text":
        return None
    back = geometry.inverse(shape.matrix)
    if back is None:
        return None
    if shape.bitmap is not None:
        # Fine when only clear pixels reach over, as the margins of a glyph do
        try:
            over = shape.bitmap.shows_outside([geometry.apply(back, p) for p in polygon])
        except ValueError:
            over = True
        return None if over else shape
    outline: List[Contour] = []
    data: List[str] = []
    for contour in contours:
        cut = geometry.cut_polygon(contour, polygon)
        if len(cut) < 3:
            continue
        local = [geometry.apply(back, p) for p in cut]
        outline.append((local[0], [(p,) for p in local[1:]], True))
        data.append("M " + " L ".join("%s %s" % (number_text(x), number_text(y)) for x, y in local) + " Z")
    fill = shape.fill
    if isinstance(fill, Gradient) and fill.in_box:
        # The gradient belongs to the whole shape's box, which cutting changes
        box = geometry.outline_bounds(shape.outline)
        if box is None or box[2] <= box[0] or box[3] <= box[1]:
            return None
        to_box: Matrix = (box[2] - box[0], 0.0, 0.0, box[3] - box[1], box[0], box[1])
        fill = replace(fill, in_box=False, matrix=geometry.multiply(to_box, fill.matrix))
    return replace(shape, tag="path", attributes={"d": " ".join(data)}, outline=outline, fill=fill)


# Writing

class ArtworkWriter:
    """Writes shapes as plain SVG elements. Its gradients go to defs, under ids that start with
    prefix, so those of two layers can never be mistaken for each other."""

    def __init__(self, prefix: str, defs: ET.Element):
        self.prefix = prefix
        self.defs = defs
        self.ids: Dict[Gradient, str] = {}

    def write(self, items: Sequence[Item], parent: ET.Element, canvas_paint: Optional[Paint] = None) -> None:
        """canvas_paint is a paint whose coordinates are the canvas's, as recolor's gradient is; for
        it each shape's own transform is undone, so one gradient spans all shapes."""
        for item in items:
            if isinstance(item, Group):
                group = ET.SubElement(parent, "g", {"opacity": number_text(item.opacity)})
                self.write(item.items, group, canvas_paint)
                continue
            element = ET.SubElement(parent, item.tag, dict(item.attributes))
            text = geometry.matrix_text(item.matrix)
            if text:
                element.set("transform", text)
            if item.opacity < 1:
                element.set("opacity", number_text(item.opacity))
            if item.bitmap is not None:
                element.set("preserveAspectRatio", "none")
                element.set("xlink:href", "data:%s;base64,%s" % (
                    item.bitmap.mime_type, base64.b64encode(item.bitmap.data).decode("ascii")))
                continue
            self.write_text(element, item)
            self.set_paint(element, "fill", item.fill, item.fill_opacity, item.matrix, canvas_paint)
            if item.fill is not None and item.even_odd:
                element.set("fill-rule", "evenodd")
            if item.stroke is not None:
                self.set_paint(element, "stroke", item.stroke, item.stroke_opacity, item.matrix, canvas_paint)
                element.set("stroke-width", number_text(item.stroke_width))
                for name, value in item.stroke_attributes.items():
                    element.set(name, value)

    @staticmethod
    def write_text(element: ET.Element, item: Shape) -> None:
        for at, text in item.runs:
            if at or len(element):
                ET.SubElement(element, "tspan", at).text = text
            else:
                element.text = (element.text or "") + text

    def set_paint(self, element: ET.Element, name: str, paint: Optional[Paint], opacity: float,
                  matrix: Matrix, canvas_paint: Optional[Paint]) -> None:
        if paint is None:
            element.set(name, "none")
            return
        if isinstance(paint, Gradient):
            if paint is canvas_paint:
                back = geometry.inverse(matrix)
                if back is not None:
                    paint = replace(paint, matrix=back)
            element.set(name, "url(#%s)" % self.gradient_id(paint))
        else:
            element.set(name, hex_text(paint))
            opacity *= paint[3]
        if opacity < 1:
            element.set(name + "-opacity", number_text(round(opacity, 5)))

    def gradient_id(self, gradient: Gradient) -> str:
        if gradient not in self.ids:
            identifier = "%s-gradient-%d" % (self.prefix, len(self.ids) + 1)
            self.ids[gradient] = identifier
            element = ET.SubElement(self.defs, gradient.kind + "Gradient", {"id": identifier})
            if not gradient.in_box:
                element.set("gradientUnits", "userSpaceOnUse")
            for name, value in gradient.geometry:
                element.set(name, number_text(value))
            text = geometry.matrix_text(gradient.matrix)
            if text:
                element.set("gradientTransform", text)
            if gradient.spread != "pad":
                element.set("spreadMethod", gradient.spread)
            for offset, color in gradient.stops:
                stop = ET.SubElement(element, "stop", {"offset": number_text(offset), "stop-color": hex_text(color)})
                if color[3] < 1:
                    stop.set("stop-opacity", number_text(round(color[3], 5)))
        return self.ids[gradient]
