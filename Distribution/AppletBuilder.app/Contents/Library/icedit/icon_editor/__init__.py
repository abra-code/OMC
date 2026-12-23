__version__ = "1.0.0"

from .core import (
    IconEditor,
    resolve_color,
    VALID_BLEND_MODES,
    VALID_SHADOW_KINDS,
)
from .icon_validator import validate_icon, generate_variants

__all__ = [
    "__version__",
    "IconEditor",
    "resolve_color",
    "VALID_BLEND_MODES",
    "VALID_SHADOW_KINDS",
    "validate_icon",
    "generate_variants",
]
