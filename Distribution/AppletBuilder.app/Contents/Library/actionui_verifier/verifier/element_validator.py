"""
Validates a single ActionUI element node and its subtree recursively.
"""
from __future__ import annotations

import re

from .errors import ValidationIssue
from .schema_loader import SchemaLoader
from .property_validator import validate_property, _validate_object_props
from .platform_filter import (
    ALL_PLATFORMS,
    split_platform_suffix,
    format_suffix_label,
    platform_matches,
    platforms_include,
    select_variant,
)


# Top-level keys that are structural (never element-specific properties).
_STRUCTURAL_KEYS = {"type", "id", "properties"}

# Universal subview keys any element may carry (from View schema). contextMenu (the
# menu's action-item array) and contextMenuPreview (the optional preview view) mirror
# SwiftUI's `.contextMenu(menuItems:preview:)` two-builder shape; swipeActions (the
# leading/trailing swipe action-Button array) mirrors `.swipeActions(edge:allowsFullSwipe:)`;
# safeAreaInset (a single view placed in the safe area on an edge) mirrors `.safeAreaInset(edge:...)`.
# All are element subtrees, not properties, so they are validated recursively here.
_UNIVERSAL_SUBVIEW_KEYS = {"overlay", "sheet", "popover", "fullScreenCover", "background", "backgroundView", "toolbar", "contextMenu", "contextMenuPreview", "swipeActions", "safeAreaInset"}

# Annotation-only keys: intentional JSON "comments"; silently allowed everywhere
_ANNOTATION_KEYS = {"description", "note", "comment", "info"}

# Boolean properties that an element inside a data-driven "template" may give as a
# string: the runtime reads them from the row after substituting the $N column
# references ("true" or "1" is on, "false", "0" or empty is off).
_ROW_BOOL_KEYS = {"isOn", "disabled", "hidden", "collapsed"}

# Exactly one column reference, the form of "isOn" that lets a Toggle in a template
# write its state back into its row. "$0" (all columns) does not name one column.
_SINGLE_COLUMN_REF = re.compile(r"\$[0-9]+")


def _is_single_column_ref(value) -> bool:
    return isinstance(value, str) and _SINGLE_COLUMN_REF.fullmatch(value) is not None and value.strip("$0") != ""


def _expand_suffixed_keys(
    obj: dict, path: str
) -> tuple[dict[str, list[tuple[str | None, object]]], list[ValidationIssue]]:
    """Group object keys by base, returning a `{base: [(suffix_or_None, value), ...]}`
    map plus warnings for keys with unknown platform suffixes.

    Keys with an unknown suffix are dropped from the result (matching runtime
    behavior). Their full original key is named in the warning so authors can
    locate the typo.
    """
    expanded: dict[str, list[tuple[str | None, object]]] = {}
    warnings: list[ValidationIssue] = []
    for key, value in obj.items():
        base, suffix = split_platform_suffix(key)
        if suffix is None:
            expanded.setdefault(base, []).append((None, value))
        elif suffix in ALL_PLATFORMS:
            expanded.setdefault(base, []).append((suffix, value))
        else:
            warnings.append(ValidationIssue(
                "warning", path,
                f"unknown platform suffix in key '{key}' (suffix='{suffix}'); "
                f"key will be dropped at runtime. Known platforms: "
                f"{', '.join(sorted(ALL_PLATFORMS))}"
            ))
    return expanded, warnings


class ElementValidator:
    def __init__(self, loader: SchemaLoader, target_platform: str | None = None):
        self._loader = loader
        self._known_types = loader.known_types()
        self._view_props = loader.view_schema().get("properties", {})
        # When set, validate as if the JSON were deployed to this single
        # platform: variants suffixed for other platforms are dropped (as they
        # are at runtime) and platform-restricted properties used here are
        # flagged. When None, validate as cross-platform ActionUI JSON.
        self._target_platform = target_platform

    def validate(self, node: dict, path: str, seen_ids: set, _is_root: bool = True,
                 _in_template: bool = False) -> list[ValidationIssue]:
        # `_in_template`: the node is a data-driven "template" or inside one, where the
        # row data supplies some property values (see _ROW_BOOL_KEYS).
        issues: list[ValidationIssue] = []
        sep = ": " if _is_root else "."

        expanded, suffix_warnings = _expand_suffixed_keys(node, path)
        issues += suffix_warnings

        # In deployment mode, resolve the node's keys as the runtime filter does:
        # only the winning variant of `type`, `id`, `properties` and each subview
        # key survives on the target platform, so only that variant is checked.
        # (Variants of keys inside `properties` are handled in _validate_properties.)
        had_type = "type" in expanded
        if self._target_platform is not None:
            selected: dict[str, list[tuple[str | None, object]]] = {}
            for base, variants in expanded.items():
                winner = select_variant(variants, self._target_platform)
                if winner is not None:
                    selected[base] = [winner]
            expanded = selected

        # ── type ──────────────────────────────────────────────────────────────
        # `type` may appear unsuffixed or as `type:<platform>`. Each variant
        # must be a known element type.
        type_variants = expanded.get("type", [])
        if not type_variants:
            if had_type and not _is_root:
                # The type is given only for other platforms: the runtime skips the element
                # here (as it drops other platforms' properties), so there is nothing to check.
                return issues
            if had_type:
                issues.append(ValidationIssue(
                    "error", path,
                    f"no 'type' variant applies to target platform '{self._target_platform}'"
                ))
            else:
                issues.append(ValidationIssue("error", path, "missing or invalid 'type' field"))
            return issues

        # suffix -> validated type name (only types that exist as schemas)
        type_by_suffix: dict[str | None, str] = {}
        for suffix, value in type_variants:
            label = format_suffix_label("type", suffix)
            if not isinstance(value, str) or not value:
                issues.append(ValidationIssue(
                    "error", path, f"'{label}' must be a non-empty string"
                ))
                continue
            if value not in self._known_types:
                issues.append(ValidationIssue(
                    "error", path,
                    f"unknown element type '{value}' for '{label}'; no schema found"
                ))
                continue
            type_by_suffix[suffix] = value

        variant_types = sorted(set(type_by_suffix.values()))
        if not variant_types:
            # No variant resolved to a known type — can't validate further.
            return issues

        # The primary type pairs with the unsuffixed `properties` block. It is
        # the unsuffixed `type`, or the only type left (always the case in
        # deployment mode). An element whose platform variants name different
        # types and that has no unsuffixed `type` has no primary type: its
        # unsuffixed `properties` apply under every variant, so they are
        # checked against all of them, whatever the key order in the file.
        primary_type = type_by_suffix.get(None)
        if primary_type is None and len(variant_types) == 1:
            primary_type = variant_types[0]
        type_label = primary_type or " or ".join(variant_types)

        # ── id ────────────────────────────────────────────────────────────────
        # id is always optional. When present it must be a positive non-zero
        # integer, unique in the tree. Multiple platform variants of the same
        # id value on a single node are de-duped (only counted once against
        # seen_ids) since at runtime only one variant survives the filter.
        seen_in_node: set = set()
        for suffix, el_id in expanded.get("id", []):
            label = format_suffix_label("id", suffix)
            if el_id is None:
                continue
            if isinstance(el_id, bool) or not isinstance(el_id, int):
                issues.append(ValidationIssue(
                    "error", path,
                    f"'{label}' must be an integer, got {type(el_id).__name__}"
                ))
            elif el_id == 0:
                issues.append(ValidationIssue(
                    "error", path, f"'{label}' 0 is invalid — must be a positive non-zero integer"
                ))
            elif el_id < 0:
                issues.append(ValidationIssue(
                    "error", path,
                    f"'{label}' {el_id} is negative — negative IDs are auto-generated; do not set them manually"
                ))
            elif el_id in seen_in_node:
                continue  # same id repeated across platform variants on this node — fine
            elif el_id in seen_ids:
                issues.append(ValidationIssue(
                    "error", path,
                    f"duplicate '{label}' {el_id} — IDs must be unique across the entire view tree"
                ))
            else:
                seen_ids.add(el_id)
                seen_in_node.add(el_id)

        # Collect schemas for every type variant so topLevelKeys / subviewKeys
        # accept keys that are valid under any platform's chosen type.
        type_schemas: list[dict] = []
        for t in variant_types:
            s = self._loader.element_schema(t)
            if s:
                type_schemas.append(s)
        if not type_schemas:
            return issues

        # ── top-level keys ────────────────────────────────────────────────────
        allowed_top = set(_STRUCTURAL_KEYS) | set(_UNIVERSAL_SUBVIEW_KEYS)
        for s in type_schemas:
            allowed_top |= set(s.get("topLevelKeys", []))

        # Keys whose value is a list of alternatives, each holding an element: AdaptiveView's layouts.
        alternatives: dict[str, dict] = {}
        for s in type_schemas:
            for key in s.get("topLevelKeys", []):
                spec = s.get(key)
                if isinstance(spec, dict) and spec.get("alternatives") is True:
                    alternatives[key] = spec
        for key in sorted(alternatives):
            if key not in expanded:
                issues.append(ValidationIssue("error", path, f"required key '{key}' is missing"))
        if _in_template and alternatives:
            issues.append(ValidationIssue("warning", path, f"{type_label} shows nothing in a template"))

        for base in expanded:
            if base not in allowed_top:
                issues.append(ValidationIssue(
                    "warning", path,
                    f"unexpected top-level key '{base}' for {type_label}"
                ))

        # ── properties ────────────────────────────────────────────────────────
        # Each `properties:X` variant pairs with the matching `type:X` schema.
        # Any other `properties` block pairs with the primary type, or with
        # every type variant when there is no primary type.
        for suffix, props in expanded.get("properties", []):
            label_path = f"{path}{sep}{format_suffix_label('properties', suffix)}"
            if not isinstance(props, dict):
                issues.append(ValidationIssue("error", label_path, "must be an object"))
                continue
            paired_type = type_by_suffix.get(suffix) or primary_type
            if paired_type is not None:
                paired_schema = self._loader.element_schema(paired_type)
                paired_own_props = paired_schema.get("ownProperties", {}) if paired_schema else {}
                paired_label = paired_type
            else:
                paired_own_props = self._merged_own_props(variant_types)
                paired_label = type_label
            issues += self._validate_properties(
                props, paired_own_props, paired_label, label_path, in_template=_in_template
            )

        # ── recursive children / subviews ─────────────────────────────────────
        # Subview keys allowed: union of every type variant's topLevelKeys plus
        # the universal subview set. Sorted so that which of two subtrees reports
        # a duplicate id does not vary between runs.
        all_subview_keys: set[str] = set(_UNIVERSAL_SUBVIEW_KEYS)
        for s in type_schemas:
            all_subview_keys |= set(s.get("topLevelKeys", []))

        for child_key in sorted(all_subview_keys):
            variants = expanded.get(child_key, [])
            if len(variants) <= 1:
                for suffix, children in variants:
                    child_label = f"{path}{sep}{format_suffix_label(child_key, suffix)}"
                    issues += self._validate_subview_value(
                        children, child_label, seen_ids, _in_template or child_key == "template",
                        alternatives.get(child_key))
                continue
            # Platform variants of one subview key (`children`, `children:ios`)
            # never survive together at runtime, so the same id may appear in
            # each of them. Check every variant against the ids seen so far,
            # but not against its sibling variants; then record all their ids.
            ids_before = set(seen_ids)
            for suffix, children in variants:
                child_label = f"{path}{sep}{format_suffix_label(child_key, suffix)}"
                variant_ids = set(ids_before)
                issues += self._validate_subview_value(
                    children, child_label, variant_ids, _in_template or child_key == "template",
                    alternatives.get(child_key))
                seen_ids |= variant_ids

        return issues

    def _merged_own_props(self, type_names: list[str]) -> dict:
        """Union of the ownProperties of `type_names`, for a `properties` block
        that applies under several element types. On a key known to more than
        one type, the spec of the first type in `type_names` is used. A property
        is required only when every type requires it."""
        own_props_list = []
        for t in type_names:
            s = self._loader.element_schema(t)
            own_props_list.append(s.get("ownProperties", {}) if s else {})
        merged: dict = {}
        for own_props in own_props_list:
            for key, spec in own_props.items():
                merged.setdefault(key, spec)
        for key, spec in merged.items():
            if spec.get("required") and not all(
                p.get(key, {}).get("required") for p in own_props_list
            ):
                merged[key] = {**spec, "required": False}
        return merged

    def _validate_alternatives(self, val, spec: dict, path: str, seen_ids: set,
                               in_template: bool) -> list[ValidationIssue]:
        """AdaptiveView's layouts: objects with a name, conditions and one element each. Only
        one layout is shown at a time, so an id may be in several of them: it is then one
        element, whose types must not have values of different kinds. Mirrors
        validateAlternatives in the Swift verifier."""
        if not isinstance(val, list) or not val:
            return [ValidationIssue("error", path, "must be an array of at least one layout")]
        issues: list[ValidationIssue] = []
        ids_before = set(seen_ids)
        names: set[str] = set()
        type_by_id: dict[int, str] = {}
        condition_spec = spec.get("properties", {}).get("when", {})

        def check_content(node: dict, node_path: str) -> list[ValidationIssue]:
            # Platform variants of "content" never survive together either: each is
            # checked against the ids outside the layouts only.
            ids = set(ids_before)
            found = self.validate(node, node_path, ids, _is_root=False, _in_template=in_template)
            seen_ids.update(ids)
            return found

        for index, layout in enumerate(val):
            ipath = f"{path}[{index}]"
            if not isinstance(layout, dict):
                issues.append(ValidationIssue("error", ipath, "layout must be an object"))
                continue
            if self._target_platform is not None:
                issues += _expand_suffixed_keys(layout, ipath)[1]
                layout = self._selected(layout)
            issues += _validate_object_props(layout, spec, ipath, check_content)
            for key in sorted(layout):
                if split_platform_suffix(key)[0] == "when" and isinstance(layout[key], list):
                    for position, condition in enumerate(layout[key]):
                        if isinstance(condition, dict):
                            issues += _validate_object_props(condition, condition_spec, f"{ipath}.{key}[{position}]", None)
            name = layout.get("name")
            if isinstance(name, str):
                if not name:
                    issues.append(ValidationIssue("error", f"{ipath}.name", "a layout's name must not be empty"))
                elif name in names:
                    issues.append(ValidationIssue("error", f"{ipath}.name", f"duplicate layout name '{name}'"))
                names.add(name)
            if index < len(val) - 1 and not any(split_platform_suffix(k)[0] == "when" for k in layout):
                issues.append(ValidationIssue(
                    "warning", ipath,
                    "a layout without 'when' is for every size: the layouts after it are never shown"
                ))
            types: dict[int, str] = {}
            self._collect_types(layout.get("content"), types)
            for el_id, el_type in sorted(types.items()):
                other = type_by_id.setdefault(el_id, el_type)
                kinds, other_kinds = self._value_kinds(el_type), self._value_kinds(other)
                if kinds is not None and other_kinds is not None and kinds != other_kinds:
                    issues.append(ValidationIssue(
                        "error", f"{ipath}.content",
                        f"id {el_id} is a {el_type} here and a {other} in another layout: "
                        "their values differ in kind, so they cannot share an id"
                    ))
        return issues

    def _selected(self, obj: dict) -> dict:
        """The keys that survive on the target platform, without their suffixes."""
        result = {}
        for base, variants in _expand_suffixed_keys(obj, "")[0].items():
            winner = select_variant(variants, self._target_platform)
            if winner is not None:
                result[base] = winner[1]
        return result

    def _collect_types(self, value, types: dict) -> None:
        """The type of each element with an id in `value` and below. Without a target
        platform, ids and types given per platform are left out."""
        if isinstance(value, list):
            for item in value:
                self._collect_types(item, types)
        elif isinstance(value, dict):
            if self._target_platform is not None:
                value = self._selected(value)
            el_id, el_type = value.get("id"), value.get("type")
            if isinstance(el_id, int) and not isinstance(el_id, bool) and el_id > 0 and isinstance(el_type, str):
                types[el_id] = el_type
            # Sorted, as the Swift verifier walks it: a later find of an id wins.
            for key in sorted(value):
                if split_platform_suffix(key)[0] not in ("properties", "template"):
                    self._collect_types(value[key], types)

    def _value_kinds(self, type_name: str) -> list | None:
        """The JSON types of an element type's value. None: it has none."""
        schema = self._loader.element_schema(type_name) or {}
        value = schema.get("observable", {}).get("value")
        return value.get("types") if isinstance(value, dict) else None

    def _validate_subview_value(self, val, child_path: str, seen_ids: set,
                                in_template: bool = False,
                                alternatives: dict | None = None) -> list[ValidationIssue]:
        if alternatives is not None:
            return self._validate_alternatives(val, alternatives, child_path, seen_ids, in_template)
        issues: list[ValidationIssue] = []
        if isinstance(val, list):
            for i, child in enumerate(val):
                ipath = f"{child_path}[{i}]"
                if isinstance(child, dict):
                    issues += self.validate(child, ipath, seen_ids, _is_root=False, _in_template=in_template)
                elif isinstance(child, list):
                    # 2D array (e.g., Grid rows)
                    for j, cell in enumerate(child):
                        cpath = f"{ipath}[{j}]"
                        if isinstance(cell, dict):
                            issues += self.validate(cell, cpath, seen_ids, _is_root=False, _in_template=in_template)
                        else:
                            issues.append(ValidationIssue("error", cpath, "cell must be an object"))
                else:
                    issues.append(ValidationIssue("error", ipath, "child must be an object"))
        elif isinstance(val, dict):
            issues += self.validate(val, child_path, seen_ids, _is_root=False, _in_template=in_template)
        return issues

    def _validate_embedded(self, node: dict, path: str) -> list[ValidationIssue]:
        """An element held in a property ("element": true), such as a chart annotation's
        view: it is built for each row as a template row is, and never registered, so its
        ids are its own. Mirrors validateEmbedded in the Swift verifier."""
        return self.validate(node, path, set(), _is_root=False, _in_template=True)

    def _validate_properties(
        self,
        properties: dict,
        own_props: dict,
        element_type: str,
        path: str,
        base_props: dict | None = None,
        kind: str = "property",
        in_template: bool = False,
    ) -> list[ValidationIssue]:
        # Validates one key/value block against `own_props` specs, falling back
        # to `base_props` (the View base schema) for keys not in `own_props`.
        # `kind` names the block in warning/error messages (e.g. "property").
        issues: list[ValidationIssue] = []
        if base_props is None:
            base_props = self._view_props
        expanded, suffix_warnings = _expand_suffixed_keys(properties, path)
        issues += suffix_warnings

        for base, variants in expanded.items():
            if base in own_props:
                spec = own_props[base]
            elif base in base_props:
                spec = base_props[base]
            else:
                spec = None

            for suffix, value in variants:
                label = format_suffix_label(base, suffix)

                # In deployment mode, a variant suffixed for a different platform
                # is dropped at runtime — skip it entirely (no schema or typo check).
                if (self._target_platform is not None and suffix is not None
                        and suffix in ALL_PLATFORMS
                        and not platform_matches(suffix, self._target_platform)):
                    continue

                if spec is not None:
                    issues += self._check_property_platform(base, suffix, spec, label, path)
                    if in_template and base in _ROW_BOOL_KEYS and isinstance(value, str):
                        continue  # read from the row as a Boolean
                    issues += validate_property(label, value, spec, path, self._validate_embedded)
                elif base in _ANNOTATION_KEYS:
                    issues.append(ValidationIssue(
                        "info",
                        f"{path}.{label}",
                        f"'{label}' is an annotation key used as a JSON comment; ignored at runtime"
                    ))
                else:
                    known_in = f"{element_type} or View base" if base_props else element_type
                    issues.append(ValidationIssue(
                        "warning",
                        f"{path}.{label}",
                        f"'{label}' is not a known {kind} for {known_in}; possible typo"
                    ))

        # Required own properties — satisfied if ANY variant (suffixed or not) is present.
        for key, spec in own_props.items():
            if spec.get("required") and key not in expanded:
                issues.append(ValidationIssue(
                    "error", f"{path}.{key}",
                    f"required {kind} '{key}' is missing"
                ))

        # A Toggle in a template keeps its state in its row, which it can only write
        # back when isOn is exactly one column reference.
        if in_template and element_type == "Toggle":
            is_on = [(s, v) for s, v in expanded.get("isOn", [])
                     if self._target_platform is None or s is None
                     or platform_matches(s, self._target_platform)]
            if not is_on:
                issues.append(ValidationIssue(
                    "warning", path,
                    "Toggle in a template has no 'isOn' column reference such as \"$1\"; "
                    "it cannot keep its state and is display-only"
                ))
            for suffix, value in is_on:
                if not _is_single_column_ref(value):
                    label = format_suffix_label("isOn", suffix)
                    issues.append(ValidationIssue(
                        "warning", f"{path}.{label}",
                        f"'{label}' of a Toggle in a template must be a single column reference "
                        "such as \"$1\"; the Toggle cannot keep its state and is display-only"
                    ))

        # An Image's contentMode keeps the aspect ratio of a resizable image and does
        # nothing otherwise, as SwiftUI's .aspectRatio(contentMode:) on an image that is
        # not resizable.
        if element_type == "Image":
            modes = expanded.get("contentMode", [])
            sizing = expanded.get("resizable", [])
            # Each contentMode in effect, with the resizable the runtime picks beside it:
            # deployed, the variants that survive for the target; cross-platform, for each
            # contentMode the resizable picked on that variant's platforms (the unsuffixed
            # one for an unsuffixed contentMode).
            pairs = []
            if self._target_platform is not None:
                mode = select_variant(modes, self._target_platform)
                if mode is not None:
                    picked = select_variant(sizing, self._target_platform)
                    pairs.append((mode[0], picked[1] if picked else None))
            else:
                for suffix, _ in modes:
                    if suffix is not None:
                        picked = select_variant(sizing, suffix)
                        pairs.append((suffix, picked[1] if picked else None))
                    else:
                        plain = [v for s, v in sizing if s is None]
                        pairs.append((None, plain[0] if plain else None))
            for suffix, resizable in pairs:
                if resizable is not True:
                    label = format_suffix_label("contentMode", suffix)
                    issues.append(ValidationIssue(
                        "warning", f"{path}.{label}",
                        f"'{label}' has no effect unless 'resizable' is true, as in SwiftUI; "
                        "add \"resizable\": true to scale the image"
                    ))

        return issues

    def _check_property_platform(
        self, base: str, suffix: str | None, spec: dict, label: str, path: str
    ) -> list[ValidationIssue]:
        """Warn when a platform-restricted property is used outside its platforms.

        A property whose schema has no `platforms` key is common (valid
        everywhere) and never warns. For a restricted property:

          - Deployment mode (target set): the variant is active for the target
            (base key, or a suffix matching it). Warn if the property isn't
            available there.
          - Cross-platform mode (no target): warn if used as a base key (it will
            be silently ignored on platforms that lack it — suffix it instead),
            or if suffixed for a platform the property doesn't support.
        """
        plats = spec.get("platforms")
        if plats is None:
            return []

        if self._target_platform is not None:
            if not platforms_include(plats, self._target_platform):
                return [ValidationIssue(
                    "warning", f"{path}.{label}",
                    f"'{label}': property '{base}' is not available on target "
                    f"platform '{self._target_platform}' (available on: {plats})"
                )]
            return []

        if suffix is None:
            return [ValidationIssue(
                "warning", f"{path}.{label}",
                f"'{base}' is platform-specific (available on: {plats}); in "
                f"cross-platform JSON, suffix it (e.g. '{base}:{plats[0]}') so it "
                f"is applied only where supported"
            )]
        if suffix in ALL_PLATFORMS and not platforms_include(plats, suffix):
            return [ValidationIssue(
                "warning", f"{path}.{label}",
                f"'{label}': property '{base}' is not available on '{suffix}' "
                f"(available on: {plats})"
            )]
        return []
