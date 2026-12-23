"""The settings of an icon's Linux look, kept in linux.json at the top of the .icon bundle.

    {
      "version": 1,
      "template": "rounded-tile",
      "face-fill": {"linear-gradient": ["srgb:...", "srgb:..."], "orientation": {...}},
      "side-fill": {"solid": "srgb:..."}
    }

Everything is optional, and so is the file: without "face-fill" the tile has the icon's own
background, and without "side-fill" a darker shade of the face's bottom. Fills are written as in
icon.json. They are kept in a file of their own because Apple's tools refuse an icon whose icon.json
names a platform that they do not know. Icon Composer drops the file when it saves the icon.

A file of a newer version, or one that cannot be read, is used as far as it is understood and is
never written over.
"""

import json
import os
import stat
from typing import Any, Dict, List, Optional, Tuple

from icon_editor import flat_svg
from icon_editor.core import resolve_color, write_text_atomically
from icon_editor.flat_color import parse_icon_color
from icon_editor.flat_svg import FlatIconError, Warn

FILE_NAME = "linux.json"
VERSION = 1
MAX_FILE_BYTES = 1024 * 1024


def template_names() -> List[str]:
    """The templates by name, the default one first."""
    try:
        files = os.listdir(flat_svg.TEMPLATES_DIR)
    except OSError as error:
        raise FlatIconError(f"cannot list the templates: {error}") from None
    names = [f[:-len(".svg")] for f in files if f.endswith(".svg") and not f.startswith(".")]
    return sorted(names, key=lambda name: (name != flat_svg.DEFAULT_TEMPLATE, name))


def template_title(name: str) -> str:
    """ "rounded-tile" as "Rounded Tile"."""
    return " ".join(word[:1].upper() + word[1:] for word in name.replace("_", "-").split("-") if word)


class LinuxSettings:
    """What linux.json says. face_fill and side_fill are None when it does not say, or not in a way
    that can be used; error then tells why."""

    def __init__(self, icon_path: str):
        self.icon_path = icon_path
        self.path = os.path.join(icon_path, FILE_NAME)
        self.data: Dict[str, Any] = {}
        self.read_only = False
        self.template = flat_svg.DEFAULT_TEMPLATE
        self.face_fill: Any = None
        self.side_fill: Any = None
        errors: List[str] = []
        try:
            self.data = self._read()
        except ValueError as error:
            self.read_only = True
            errors.append(str(error))
        version = self.data.get("version", VERSION)
        if isinstance(version, bool) or not isinstance(version, int) or version < 1:
            self.read_only = True
            errors.append("its version is not understood")
        elif version > VERSION:
            self.read_only = True
            errors.append(f"it is of version {version}, newer than this icedit knows ({VERSION})")
        template = self.data.get("template")
        if template is not None:
            if template in template_names():
                self.template = template
            else:
                errors.append(f"there is no template '{flat_svg.plain_text(template)}'")
        for key, name in (("face-fill", "face_fill"), ("side-fill", "side_fill")):
            value = self.data.get(key)
            try:
                if flat_svg.parse_fill(value) is not None:
                    setattr(self, name, value)
            except ValueError as error:
                errors.append(f"its {key} is not understood ({flat_svg.plain_text(error)})")
        self.error: Optional[str] = f"{FILE_NAME}: " + "; ".join(errors) if errors else None

    def _read(self) -> Dict[str, Any]:
        def refuse(constant: str) -> None:
            raise ValueError(f"{constant} is not JSON")

        try:
            info = os.lstat(self.path)
        except FileNotFoundError:
            return {}
        except OSError as error:
            raise ValueError(f"it cannot be read ({error.strerror})") from None
        # Never through a link, which could lead outside the bundle
        if not stat.S_ISREG(info.st_mode) or info.st_size > MAX_FILE_BYTES:
            raise ValueError("it is not a regular file of a sensible size")
        try:
            with open(self.path, encoding="utf-8") as f:
                data = json.load(f, parse_constant=refuse)
        except OSError as error:
            raise ValueError(f"it cannot be read ({error.strerror})") from None
        except (ValueError, RecursionError) as error:
            raise ValueError(f"it cannot be read ({flat_svg.plain_text(error)})") from None
        if not isinstance(data, dict):
            raise ValueError("it cannot be read (not a JSON object)")
        return data

    def effective_fills(self, background: Any) -> Tuple[Any, Any]:
        """The fills of face and side as drawn, given the icon's own background."""
        face = background if self.face_fill is None else self.face_fill
        parsed = flat_svg.parse_fill(face)
        if parsed is None:
            raise FlatIconError("the icon has no background fill")
        side = flat_svg.automatic_side(parsed) if self.side_fill is None else self.side_fill
        return face, side

    def set_value(self, key: str, value: Any) -> None:
        """Sets a key of linux.json, or removes it for None, and writes the file if that changes it.
        Keys this version does not know are kept."""
        if self.read_only:
            raise FlatIconError(f"{self.error}; it is not changed")
        if self.data.get(key) == value:
            return
        if key == "template" and "template" not in self.data and value == self.template:
            return
        data: Dict[str, Any] = {"version": VERSION, **self.data}
        if value is None:
            data.pop(key, None)
        else:
            data[key] = value
        try:
            write_text_atomically(self.path, json.dumps(data, indent=2, allow_nan=False) + "\n")
        except OSError as error:
            raise FlatIconError(f"cannot write {self.path}: {error.strerror or error}") from None


# The commands

def _open(icon_path: str) -> LinuxSettings:
    flat_svg.load_icon(icon_path)  # refuses a folder that is not an icon
    return LinuxSettings(icon_path)


def _background(icon_path: str, warn: Warn) -> Any:
    try:
        return flat_svg.icon_background(flat_svg.load_icon(icon_path).icon_data)
    except ValueError as error:
        warn(f"the icon's background is not understood ({flat_svg.plain_text(error)}); it is drawn white")
        return flat_svg.WHITE_FILL


def info(icon_path: str) -> Dict[str, Any]:
    settings = _open(icon_path)
    face, side = settings.effective_fills(_background(icon_path, lambda _: None))
    return {
        "template": settings.template,
        "face_fill": settings.face_fill,
        "side_fill": settings.side_fill,
        "effective_face_fill": face,
        "effective_side_fill": side,
        "read_only": settings.read_only,
        "error": settings.error,
    }


def compose_to_file(icon_path: str, output_path: str, warn: Warn) -> None:
    """Writes the icon's Linux look to output_path as one flat SVG."""
    settings = _open(icon_path)
    if settings.error:
        warn(settings.error)
    face, side = settings.effective_fills(_background(icon_path, warn))
    flat_svg.compose_to_file(icon_path, output_path, warn, settings.template, face, side)


def set_template(icon_path: str, name: str) -> None:
    settings = _open(icon_path)
    names = template_names()
    if name not in names:
        raise FlatIconError(f"there is no template '{flat_svg.plain_text(name)}'. There are: {', '.join(names)}")
    settings.set_value("template", name)


def _color(text: Optional[str], what: str, kind: str) -> str:
    if not text:
        raise FlatIconError(f"{what} is required for '{kind}'")
    try:
        color = resolve_color(text, strict=True)
        parse_icon_color(color)
    except ValueError as error:
        raise FlatIconError(str(error)) from None
    return color


def _point(text: Optional[str], default: Tuple[float, float], option: str) -> Dict[str, float]:
    if text is None:
        return {"x": default[0], "y": default[1]}
    try:
        x, y = (float(word) for word in text.split(","))
        if not (abs(x) <= 100 and abs(y) <= 100):
            raise ValueError
    except ValueError:
        raise FlatIconError(f"{option} must be two numbers such as 0.5,0, got '{text}'") from None
    return {"x": x, "y": y}


def set_fill(icon_path: str, kind: str, color1: Optional[str] = None, color2: Optional[str] = None,
             start: Optional[str] = None, stop: Optional[str] = None) -> None:
    value: Any = None
    if kind == "solid":
        value = {"solid": _color(color1, "a color", kind)}
    elif kind == "auto-gradient":
        value = {"automatic-gradient": _color(color1, "a color", kind)}
    elif kind == "gradient":
        value = {
            "linear-gradient": [_color(color1, "a color", kind), _color(color2, "--color2", kind)],
            "orientation": {"start": _point(start, (0.5, 0), "--start"), "stop": _point(stop, (0.5, 1), "--stop")},
        }
    elif kind != "icon":
        raise FlatIconError(f"unknown fill type '{kind}'. There are: icon, solid, auto-gradient, gradient")
    _open(icon_path).set_value("face-fill", value)


def set_side(icon_path: str, kind: str, color: Optional[str] = None) -> None:
    value: Any = None
    if kind == "solid":
        value = {"solid": _color(color, "a color", kind)}
    elif kind != "automatic":
        raise FlatIconError(f"unknown side type '{kind}'. There are: automatic, solid")
    _open(icon_path).set_value("side-fill", value)
