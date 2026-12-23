"""Composes a .icon bundle into one flat SVG icon, for Linux desktops.

The background is a template from templates/, filled by its ids "face-fill", "side-fill" and
"layers". The layers are those of icon.json, placed as Icon Composer places them:

- An SVG layer is as large as its own width and height on the 1024 x 1024 artboard, or as its
  viewBox when it does not give both. A layer sits at the artboard's center, scaled about it by its
  "scale" and moved by its "translation-in-points". A group does the same to the whole artboard,
  so its scale also scales the offsets of its layers.
- The first group, and the first layer in a group, is the frontmost.
- A layer with no fill, or "none" or "automatic", keeps the artwork's own colors. A solid or
  gradient fill recolors every shape in it. The gradient runs across everything the layer paints,
  not across each shape.
- A bitmap layer is as large as its pixels, one point each, turned as its Exif data says. A fill
  keeps only its transparency; a gradient runs across all of its pixels, clear ones included.
- What lies outside a layer's own canvas, or outside the tile, is cut off.
- A group with a glass layer fades toward its bottom, by its "translucency". See Translucency below.

The result keeps to SVG 1.2 Tiny and plain groups, which every Linux desktop draws: no nested <svg>,
no clipPath, no style sheets and no links. The one exception is the <mask> of a group that fades. A
reader that does not know masks draws that group solid. Glass, shadow and blur are the look of
Apple's systems and are not drawn. Blend modes are drawn as normal and reported.
"""

import os
import stat
import xml.etree.ElementTree as ET
from typing import Any, Callable, Dict, List, Optional, Set, Tuple

from icon_editor import flat_color as colors
from icon_editor import svg_artwork as artwork
from icon_editor import svg_geometry as geometry
from icon_editor.bitmap import Bitmap
from icon_editor.core import IconEditor, write_text_atomically
from icon_editor.flat_color import Color
from icon_editor.svg_geometry import Matrix, Point

MAX_LAYER_WARNINGS = 100
TEMPLATES_DIR = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "templates")
DEFAULT_TEMPLATE = "rounded-tile"

ARTBOARD = 1024.0
WHITE_FILL = {"solid": colors.icon_color_text(colors.WHITE)}

# An automatic gradient has its color at the bottom and is this much lighter at the top. A light color,
# which has little room to get lighter, is at the top and this much darker at the bottom. Icon Composer
# does the same (measured with its ictool: gray 0.75 gets lighter, 0.78, pure green and cyan darker).
AUTOMATIC_LIGHTER = 0.24
AUTOMATIC_DARKER = 0.10
LIGHT_COLOR = 0.54
# An automatic side is this much darker than the bottom of the face.
SIDE_DARKER = 0.45

# Translucency, as Icon Composer draws it (measured with its ictool, the same in both its looks). The
# group is drawn as a whole, then its opacity at a height is 1 - smoothstep(value * position). The
# position goes from 0 to 1 over the height of the group's glass layers, as far as they are on the
# artboard, and stays 0 above and 1 below. Without a glass layer nothing fades.
DEFAULT_TRANSLUCENCY = 0.3  # of a group that does not say
# The curve is drawn as this many straight pieces, which is within 0.008 of it.
FADE_STEPS = 10

Warn = Callable[[str], None]


class FlatIconError(Exception):
    """The icon cannot be composed. The message says why."""


def plain_text(value: Any) -> str:
    """A name for a message: always one line, whatever the icon file holds."""
    return "".join(c if c.isprintable() else "?" for c in str(value))[:120]


# Reading icon.json

def property_value(node: Dict[str, Any], key: str, macos: bool) -> Any:
    """The value of a property for the square icon in its default appearance.

    As Icon Composer reads it: a plain value wins over "<key>-specializations". Among those, entries
    for an appearance (dark, tinted) are not for us, an entry for "macOS" counts only when the icon
    lists macOS as a platform of its own and then comes first, then "square", then an entry for no
    idiom. Of equal entries the last one counts."""
    if key in node:
        return node[key]
    entries = node.get(key + "-specializations")
    if not isinstance(entries, list):
        return None
    for idiom in (["macOS"] if macos else []) + ["square", None]:
        found = [e for e in entries if isinstance(e, dict) and "appearance" not in e and e.get("idiom") == idiom]
        if found:
            return found[-1].get("value")
    return None


def lists_macos(icon_data: Dict[str, Any]) -> bool:
    platforms = icon_data.get("supported-platforms")
    squares = platforms.get("squares") if isinstance(platforms, dict) else None
    return isinstance(squares, list) and "macOS" in squares


def _number(value: Any) -> Optional[float]:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    try:
        number = float(value)
    except OverflowError:
        return None
    return number if abs(number) <= geometry.MAX_COORDINATE else None


def parse_position(value: Any) -> Tuple[float, float, float]:
    """(scale, x, y) of a "position". ValueError when it is not one."""
    if value is None:
        return (1.0, 0.0, 0.0)
    if not isinstance(value, dict):
        raise ValueError("its position is not understood")
    scale = _number(value.get("scale", 1.0))
    shift = value.get("translation-in-points", [0, 0])
    x, y = (_number(v) for v in shift) if isinstance(shift, list) and len(shift) == 2 else (None, None)
    if scale is None or scale <= 0 or x is None or y is None:
        raise ValueError("its position is not understood")
    return (scale, x, y)


def parse_translucency(value: Any) -> float:
    """How far a group with that "translucency" fades, 0 to 1. ValueError when it is not one."""
    if value is None:
        return DEFAULT_TRANSLUCENCY
    enabled = value.get("enabled") if isinstance(value, dict) else None
    amount = _number(value.get("value")) if isinstance(value, dict) else None
    if enabled is False:
        return 0.0
    if enabled is not True or amount is None:
        raise ValueError("its translucency is not understood")
    return min(max(amount, 0.0), 1.0)


# Fills in icon.json's syntax

GradientStops = Tuple[Tuple[float, Color], ...]


class Fill:
    """A solid or gradient fill. start and stop are 0 to 1 of what is filled, y downward."""

    def __init__(self, kind: str, stops: GradientStops, start: Point = (0.5, 0.0), stop: Point = (0.5, 1.0)):
        self.kind = kind  # "solid", "automatic-gradient" or "linear-gradient"
        self.stops = stops
        self.start = start
        self.stop = stop

    def color_at(self, point: Point) -> Color:
        dx, dy = self.stop[0] - self.start[0], self.stop[1] - self.start[1]
        length = dx * dx + dy * dy
        t = ((point[0] - self.start[0]) * dx + (point[1] - self.start[1]) * dy) / length if length else 1.0
        before = self.stops[0]
        for after in self.stops:
            if t <= after[0]:
                span = after[0] - before[0]
                part = (t - before[0]) / span if span > 0 and t > before[0] else 0.0
                r, g, b, a = (p + (q - p) * part for p, q in zip(before[1], after[1]))
                return (r, g, b, a)
            before = after
        return before[1]


def parse_fill(value: Any) -> Optional[Fill]:
    """A fill of icon.json, or None for one that names no color ("none", "automatic" or nothing).
    ValueError when it is not a fill."""
    if value is None or value in ("none", "automatic"):
        return None
    if isinstance(value, dict):
        for kind in ("solid", "automatic-gradient"):
            if kind in value:
                return Fill(kind, ((0.0, colors.parse_icon_color(value[kind])),))
        listed = value.get("linear-gradient")
        if isinstance(listed, list) and 2 <= len(listed) <= 64:
            last = len(listed) - 1
            stops = tuple((i / last, colors.parse_icon_color(c)) for i, c in enumerate(listed))
            ends: List[Point] = []
            orientation = value.get("orientation", {})
            if not isinstance(orientation, dict):
                raise ValueError("its orientation is not understood")
            for name, default in (("start", (0.5, 0.0)), ("stop", (0.5, 1.0))):
                point = orientation.get(name, {"x": default[0], "y": default[1]})
                x, y = (_number(point.get(k)) for k in "xy") if isinstance(point, dict) else (None, None)
                if x is None or y is None:
                    raise ValueError("its orientation is not understood")
                ends.append((x, y))
            return Fill("linear-gradient", stops, ends[0], ends[1])
    raise ValueError("it is not a fill")


def icon_background(icon_data: Dict[str, Any]) -> Any:
    """The icon's own background, in icon.json's syntax. White when it names no color."""
    value = property_value(icon_data, "fill", lists_macos(icon_data))
    return WHITE_FILL if parse_fill(value) is None else value


def automatic_colors(color: Color) -> Tuple[Color, Color]:
    """The colors an automatic gradient of color is drawn in, at its top and its bottom."""
    if colors.brightness(color) > LIGHT_COLOR:
        return color, colors.mix(color, colors.BLACK, AUTOMATIC_DARKER)
    return colors.mix(color, colors.WHITE, AUTOMATIC_LIGHTER), color


def plain_fill(fill: Fill) -> Fill:
    """fill with an automatic gradient as the two colors it is drawn in."""
    if fill.kind != "automatic-gradient":
        return fill
    top, bottom = automatic_colors(fill.stops[0][1])
    return Fill("linear-gradient", ((0.0, top), (1.0, bottom)))


def automatic_side(face: Fill) -> Any:
    """The side for a face, in icon.json's syntax: the color at the middle of the face's bottom, darker."""
    color = colors.mix(plain_fill(face).color_at((0.5, 1.0)), colors.BLACK, SIDE_DARKER)
    return {"solid": colors.icon_color_text(color)}


# The template

class Template:
    """A tile from templates/, as elements without comments."""

    def __init__(self, name: str):
        path = os.path.join(TEMPLATES_DIR, name + ".svg")
        try:
            with open(path, "rb") as f:
                root = artwork.parse_svg(f.read())
        except (OSError, ValueError) as error:
            raise FlatIconError(f"template '{plain_text(name)}' cannot be read: {error}") from None
        self.root = _without_namespace(root)
        self.by_id = {e.get("id"): e for e in self.root.iter() if e.get("id")}
        missing = [i for i in ("face-fill", "side-fill", "layers") if i not in self.by_id]
        if missing:
            raise FlatIconError(f"template '{plain_text(name)}' has no element with the id {', '.join(missing)}")
        defs = self.root.find("defs")
        if defs is None:
            raise FlatIconError(f"template '{plain_text(name)}' has no <defs>")
        self.defs = defs
        self.layers = self.by_id["layers"]
        self.layers.text = None

    def fill(self, identifier: str, fill: Fill) -> None:
        """Gives the gradient of that id the colors and direction of fill, over the tile's own box.
        Always opaque: what is under the tile's face is its side, which must not show through."""
        gradient = self.by_id[identifier]
        for child in list(gradient):
            gradient.remove(child)
        for name in list(gradient.attrib):
            if name != "id":
                del gradient.attrib[name]
        stops = fill.stops
        start, stop = fill.start, fill.stop
        if len(stops) == 1 or start == stop:
            stops = ((0.0, stops[-1][1]), (1.0, stops[-1][1]))
            start, stop = (0.5, 0.0), (0.5, 1.0)
        for name, value in (("x1", start[0]), ("y1", start[1]), ("x2", stop[0]), ("y2", stop[1])):
            gradient.set(name, geometry.number_text(value))
        for offset, color in stops:
            ET.SubElement(gradient, "stop", {
                "offset": geometry.number_text(offset), "stop-color": colors.hex_text(color)})

    def tile_edge(self) -> Optional[List[Point]]:
        """The outline of the tile's face on the artboard, or None when the template names none."""
        face = self.by_id.get("tile-face")
        if face is None:
            return None
        reader = artwork.ArtworkReader(b'<svg xmlns="http://www.w3.org/2000/svg"/>', lambda _: None)
        outline, _, _ = reader.outline(face.tag, face, (ARTBOARD, ARTBOARD))
        back = geometry.inverse(geometry.parse_transform(self.layers.get("transform")))
        if back is None or not outline:
            return None
        return geometry.convex_polygon(geometry.flatten(outline[0], back, 0.05))


def _without_namespace(element: ET.Element) -> ET.Element:
    copy = ET.Element(artwork.local_name(element) or "g", dict(element.attrib))
    copy.text = element.text if element.text and element.text.strip() else None
    for child in element:
        copy.append(_without_namespace(child))
    return copy


def _indent(element: ET.Element, line: str) -> None:
    """Puts each element on a line of its own, except inside <text>, where that would show."""
    if len(element) and element.tag != "text":
        element.text = line + "  "
        for child in element:
            _indent(child, line + "  ")
            child.tail = line + "  "
        element[-1].tail = line


def _depth(root: ET.Element, target: ET.Element) -> int:
    """How many elements hold target, from root down; 0 when it is root or not in it."""
    for child in root:
        if child is target:
            return 1
        found = _depth(child, target)
        if found:
            return found + 1
    return 0


def _written_size(element: ET.Element, depth: int) -> int:
    """The bytes element takes in the file, at that depth in it, with the lines _indent gives it
    there, which a deeply nested layer can take more of than of its own elements."""
    line = "\n" + "  " * depth
    _indent(element, line)
    element.tail = line
    return len(ET.tostring(element, encoding="utf-8"))


# The layers

class LayerComposer:
    """Draws the layers of one icon into a template."""

    def __init__(self, icon: IconEditor, template: Template, warn: Warn):
        self.icon = icon
        self.template = template
        self.warn = warn
        self.macos = lists_macos(icon.icon_data)
        self.tile_edge = template.tile_edge()
        self.layer_count = 0
        self.layers_bytes = 0
        # The top and bottom on the artboard of the glass layers drawn so far in the current group
        self.glass_extent: Optional[Tuple[float, float]] = None
        # A layer is written into a group in the template's layers, a gradient into its defs
        self.layer_depth = _depth(template.root, template.layers) + 2
        self.gradient_depth = _depth(template.root, template.defs) + 1

    def draw(self) -> None:
        groups = self.icon.icon_data.get("groups", [])
        if not isinstance(groups, list):
            raise FlatIconError("icon.json: \"groups\" is not a list")
        # icon.json lists the frontmost first; SVG draws the last on top
        for number, group in reversed(list(enumerate(groups, 1))):
            if isinstance(group, dict):
                self.draw_group(number, group)
            else:
                self.warn(f"group {number} is not understood, and is not drawn")

    def draw_group(self, number: int, group: Dict[str, Any]) -> None:
        name = f"group '{plain_text(group['name'])}'" if group.get("name") else f"group {number}"
        if property_value(group, "hidden", self.macos) is True:
            return
        layers = group.get("layers", [])
        try:
            scale, x, y = parse_position(property_value(group, "position", self.macos))
            if not isinstance(layers, list):
                raise ValueError("its layers are not a list")
        except ValueError as error:
            self.warn(f"{name} is not drawn: {error}")
            return
        center = ARTBOARD / 2
        matrix = geometry.multiply((scale, 0.0, 0.0, scale, center + x, center + y),
                                   geometry.translation(-center, -center))
        element = ET.Element("g", {"id": f"group-{number}"})
        transform = geometry.matrix_text(matrix)
        if transform:
            element.set("transform", transform)
        self.set_opacity(element, group, name)
        self.glass_extent = None
        for index, layer in reversed(list(enumerate(layers, 1))):
            if not isinstance(layer, dict):
                self.warn(f"layer {index} of {name} is not understood, and is not drawn")
            elif property_value(layer, "hidden", self.macos) is not True:
                self.draw_layer(layer, element, matrix)
        if len(element):
            self.template.layers.append(element)
            self.set_fade(element, number, group, name, matrix)
            self.note_blend_mode(group, name)

    def draw_layer(self, layer: Dict[str, Any], parent: ET.Element, group_matrix: Matrix) -> None:
        name = f"layer '{plain_text(layer.get('name') or layer.get('image-name') or 'unnamed')}'"
        # A set: a hostile file can make a warning for each of a million elements or style rules
        told: Set[str] = set()

        def warn(message: str) -> None:
            if message in told or len(told) > MAX_LAYER_WARNINGS:
                return
            told.add(message)
            if len(told) > MAX_LAYER_WARNINGS:
                message = f"there is more; only the first {MAX_LAYER_WARNINGS} are listed"
            self.warn(f"{name}: {message}")

        try:
            data = self.read_asset(property_value(layer, "image-name", self.macos))
            scale, x, y = parse_position(property_value(layer, "position", self.macos))
            drawing = self.read_artwork(data, warn)
        except (OSError, ValueError) as error:
            reason = error.strerror if isinstance(error, OSError) and error.strerror else error
            warn(f"not drawn: {plain_text(reason)}")
            return
        placement = geometry.multiply(
            (scale, 0.0, 0.0, scale, ARTBOARD / 2 + x, ARTBOARD / 2 + y),
            geometry.translation(-drawing.width / 2, -drawing.height / 2))
        on_artboard = geometry.multiply(group_matrix, placement)
        if not 1e-6 <= on_artboard[0] <= 1e6 or max(abs(on_artboard[4]), abs(on_artboard[5])) > geometry.MAX_COORDINATE:
            warn("not drawn: its position is out of range")
            return
        tolerance = artwork.CUT_TOLERANCE / on_artboard[0]

        canvas = [(0.0, 0.0), (drawing.width, 0.0), (drawing.width, drawing.height), (0.0, drawing.height)]
        items = artwork.cut_items(drawing.items, canvas, tolerance, lambda shape: warn(
            f"the part of a <{shape.tag}> outside the artwork's own size is not cut off"))
        canvas_paint: Optional[artwork.Paint] = None
        try:
            fill = parse_fill(property_value(layer, "fill", self.macos))
        except ValueError as error:
            warn(f"its fill is not understood ({plain_text(error)}); it keeps its own colors")
            fill = None
        if fill is not None:
            try:
                items, canvas_paint = self.recolored(items, drawing, fill)
            except ValueError as error:
                warn(f"it keeps its own colors: {plain_text(error)}")
        bounds = artwork.Artwork(items, drawing.width, drawing.height).painted_bounds()
        edge = self.tile_edge
        back = geometry.inverse(on_artboard)
        if edge is not None and back is not None:
            items = artwork.cut_items(items, [geometry.apply(back, p) for p in edge], tolerance, lambda shape: warn(
                f"the part of a <{shape.tag}> past the tile's edge is not cut off"))
        items = self.checked_bitmaps(items, warn)
        self.note_blend_mode(layer, name)
        if not items:
            return
        self.layer_count += 1
        identifier = f"layer-{self.layer_count}"
        element = ET.SubElement(parent, "g", {"id": identifier})
        transform = geometry.matrix_text(placement)
        if transform:
            element.set("transform", transform)
        self.set_opacity(element, layer, name)
        defs = self.template.defs
        first_def = len(defs)
        artwork.ArtworkWriter(identifier, defs).write(items, element, canvas_paint)
        size = _written_size(element, self.layer_depth) + sum(
            _written_size(gradient, self.gradient_depth) for gradient in defs[first_def:])
        if self.has_room(size, warn):
            self.layers_bytes += size
            if bounds is not None and property_value(layer, "glass", self.macos) is not False:
                self.add_glass(*(on_artboard[3] * y + on_artboard[5] for y in (bounds[1], bounds[3])))
        else:
            parent.remove(element)
            del defs[first_def:]

    def add_glass(self, top: float, bottom: float) -> None:
        """Notes the height a glass layer takes on the artboard."""
        top, bottom = max(top, 0.0), min(bottom, ARTBOARD)
        if top < bottom:
            before = self.glass_extent or (top, bottom)
            self.glass_extent = (min(before[0], top), max(before[1], bottom))

    def set_fade(self, element: ET.Element, number: int, group: Dict[str, Any], name: str, matrix: Matrix) -> None:
        """Lets the drawn group fade toward its bottom, by its translucency."""
        try:
            amount = parse_translucency(property_value(group, "translucency", self.macos))
        except ValueError as error:
            self.warn(f"{name}: {error}; it is drawn as if the group had none set")
            amount = DEFAULT_TRANSLUCENCY
        if amount <= 0 or self.glass_extent is None:
            return
        # A mask is placed in the coordinates of the element it is on, which has the group's matrix
        scale, x, y = matrix[0], matrix[4], matrix[5]
        top, bottom = ((edge - y) / scale for edge in self.glass_extent)
        # The artboard, and some more for the smooth edge of a tile that ends with it
        margin = ARTBOARD / 16
        area = {key: geometry.number_text(value) for key, value in (
            ("x", (-margin - x) / scale), ("y", (-margin - y) / scale),
            ("width", (ARTBOARD + 2 * margin) / scale), ("height", (ARTBOARD + 2 * margin) / scale))}
        identifier = f"fade-{number}"
        defs = self.template.defs
        gradient = ET.SubElement(defs, "linearGradient", {
            "id": identifier + "-paint", "gradientUnits": "userSpaceOnUse",
            "x1": "0", "y1": geometry.number_text(top), "x2": "0", "y2": geometry.number_text(bottom)})
        for step in range(FADE_STEPS + 1):
            position = amount * step / FADE_STEPS
            opacity = 1 - position * position * (3 - 2 * position)
            # White, so that a mask by lightness and one by opacity are the same
            ET.SubElement(gradient, "stop", {
                "offset": geometry.number_text(step / FADE_STEPS), "stop-color": "#ffffff",
                "stop-opacity": geometry.number_text(opacity)})
        mask = ET.SubElement(defs, "mask", {"id": identifier, "maskUnits": "userSpaceOnUse", **area})
        ET.SubElement(mask, "rect", {**area, "fill": f"url(#{identifier}-paint)"})
        element.set("mask", f"url(#{identifier})")
        if "opacity" not in element.attrib:
            # macOS masks each shape by itself, so that overlapping ones show, unless the group is see-through
            element.set("opacity", "0.999")
        self.layers_bytes += sum(_written_size(e, self.gradient_depth) for e in (gradient, mask))

    def recolored(self, items: List[artwork.Item], drawing: artwork.Artwork,
                  fill: Fill) -> Tuple[List[artwork.Item], Optional[artwork.Paint]]:
        """items in the colors of a layer's fill."""
        # An automatic gradient is one color, so a see-through one fades the layer as a whole, as a solid does
        alpha = fill.stops[0][1][3] if fill.kind == "automatic-gradient" else 1.0
        fill = plain_fill(fill)
        if fill.kind == "linear-gradient":
            bounds = artwork.Artwork(items, drawing.width, drawing.height).painted_bounds()
            if bounds is None:
                return [], None
            stops = tuple((offset, color[:3] + (1.0,)) for offset, color in fill.stops) if alpha < 1 else fill.stops
            paint = artwork.gradient_across(bounds, fill.start, fill.stop, stops)
            shapes = artwork.recolor(items, paint)
            return ([artwork.Group(alpha, shapes)] if alpha < 1 and shapes else shapes), paint
        color = fill.stops[0][1]
        shapes = artwork.recolor(items, color[:3] + (1.0,))
        # A see-through color goes over the layer as a whole, so overlapping shapes do not show
        return ([artwork.Group(color[3], shapes)] if color[3] < 1 and shapes else shapes), None

    def has_room(self, size: int, warn: Warn) -> bool:
        """Whether size more bytes of layers fit into the icon."""
        if self.layers_bytes + size <= artwork.MAX_LAYERS_BYTES:
            return True
        warn(f"not drawn: with it the icon's layers take {(self.layers_bytes + size) / (1024 * 1024):.1f} MB "
             f"(at most {artwork.MAX_LAYERS_BYTES // (1024 * 1024)} MB)")
        return False

    def checked_bitmaps(self, items: List[artwork.Item], warn: Warn) -> List[artwork.Item]:
        """items, or none when their bitmaps are too large for the desktops' SVG readers or for the room
        left in the icon, with a note on large ones."""
        sizes = [len(shape.bitmap.data) for shape in artwork.all_shapes(items) if shape.bitmap is not None]
        if sizes and max(sizes) > artwork.MAX_BITMAP_BYTES:
            warn(f"not drawn: a bitmap of {max(sizes) / 1e6:.1f} MB is too large for the SVG readers of Linux desktops "
                 f"(at most {artwork.MAX_BITMAP_BYTES / 1e6:.0f} MB)")
            return []
        if not self.has_room(sum(sizes) * 4 // 3, warn):
            return []
        if sum(sizes) > artwork.LARGE_BITMAP_BYTES:
            warn(f"its bitmap adds {round(sum(sizes) * 4 / 3 / 1024)} KB to the icon")
        return items

    def read_asset(self, image_name: Any) -> bytes:
        if not image_name:
            raise ValueError("it names no artwork file")
        path = self.icon._asset_path_for(image_name)
        if path is None:
            raise ValueError("its image-name is not a plain file name in Assets")
        # Never through a link, which could lead outside the bundle, nor from a pipe or a device
        info = os.lstat(path)
        if not stat.S_ISREG(info.st_mode):
            raise ValueError(f"{image_name} is not a regular file")
        if info.st_size > artwork.MAX_FILE_BYTES:
            raise ValueError(f"{image_name} is larger than {artwork.MAX_FILE_BYTES // (1024 * 1024)} MB")
        with open(path, "rb") as f:
            return f.read()

    def read_artwork(self, data: bytes, warn: Warn) -> artwork.Artwork:
        if is_bitmap(data):
            bitmap = Bitmap(data)
            width, height = bitmap.turned_size
            return artwork.Artwork([artwork.bitmap_shape(bitmap, geometry.IDENTITY)], width, height)
        return artwork.ArtworkReader(data, warn).read()

    def set_opacity(self, element: ET.Element, node: Dict[str, Any], name: str) -> None:
        value = property_value(node, "opacity", self.macos)
        if value is None:
            return
        opacity = _number(value)
        if opacity is None:
            self.warn(f"{name}: its opacity is not understood; it is drawn opaque")
        elif opacity < 1:
            element.set("opacity", geometry.number_text(max(0.0, opacity)))

    def note_blend_mode(self, node: Dict[str, Any], name: str) -> None:
        mode = property_value(node, "blend-mode", self.macos)
        if mode is not None and mode != "normal":
            self.warn(f"{name}: blend mode {plain_text(mode)} is drawn as normal")


def is_bitmap(data: bytes) -> bool:
    return data.startswith((b"\x89PNG", b"\xff\xd8", b"GIF8", b"II*\0", b"MM\0*")) or data[4:8] == b"ftyp"


# The whole icon

def load_icon(icon_path: str) -> IconEditor:
    try:
        icon = IconEditor.load(icon_path)
    except (OSError, ValueError, RecursionError) as error:
        raise FlatIconError(f"cannot read the icon: {error}") from None
    if not isinstance(icon.icon_data, dict):
        raise FlatIconError("cannot read the icon: icon.json is not an object")
    return icon


def compose(icon_path: str, warn: Warn, template_name: str = DEFAULT_TEMPLATE, face_fill: Any = None,
            side_fill: Any = None) -> str:
    """The icon as the text of one flat SVG file. The fills are in icon.json's syntax; without
    them the face has the icon's own background, and the side a darker shade of it. The icon's
    linux.json is not looked at here: linux_settings does that."""
    icon = load_icon(icon_path)
    face = parse_fill(icon_background(icon.icon_data) if face_fill is None else face_fill)
    if face is None:
        raise FlatIconError("the fill of the tile's face names no color")
    side = parse_fill(automatic_side(face) if side_fill is None else side_fill)
    if side is None:
        raise FlatIconError("the fill of the tile's side names no color")
    if any(color[3] < 1 for fill in (face, side) for _, color in fill.stops):
        warn("the background is see-through; the tile is drawn opaque")
    template = Template(template_name)
    template.fill("face-fill", plain_fill(face))
    template.fill("side-fill", plain_fill(side))
    LayerComposer(icon, template, warn).draw()
    root = template.root
    names = {"xmlns": artwork.SVG_NAMESPACE}
    if root.find(".//image") is not None:
        names["xmlns:xlink"] = "http://www.w3.org/1999/xlink"
    root.attrib = {**names, **root.attrib}
    _indent(root, "\n")
    text = ET.tostring(root, encoding="unicode")
    # The svg tag must stay near the start: gdk-pixbuf recognizes an SVG by its first bytes
    return '<?xml version="1.0" encoding="UTF-8"?>\n' + text + "\n"


def compose_to_file(icon_path: str, output_path: str, warn: Warn, template_name: str = DEFAULT_TEMPLATE,
                    face_fill: Any = None, side_fill: Any = None) -> None:
    """Writes the flat SVG of the icon to output_path, whole or not at all."""
    icon_dir = os.path.realpath(icon_path)
    output_dir = os.path.realpath(os.path.dirname(os.path.abspath(output_path)))
    if output_dir == icon_dir or output_dir.startswith(icon_dir + os.sep):
        raise FlatIconError("the output file cannot be inside the icon")
    if os.path.isdir(output_path):
        raise FlatIconError(f"the output is a folder: {output_path}")
    text = compose(icon_path, warn, template_name, face_fill, side_fill)
    try:
        write_text_atomically(output_path, text)
    except OSError as error:
        raise FlatIconError(f"cannot write {output_path}: {error.strerror or error}") from None
