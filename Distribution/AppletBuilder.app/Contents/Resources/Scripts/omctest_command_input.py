#!/usr/bin/env python3
"""Write what an applet's command file says about long texts, for omctest.

    omctest_command_input.py <App.app> <out-dir>

Two keys decide how a handler gets a text that is too long for the environment:

  STANDARD_INPUT_PIPE   of a command: what the engine writes to its standard input.
  VALUES_NOT_EXPORTED   of an ACTIONUI_WINDOW: ids of views whose values the window's
                        commands do not get as environment variables.

Written into <out-dir>, in a form omc_run reads with shell built-ins:

  pipes/<command-id, lower case>   one line per piece of the input, in order:
                                   "value <TAB> <variable>" for a special word such as
                                   __ACTIONUI_VIEW_100_VALUE__, whose value the harness
                                   has in OMC_ACTIONUI_VIEW_100_VALUE, and
                                   "text <TAB> <file>" for text written in the command.
  text/<n>                         those texts
  not_exported                     the ids, one per line

The harness does not know which window a handler is run for, and two windows may use one
id for different things. So an id is taken as not exported only when every window that
has it says so. A window has the ids of its own document and of the documents its
LoadableViews load by name.
"""

import json
import os
import plistlib
import re
import sys

# The documents are read by the same rules as for the undeclared-id check. No .pyc may be
# written beside the module: it would be a file in AppletBuilder that its signature lacks.
sys.dont_write_bytecode = True
from omctest_known_ids import element_is_here  # noqa: E402

# The engine replaces __NAME__ and exports the same value as OMC_NAME. These are the
# families it knows (CommandDescription.cpp); any other __WORD__ stays text. It takes a
# piece of the pipe as a word only when the whole piece is one, of 12 to 39 characters
# (GetSpecialWordID): "__OBJ_NAME__.txt" stays text.
SPECIAL_WORD = re.compile(
    r"__((?:ACTIONUI|APP|CURRENT_COMMAND|DLG|FRONT|MY|NIB_DLG|OBJ|OMC|PARENT|SAVE_AS|TRIGGER)"
    r"_[A-Z0-9_]+|INPUT_TEXT|PASSWORD)__")
SPECIAL_WORD_LENGTHS = range(len("__OBJ_TEXT__"), len("__DLG_CHOOSE_FOLDER_NAME_NO_EXTENSION__") + 1)

# Older words with the value of a newer one, which is the variable the harness sets.
WORD_ALIASES = {
    "INPUT_TEXT": "DLG_INPUT_TEXT",
    "SAVE_AS_PATH": "DLG_SAVE_AS_PATH",
    "SAVE_AS_PARENT_PATH": "DLG_SAVE_AS_PARENT_PATH",
    "SAVE_AS_FILE_NAME": "DLG_SAVE_AS_NAME",
}


def special_word_variable(piece):
    """The variable with the value of a piece that is a special word, or None."""
    if len(piece) not in SPECIAL_WORD_LENGTHS:
        return None
    match = SPECIAL_WORD.fullmatch(piece)
    if match is None or "__" in match.group(1):
        return None
    return "OMC_" + WORD_ALIASES.get(match.group(1), match.group(1))


def load_command_file(resources):
    """The command file as a dictionary. Command.json wins, as in the engine."""
    path = os.path.join(resources, "Command.json")
    if os.path.isfile(path):
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    path = os.path.join(resources, "Command.plist")
    if os.path.isfile(path):
        with open(path, "rb") as handle:
            return plistlib.load(handle)
    return {}


def load_documents(resources):
    """ActionUI documents by name: Base.lproj first, then other folders, then Resources."""
    folders = [os.path.join(resources, "Base.lproj")]
    for name in sorted(os.listdir(resources)):
        folder = os.path.join(resources, name)
        if name.endswith(".lproj") and folder not in folders:
            folders.append(folder)
    folders.append(resources)
    documents = {}
    for folder in folders:
        if not os.path.isdir(folder):
            continue
        for name in sorted(os.listdir(folder)):
            stem, extension = os.path.splitext(name)
            if extension != ".json" or stem == "Command" or stem in documents:
                continue
            try:
                with open(os.path.join(folder, name), encoding="utf-8") as handle:
                    documents[stem] = json.load(handle)
            except (OSError, ValueError):
                continue
    return documents


def ids_and_loaded_names(document):
    """The view ids of one document, and the names of the documents it loads."""
    ids = set()
    names = set()

    def walk(node):
        if isinstance(node, list):
            for value in node:
                walk(value)
            return
        if not isinstance(node, dict) or not element_is_here(node):
            return
        view_id = view_id_number(node.get("id"))
        if view_id is not None:
            ids.add(view_id)
        properties = node.get("properties")
        if node.get("type") == "LoadableView" and isinstance(properties, dict):
            name = properties.get("name")
            if isinstance(name, str):
                names.add(name[:-5] if name.endswith(".json") else name)
        for value in node.values():
            walk(value)

    walk(document)
    return ids, names


def ids_of_window(document_name, documents):
    """The ids a window has: of its document and of all it loads by name."""
    ids = set()
    seen = set()
    waiting = [document_name]
    while waiting:
        name = waiting.pop()
        if name in seen or name not in documents:
            continue
        seen.add(name)
        own_ids, loaded_names = ids_and_loaded_names(documents[name])
        ids |= own_ids
        waiting.extend(loaded_names)
    return ids


def view_id_number(value):
    """A view id as a number, or None: the engine takes a whole number or its text."""
    if isinstance(value, bool):
        return None
    if isinstance(value, float):
        value = int(value) if value.is_integer() else None
    if isinstance(value, str):
        # isdigit() alone takes "2" in superscript, on which int() raises
        value = int(value) if value.isascii() and value.isdigit() else None
    return value if isinstance(value, int) and value > 0 else None


def ids_not_exported(commands, documents):
    windows = []
    for command in commands:
        window = command.get("ACTIONUI_WINDOW")
        if not isinstance(window, dict):
            continue
        listed = window.get("VALUES_NOT_EXPORTED")
        listed = listed if isinstance(listed, list) else []
        listed = {view_id_number(value) for value in listed} - {None}
        windows.append((listed, ids_of_window(window.get("JSON_NAME"), documents)))
    hidden = set()
    for listed, _ in windows:
        hidden |= listed
    return sorted(view_id for view_id in hidden
                  if all(view_id in listed for listed, ids in windows if view_id in ids))


def command_id(command):
    """What omc_run takes: the COMMAND_ID, or <NAME>.main for the main command."""
    identifier = command.get("COMMAND_ID")
    if isinstance(identifier, str) and identifier not in ("", "main", "top!"):
        return identifier
    name = command.get("NAME")
    if isinstance(name, list):
        name = "".join(part for part in name if isinstance(part, str))
    return "%s.main" % name if isinstance(name, str) else None


def write_pipes(commands, out_dir):
    pipes_dir = os.path.join(out_dir, "pipes")
    text_dir = os.path.join(out_dir, "text")
    text_count = 0
    for command in commands:
        fragments = command.get("STANDARD_INPUT_PIPE")
        identifier = command_id(command)
        if not isinstance(fragments, list) or not fragments or not identifier:
            continue
        if "/" in identifier:
            print("omctest: the command id %r cannot name a script; its "
                  "STANDARD_INPUT_PIPE is not simulated" % identifier, file=sys.stderr)
            continue
        lines = []
        for fragment in fragments:
            if not isinstance(fragment, str) or not fragment:
                continue
            variable = special_word_variable(fragment)
            if variable is not None:
                lines.append("value\t%s\n" % variable)
                continue
            os.makedirs(text_dir, exist_ok=True)
            text_count += 1
            text_path = os.path.join(text_dir, str(text_count))
            with open(text_path, "w", encoding="utf-8", newline="") as handle:
                handle.write(fragment)
            lines.append("text\t%s\n" % text_path)
        os.makedirs(pipes_dir, exist_ok=True)
        with open(os.path.join(pipes_dir, identifier.lower()), "w", encoding="utf-8") as handle:
            handle.writelines(lines)


def main():
    if len(sys.argv) != 3:
        print("usage: omctest_command_input.py <App.app> <out-dir>", file=sys.stderr)
        sys.exit(2)
    resources = os.path.join(sys.argv[1], "Contents", "Resources")
    out_dir = sys.argv[2]
    command_file = load_command_file(resources)
    commands = command_file.get("COMMAND_LIST") if isinstance(command_file, dict) else None
    commands = [item for item in commands or [] if isinstance(item, dict)]
    os.makedirs(out_dir, exist_ok=True)
    write_pipes(commands, out_dir)
    with open(os.path.join(out_dir, "not_exported"), "w", encoding="utf-8") as handle:
        for view_id in ids_not_exported(commands, load_documents(resources)):
            handle.write("%d\n" % view_id)


if __name__ == "__main__":
    main()
