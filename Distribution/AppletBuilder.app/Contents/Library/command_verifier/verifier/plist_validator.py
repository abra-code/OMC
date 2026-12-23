"""
Top-level driver for Command.plist validation.

Unlike the ActionUI verifier (a recursive element-tree walk), Command.plist has a
fixed shallow structure, so this driver runs a fixed set of passes:

  Pass A — Root:    COMMAND_LIST (array, required) + VERSION (==2, required-value)
  Pass B — Command: each dict in COMMAND_LIST against Command.json
  Pass C — Sub-dict: each present sub-dict key against its own <NAME>.json schema
                     (recursed one more level for SORT_OPTIONS, STEPS[], …)

Per-value type/enum/oneOf/array checks are delegated to value_validator.
Conditional rules (requires/conflictsWith/appliesWhen) are applied here and are
expanded in Phase 3; Layer 2 bundle cross-references are applied by the caller
via bundle_resolver.
"""
from __future__ import annotations

import re

from .errors import ValidationIssue
from .schema_loader import SchemaLoader
from .value_validator import validate_value, check_mutual_exclusion
from .exec_modes import MODE_CLASSES as _MODE_CLASSES, MODE_CLASS_LABEL as _MODE_CLASS_LABEL, effective_execution_mode as _effective_execution_mode
from .exec_modes import SHELL_INLINE_MODES as _SHELL_INLINE_MODES

# Command keys accepted as comments / human metadata; the engine reads none of them.
_COMMAND_ANNOTATION_KEYS = {"VERSION", "NOTES", "CATEGORIES"}

_COND_IN_RE = re.compile(r"^(\w+)\s+in\s+\[(.*)\]$")

# An inline special word, such as __OBJ_TEXT__ or __ACTIONUI_VIEW_3_VALUE__. The engine
# substitutes a word only when it is a whole COMMAND array element (GetSpecialWordID),
# so this is matched against the whole element.
_SPECIAL_WORD_RE = re.compile(r"__[A-Z][A-Z0-9_]*__")

# Special words whose value the applet or the system supplies: its own folders,
# process and command identifiers. Every other special word carries data from
# outside the applet (selected text, file names and paths, what the user typed or
# chose in a dialog or window), and a word not listed here is taken for one of
# those. The last two carry outside data too, but the engine never puts them in
# command text (OnMyCommand::AppendTextToCommand), only in the environment.
_OWN_VALUE_WORDS = {
    "__MY_BUNDLE_PATH__", "__MY_HOST_BUNDLE_PATH__", "__MY_EXTERNAL_BUNDLE_PATH__",
    "__OMC_RESOURCES_PATH__", "__OMC_SUPPORT_PATH__",
    "__APP_BUNDLE_PATH__", "__APP_DATA_PATH__",
    "__APP_PROCESS_ID__", "__FRONT_PROCESS_ID__",
    "__CURRENT_COMMAND_GUID__", "__PARENT_COMMAND_GUID__", "__PARENT_DIALOG_GUID__", "__NIB_DLG_GUID__",
    "__ACTIONUI_WINDOW_UUID__", "__ACTIONUI_TRIGGER_VIEW_ID__", "__ACTIONUI_TRIGGER_VIEW_PART_ID__",
    "__ACTIONUI_REMOTE_ENDPOINT__",
    "__ACTIONUI_TRIGGER_CONTEXT__", "__TRIGGER_URL__",
}

# ESCAPE_SPECIAL_CHARS values that do not make an inserted value safe in shell
# text, with what each does and what to use in its place.
_NOT_SHELL_SAFE_ESCAPING = {
    "esc_with_percent": ("leaves $ ( ) ; & ' * ! as they are",
                         "'esc_with_percent_all' for a value inside a URL, "
                         "'esc_wrap_with_single_quotes_for_shell' for a whole URL"),
    "esc_none": ("inserts the value as it is",
                 "'esc_wrap_with_single_quotes_for_shell' with the word outside quotes"),
    "esc_for_applescript": ("escapes for AppleScript text, not for a shell",
                            "'esc_wrap_with_single_quotes_for_shell' with the word outside quotes"),
}

# Commands the engine refuses to run for a URL whatever URL_INVOCABLE says
# (OnMyCommandCM::GetURLInvocationStatus). Matching is exact, as the engine's is.
_LIFECYCLE_COMMAND_IDS = frozenset({
    "app.will.launch", "app.did.launch", "app.did.activate",
    "app.did.deactivate", "app.will.terminate",
})
# OMCDialog::IsPredefinedDialogCommandID, including the 4-character Carbon ids.
_PREDEFINED_DIALOG_COMMAND_IDS = frozenset({
    "omc.dialog.ok", "omc.dialog.cancel", "omc.dialog.initialize",
    "omc.dialog.terminate.ok", "omc.dialog.terminate.cancel",
    "ok  ", "cncl", "ini!", "end!", "cnc!",
})
# Keys of NIB_DIALOG / ACTIONUI_WINDOW that name a window's event handlers.
_DIALOG_SUBCOMMAND_KEYS = (
    "INIT_SUBCOMMAND_ID", "END_OK_SUBCOMMAND_ID", "END_CANCEL_SUBCOMMAND_ID",
    "WINDOW_DID_ACTIVATE_SUBCOMMAND_ID", "WINDOW_DID_DEACTIVATE_SUBCOMMAND_ID",
)


def _eval_condition(cond: str, obj: dict, dialog_name: str | None) -> bool:
    cond = cond.strip()
    if cond.startswith("mode:"):
        return _effective_execution_mode(obj) in _MODE_CLASSES.get(cond[5:], set())
    if cond.startswith("dialog="):
        return dialog_name == cond[len("dialog="):]
    m = _COND_IN_RE.match(cond)
    if m:
        opts = [o.strip() for o in m.group(2).split(",")]
        return obj.get(m.group(1)) in opts
    if "=" in cond:
        key, val = cond.split("=", 1)
        return obj.get(key.strip()) == val.strip()
    return cond in obj


def _humanize_condition(cond: str) -> str:
    cond = cond.strip()
    if cond.startswith("mode:"):
        return _MODE_CLASS_LABEL.get(cond[5:], cond)
    if cond.startswith("dialog="):
        return f"the dialog is {cond[len('dialog='):]}"
    m = _COND_IN_RE.match(cond)
    if m:
        return f"{m.group(1)} is one of [{m.group(2)}]"
    if "=" in cond:
        key, val = cond.split("=", 1)
        return f"{key.strip()} is '{val.strip()}'"
    return f"{cond} is set"


class PlistValidator:
    def __init__(self, loader: SchemaLoader):
        self._loader = loader

    # ── entry point ─────────────────────────────────────────────────────────
    def validate(self, root, path: str) -> list[ValidationIssue]:
        issues: list[ValidationIssue] = []

        if not isinstance(root, dict):
            return [ValidationIssue("error", path, "root of Command.plist must be a dictionary")]

        issues += self._validate_root(root, path)

        command_list = root.get("COMMAND_LIST")
        if isinstance(command_list, list):
            for i, cmd in enumerate(command_list):
                cpath = self._command_path(cmd, i)
                if isinstance(cmd, dict):
                    issues += self._validate_command(cmd, cpath)
                else:
                    issues.append(ValidationIssue("error", cpath, "command must be a dictionary"))
            issues += self._check_url_invocable(command_list)
        return issues

    # -- URL_INVOCABLE on a command no URL can run --
    def _check_url_invocable(self, command_list: list) -> list[ValidationIssue]:
        """URL_INVOCABLE=true on a lifecycle command or a dialog event handler.

        The engine refuses those for a URL whatever the key says, so the key there is
        either a mistake about what the command is or an attempt to expose a handler
        that must not be exposed. Either way the link will not work: an error.
        The dialog handler ids are collected across the whole command list, not per
        command group, which is how the engine decides too.
        """
        dialog_handler_ids: set[str] = set(_PREDEFINED_DIALOG_COMMAND_IDS)
        for cmd in command_list:
            if not isinstance(cmd, dict):
                continue
            for container_key in ("NIB_DIALOG", "ACTIONUI_WINDOW"):
                sub = cmd.get(container_key)
                if isinstance(sub, dict):
                    for k in _DIALOG_SUBCOMMAND_KEYS:
                        ref = sub.get(k)
                        if isinstance(ref, str) and ref:
                            dialog_handler_ids.add(ref)

        issues: list[ValidationIssue] = []
        for i, cmd in enumerate(command_list):
            if not isinstance(cmd, dict) or cmd.get("URL_INVOCABLE") is not True:
                continue
            cid = cmd.get("COMMAND_ID")
            # The lifecycle dispatch finds its command by id or by NAME, so the engine
            # refuses a command NAMEd like a lifecycle id too, whatever its id is.
            name = cmd.get("NAME")
            if isinstance(name, list):
                name = "".join(part for part in name if isinstance(part, str))
            where = f"{self._command_path(cmd, i)}.URL_INVOCABLE"
            lifecycle = next((v for v in (cid, name) if isinstance(v, str) and v in _LIFECYCLE_COMMAND_IDS), None)
            if lifecycle is not None:
                issues.append(ValidationIssue(
                    "error", where,
                    f"'{lifecycle}' is an application lifecycle command; a URL never runs it, "
                    f"so URL_INVOCABLE has no effect here - remove it"
                ))
                continue
            # The main command answers to 'top!', 'main' and '<NAME>.main', and a dialog
            # can name it as a handler by any of them.
            is_main = (not (isinstance(cid, str) and cid)) or cid in ("top!", "main") \
                or (isinstance(name, str) and cid == f"{name}.main")
            own_ids = [cid] if isinstance(cid, str) and cid else []
            if is_main:
                own_ids = ["top!", "main"] + ([f"{name}.main"] if isinstance(name, str) else [])
            handler = next((v for v in own_ids if v in dialog_handler_ids), None)
            if handler is not None:
                issues.append(ValidationIssue(
                    "error", where,
                    f"'{handler}' is a dialog event handler; a URL never runs it, "
                    f"so URL_INVOCABLE has no effect here - remove it"
                ))
        return issues

    # ── Pass A — root ─────────────────────────────────────────────────────────
    def _validate_root(self, root: dict, path: str) -> list[ValidationIssue]:
        issues: list[ValidationIssue] = []
        schema = self._loader.root_schema() or {}
        props = schema.get("properties", {})

        # VERSION — absent defaults to 2 (fine); present must equal 2 or the engine
        # loads nothing (OnMyCommand.cpp: `if(verNum != 2) return;`).
        if "VERSION" in root:
            v = root["VERSION"]
            if isinstance(v, bool) or not isinstance(v, int):
                issues.append(ValidationIssue("error", f"{path}.VERSION", "VERSION must be the integer 2"))
            elif v != 2:
                issues.append(ValidationIssue(
                    "error", f"{path}.VERSION",
                    f"VERSION is {v}; the engine loads nothing unless VERSION is 2"
                ))

        # COMMAND_LIST — required; absent or non-array means the engine loads nothing.
        cl = root.get("COMMAND_LIST")
        if cl is None:
            issues.append(ValidationIssue("error", f"{path}.COMMAND_LIST", "COMMAND_LIST is required"))
        elif not isinstance(cl, list):
            issues.append(ValidationIssue("error", f"{path}.COMMAND_LIST", "COMMAND_LIST must be an array"))
        elif len(cl) == 0:
            issues.append(ValidationIssue("warning", f"{path}.COMMAND_LIST", "COMMAND_LIST is empty — applet has no commands"))

        # unknown root keys
        allowed = set(props) | {"COMMAND_LIST", "VERSION"}
        for key in root:
            if key not in allowed:
                issues.append(ValidationIssue("warning", f"{path}.{key}", f"unexpected root key '{key}'"))
        return issues

    # ── Pass B — one command ──────────────────────────────────────────────────
    def _validate_command(self, cmd: dict, path: str) -> list[ValidationIssue]:
        issues: list[ValidationIssue] = []
        schema = self._loader.command_schema()
        if schema is None:
            return [ValidationIssue("error", path, "Command.json schema not found")]

        props = schema.get("properties", {})
        removed = schema.get("removedKeys", {})
        annotation_keys = set(schema.get("annotationKeys", _COMMAND_ANNOTATION_KEYS))

        # key recognition
        for key, value in cmd.items():
            if key in props:
                spec = props[key]
                if spec.get("deprecated"):
                    issues.append(self._key_deprecation(path, key, spec["deprecated"]))
                if "subschema" in spec:
                    issues += self._validate_value_then_subdict(key, value, spec, path)
                else:
                    issues += validate_value(key, value, spec, path)
            elif key in removed:
                issues.append(self._key_deprecation(path, key, {"removed": True, **removed[key]}))
            elif key in annotation_keys:
                pass  # human metadata; engine ignores
            else:
                issues.append(ValidationIssue("warning", f"{path}.{key}", f"unknown command key '{key}' — possible typo"))

        # required keys
        for key, spec in props.items():
            if spec.get("required") and key not in cmd:
                issues.append(ValidationIssue("error", f"{path}.{key}", f"required key '{key}' is missing"))

        # recommended keys (advisory only — never affects exit code)
        for key in schema.get("recommendedKeys", []):
            if key not in cmd:
                issues.append(ValidationIssue("info", f"{path}.{key}",
                                              f"recommended key '{key}' is missing"))

        # mutual exclusion at the command level
        issues += check_mutual_exclusion(cmd, schema.get("mutuallyExclusiveGroups", []), path)
        # conditional coherence rules (appliesWhen / requiredWhen)
        issues += self._check_conditionals(cmd, schema, path, dialog_name=None)
        issues += self._check_shell_escaping(cmd, path)
        return issues

    def _check_shell_escaping(self, cmd: dict, path: str) -> list[ValidationIssue]:
        """
        Warn when inline shell text takes outside data through an escaping mode that
        does not neutralize it: selected text or a file name holding $(...) would then
        run a command. AppleScript modes are left alone (the engine does not hand
        their text to a shell), and so are words the applet itself supplies.
        """
        mode = cmd.get("ESCAPE_SPECIAL_CHARS")
        if not isinstance(mode, str) or mode not in _NOT_SHELL_SAFE_ESCAPING:
            return []
        execution_mode = _effective_execution_mode(cmd)
        if execution_mode not in _SHELL_INLINE_MODES:
            return []
        command = cmd.get("COMMAND")
        if not isinstance(command, list):  # the engine ignores any other type
            return []
        words: list[str] = []
        for part in command:
            if not isinstance(part, str) or not _SPECIAL_WORD_RE.fullmatch(part):
                continue
            if part not in _OWN_VALUE_WORDS and part not in words:
                words.append(part)
        if not words:
            return []
        what, instead = _NOT_SHELL_SAFE_ESCAPING[mode]
        shown = ", ".join(words[:3]) + (" and others" if len(words) > 3 else "")
        # exe_system runs system(), which does not get the command's OMC_ variables.
        from_environment = ("" if execution_mode == "exe_system"
                            else ", or read the value from its OMC_ environment variable")
        return [ValidationIssue(
            "warning", f"{path}.ESCAPE_SPECIAL_CHARS",
            f"'{mode}' {what}, so {shown} in shell text can run commands held in the value "
            f"(for example $(...) in selected text or in a file name); use {instead}"
            f"{from_environment}")]

    # ── Pass C — sub-dict dispatch ────────────────────────────────────────────
    def _validate_value_then_subdict(self, key: str, value, spec: dict, path: str) -> list[ValidationIssue]:
        issues: list[ValidationIssue] = []
        # First confirm it's the right shape (dict / oneOf etc.).
        issues += validate_value(key, value, spec, path)
        if not isinstance(value, dict):
            return issues
        sub = self._loader.subdict_schema(spec["subschema"])
        if sub is None:
            return issues  # schema not authored yet → treat as open dict
        issues += self._validate_subdict(value, sub, f"{path}.{key}")
        return issues

    def _validate_subdict(self, obj: dict, schema: dict, path: str) -> list[ValidationIssue]:
        issues: list[ValidationIssue] = []
        props = schema.get("properties", {})
        removed = schema.get("removedKeys", {})
        annotation_keys = set(schema.get("annotationKeys", []))

        for key, value in obj.items():
            if key in props:
                spec = props[key]
                if spec.get("deprecated"):
                    issues.append(self._key_deprecation(path, key, spec["deprecated"]))
                if "subschema" in spec:
                    issues += self._validate_value_then_subdict(key, value, spec, path)
                else:
                    issues += validate_value(key, value, spec, path)
            elif key in removed:
                issues.append(self._key_deprecation(path, key, {"removed": True, **removed[key]}))
            elif key in annotation_keys:
                pass
            elif schema.get("open"):
                pass  # open dict (e.g. ENVIRONMENT_VARIABLES): arbitrary keys allowed
            else:
                issues.append(ValidationIssue("warning", f"{path}.{key}", f"unknown key '{key}' in {schema.get('name', 'object')}"))

        for key, spec in props.items():
            if spec.get("required") and key not in obj:
                issues.append(ValidationIssue("error", f"{path}.{key}", f"required key '{key}' is missing"))

        issues += check_mutual_exclusion(obj, schema.get("mutuallyExclusiveGroups", []), path)
        issues += self._check_conditionals(obj, schema, path, dialog_name=schema.get("name"))
        return issues

    # ── conditional rules ───────────────────────────────────────────────────────
    def _check_conditionals(self, obj: dict, schema: dict, path: str, dialog_name: str | None) -> list[ValidationIssue]:
        """
        appliesWhen:  if the key is present but its condition is false → the key has
                      no effect at runtime (warning, or info for minor cases).
        requiredWhen: if the condition is true but the key is absent → it should be set.
        """
        issues: list[ValidationIssue] = []
        for key, spec in schema.get("properties", {}).items():
            if not isinstance(spec, dict):
                continue
            aw = spec.get("appliesWhen")
            if aw and key in obj and not _eval_condition(aw, obj, dialog_name):
                sev = spec.get("appliesWhenSeverity", "warning")
                issues.append(ValidationIssue(sev, f"{path}.{key}",
                                              f"'{key}' has no effect unless {_humanize_condition(aw)}"))
            rw = spec.get("requiredWhen")
            if rw and key not in obj and _eval_condition(rw, obj, dialog_name):
                sev = spec.get("requiredWhenSeverity", "warning")
                issues.append(ValidationIssue(sev, f"{path}.{key}",
                                              f"'{key}' should be set when {_humanize_condition(rw)}"))
        return issues

    # ── helpers ───────────────────────────────────────────────────────────────
    def _key_deprecation(self, path: str, key: str, info: dict) -> ValidationIssue:
        replacement = info.get("replacement")
        note = info.get("note")
        if info.get("refused"):
            # still recognized by the engine, which refuses the command rather than ignoring the key
            msg = f"'{key}' is no longer supported"
        elif info.get("removed"):
            msg = f"'{key}' is removed and ignored by the engine"
        else:
            msg = f"'{key}' is deprecated"
        if replacement:
            msg += f"; use '{replacement}'"
        if note:
            msg += f" ({note})"
        return ValidationIssue("warning", f"{path}.{key}", msg)

    def _command_path(self, cmd, index: int) -> str:
        if isinstance(cmd, dict):
            cid = cmd.get("COMMAND_ID")
            if isinstance(cid, str) and cid:
                return f"COMMAND_LIST[{index}] (COMMAND_ID={cid})"
        return f"COMMAND_LIST[{index}]"
