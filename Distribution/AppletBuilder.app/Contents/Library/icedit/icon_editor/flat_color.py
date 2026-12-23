"""Colors for flat SVG icons: the color strings of icon.json and those of SVG, as sRGB.

A color is (red, green, blue, alpha), each 0 to 1.
"""

import math
import re
from typing import List, Optional, Tuple

from icon_editor.core import WEB_COLORS

Color = Tuple[float, float, float, float]

WHITE: Color = (1.0, 1.0, 1.0, 1.0)
BLACK: Color = (0.0, 0.0, 0.0, 1.0)

# Linear-light Display P3 to linear-light sRGB. Both have the same white (D65) and tone curve.
_P3_TO_SRGB = (
    (1.2249401763, -0.2249401763, 0.0),
    (-0.0420569547, 1.0420569547, 0.0),
    (-0.0196375546, -0.0786360456, 1.0982736001),
)


def _to_linear(v: float) -> float:
    return v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4


def _from_linear(v: float) -> float:
    return v * 12.92 if v <= 0.0031308 else 1.055 * v ** (1 / 2.4) - 0.055


def _clamp(v: float) -> float:
    return min(1.0, max(0.0, v))


def display_p3_to_srgb(r: float, g: float, b: float) -> Tuple[float, float, float]:
    """A Display P3 color as sRGB. What sRGB cannot show is brought to its nearest limit."""
    linear = [_to_linear(_clamp(v)) for v in (r, g, b)]
    out = [_clamp(_from_linear(_clamp(sum(k * v for k, v in zip(row, linear))))) for row in _P3_TO_SRGB]
    return (out[0], out[1], out[2])


def parse_icon_color(text: object) -> Color:
    """A color string of icon.json, such as "srgb:1,0,0,1" or "extended-gray:0.5,1".
    ValueError when it is not one."""
    if not isinstance(text, str) or ":" not in text:
        raise ValueError(f"not a color: {text!r}")
    space, values = text.split(":", 1)
    try:
        v = [float(part) for part in values.split(",")]
    except ValueError:
        raise ValueError(f"not a color: {text!r}") from None
    if not all(math.isfinite(part) for part in v):
        raise ValueError(f"not a color: {text!r}")
    space = space.strip().lower()
    if space in ("gray", "extended-gray") and len(v) in (1, 2):
        gray = _clamp(v[0])
        return (gray, gray, gray, _clamp(v[1]) if len(v) == 2 else 1.0)
    if space in ("srgb", "extended-srgb", "display-p3") and len(v) in (3, 4):
        if space == "display-p3":
            r, g, b = display_p3_to_srgb(v[0], v[1], v[2])
        else:
            r, g, b = (_clamp(part) for part in v[:3])
        return (r, g, b, _clamp(v[3]) if len(v) == 4 else 1.0)
    raise ValueError(f"color space not supported: {text!r}")


def icon_color_text(color: Color) -> str:
    """color in icon.json's own form."""
    return "srgb:%.5f,%.5f,%.5f,%.5f" % color


def brightness(color: Color) -> float:
    """How light color looks, 0 to 1: its relative luminance, without its alpha."""
    r, g, b = (_to_linear(_clamp(v)) for v in color[:3])
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def mix(color: Color, other: Color, amount: float) -> Color:
    """color moved toward other by amount, 0 to 1. The alpha stays."""
    r, g, b = (a + (z - a) * amount for a, z in zip(color[:3], other[:3]))
    return (r, g, b, color[3])


def hex_text(color: Tuple[float, ...]) -> str:
    return "#%02x%02x%02x" % tuple(round(_clamp(v) * 255) for v in color[:3])


_HEX = re.compile(r"#(?:[0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})")
_FUNCTION = re.compile(r"(rgba?|hsla?|color)\(([^()]*)\)")


def _channel(word: str, full: float) -> float:
    """A number, or a percentage of full."""
    value = float(word[:-1]) / 100 * full if word.endswith("%") else float(word)
    if not math.isfinite(value):
        raise ValueError(word)
    return value


def _hue_to_channel(p: float, q: float, t: float) -> float:
    t %= 1
    if t < 1 / 6:
        return p + (q - p) * 6 * t
    if t < 1 / 2:
        return q
    if t < 2 / 3:
        return p + (q - p) * (2 / 3 - t) * 6
    return p


def parse_svg_color(text: str) -> Optional[Color]:
    """An SVG or CSS color, or None when it is not one. "none", "currentColor" and url() are paints,
    not colors, and are for the caller."""
    text = text.strip().lower()
    if text == "transparent":
        return (0.0, 0.0, 0.0, 0.0)
    if text == "midnightblue":
        text = "#191970"
    if text in WEB_COLORS:
        r, g, b = (float(v) for v in WEB_COLORS[text].split(","))
        return (r, g, b, 1.0)
    if _HEX.fullmatch(text):
        digits = text[1:]
        if len(digits) <= 4:
            digits = "".join(d * 2 for d in digits)
        v = [int(digits[i:i + 2], 16) / 255 for i in range(0, len(digits), 2)]
        return (v[0], v[1], v[2], v[3] if len(v) == 4 else 1.0)
    match = _FUNCTION.fullmatch(text)
    if not match:
        return None
    name = match.group(1)
    words: List[str] = [w for w in re.split(r"[\s,/]+", match.group(2).strip()) if w]
    try:
        if name == "color":
            if len(words) not in (4, 5) or words[0] not in ("srgb", "display-p3"):
                return None
            r, g, b = (_channel(w, 1) for w in words[1:4])
            if words[0] == "display-p3":
                r, g, b = display_p3_to_srgb(r, g, b)
            alpha = words[4:]
        elif len(words) not in (3, 4):
            return None
        elif name.startswith("rgb"):
            r, g, b = (_channel(w, 255) / 255 for w in words[:3])
            alpha = words[3:]
        else:
            hue = float(words[0][:-3] if words[0].endswith("deg") else words[0]) / 360
            saturation, light = (_clamp(float(w.rstrip("%")) / 100) for w in words[1:3])
            q = light * (1 + saturation) if light < 0.5 else light + saturation - light * saturation
            p = 2 * light - q
            r, g, b = (_hue_to_channel(p, q, hue + third) for third in (1 / 3, 0, -1 / 3))
            alpha = words[3:]
        return (_clamp(r), _clamp(g), _clamp(b), _clamp(_channel(alpha[0], 1)) if alpha else 1.0)
    except (ValueError, OverflowError):
        return None
