#!/usr/bin/env python3
"""
Test harness for the Command.plist verifier.

The verifier itself lives (canonically) in the AppletBuilder bundle at
  Distribution/AppletBuilder.app/Contents/Library/command_verifier/
This harness invokes that copy so tests track exactly what ships.

Run:  python3 Tools/command_verifier_tests/run_tests.py
Exit: 0 = all passed, 1 = one or more failures.
"""
from __future__ import annotations

import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
VERIFIER = REPO / "Distribution" / "AppletBuilder.app" / "Contents" / "Library" / "command_verifier" / "validate_command_plist.py"
FIXTURES = Path(__file__).resolve().parent / "fixtures"
PY = sys.executable

_passed = 0
_failed = 0


def run(target: str) -> tuple[int, str]:
    # -B: no __pycache__ inside the signed AppletBuilder bundle
    p = subprocess.run([PY, "-B", str(VERIFIER), target], capture_output=True, text=True)
    return p.returncode, p.stdout + p.stderr


def check(name: str, cond: bool, detail: str = "") -> None:
    global _passed, _failed
    if cond:
        _passed += 1
        print(f"  ok   {name}")
    else:
        _failed += 1
        print(f"  FAIL {name}{(' — ' + detail) if detail else ''}")


# ── Layer 1: flat fixtures, exit-code contract ────────────────────────────────
def test_flat_fixtures() -> None:
    print("Layer 1 fixtures:")
    rc, _ = run(str(FIXTURES / "valid_basic.plist"))
    check("valid_basic → exit 0", rc == 0, f"got {rc}")
    # CF/plutil accept a plist DOCTYPE with no SYSTEM id; expat doesn't. The loader
    # must parse it leniently (Sips.app regression), not call the file invalid.
    rc, out = run(str(FIXTURES / "valid_doctype_no_system.plist"))
    check("SYSTEM-less DOCTYPE → exit 0", rc == 0, f"got {rc}: {out.strip()}")
    rc, out = run(str(FIXTURES / "bad_basic.plist"))
    check("bad_basic → exit 1 (errors)", rc == 1, f"got {rc}")
    check("bad_basic reports VERSION error", "VERSION is 3" in out)
    check("bad_basic reports deprecated alias", "exe_popen" in out and "deprecated" in out)
    check("bad_basic reports mutual exclusion", "mutually exclusive" in out)
    rc, out = run(str(FIXTURES / "bad_conditionals.plist"))
    check("bad_conditionals → exit 2 (warnings only)", rc == 2, f"got {rc}")
    check("bad_conditionals: appliesWhen fires", "has no effect" in out)
    check("bad_conditionals: requiredWhen fires", "should be set when" in out)
    check("bad_conditionals: range fires", "outside the expected range" in out)
    check("bad_conditionals: hexColor fires", "not a 6-digit hex" in out)
    check("bad_conditionals: WINDOW_ALPHA removed in 5.6", "'WINDOW_ALPHA' is removed and ignored" in out)
    check("bad_conditionals: CUSTOM_* removed in 5.6", "'CUSTOM_TEXTBOX_WIDTH' is removed and ignored" in out)


# ── Layer 2: synthesized bundles ──────────────────────────────────────────────
_VALID_BUNDLE = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>myapp.run</string>
      <key>EXECUTION_MODE</key><string>exe_script_file</string>
    </dict>
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""

# A dialog-only command: EXECUTION_MODE=exe_shell_script with no COMMAND, presenting an
# ACTIONUI_WINDOW whose JSON resolves. This is the common "no executable body" pattern
# (the dialog's subcommands do the work) and must produce NO error/warning. Regression
# test for the AIChat.app false positive.
_DIALOG_BUNDLE = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>myapp.new</string>
      <key>EXECUTION_MODE</key><string>exe_shell_script</string>
      <key>ACTIONUI_WINDOW</key><dict>
        <key>JSON_NAME</key><string>MyWindow</string>
      </dict>
    </dict>
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""

# A NIB_DIALOG command, as applets made before 6.0 have: the engine refuses it at run
# time, so the verifier warns (the build goes on) rather than erroring, and no longer
# looks for the nib named by NIB_NAME (which here does not exist).
_NIB_BUNDLE = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>myapp.legacy</string>
      <key>EXECUTION_MODE</key><string>exe_shell_script</string>
      <key>NIB_DIALOG</key><dict>
        <key>NIB_NAME</key><string>Gone</string>
      </dict>
    </dict>
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""

# A script-file command with no script and no dialog/chain: a click on it does nothing.
# Reported as a warning, so the build goes on and the author is told.
_NOOP_BUNDLE = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>myapp.missing</string>
      <key>EXECUTION_MODE</key><string>exe_script_file</string>
    </dict>
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""

_BROKEN_BUNDLE = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>myapp.dialog</string>
      <key>ACTIONUI_WINDOW</key><dict>
        <key>JSON_NAME</key><string>NoSuchWindow</string>
        <key>END_OK_SUBCOMMAND_ID</key><string>does.not.exist</string>
      </dict>
    </dict>
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""


# A subcommand that chains to the no-COMMAND_ID main command by its conventional
# implicit id "<NAME>.main" (here MyApp.main). The engine's FindCommandIndex maps
# <NAME>.main / main / top! to the main command, so this reference must resolve.
# Regression test: it used to be flagged as unresolved because the main command was
# only recorded under the legacy 'top!' id and <NAME>.main scripts aren't synthesized.
_MAIN_REF_BUNDLE = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>EXECUTION_MODE</key><string>exe_script_file</string>
      <key>ACTIONUI_WINDOW</key><dict>
        <key>JSON_NAME</key><string>MyWindow</string>
      </dict>
    </dict>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>myapp.open</string>
      <key>EXECUTION_MODE</key><string>exe_script_file</string>
      <key>NEXT_COMMAND_ID</key><string>MyApp.main</string>
    </dict>
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""


# The main command identified the explicit way — COMMAND_ID="<NAME>.main" — must behave
# exactly like a no-COMMAND_ID main command (backward compat both ways). A subcommand
# chaining to it via the legacy "top!" must still resolve, and the explicit-id main must
# not be flagged as a duplicate or a no-op.
_EXPLICIT_MAIN_BUNDLE = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>MyApp.main</string>
      <key>EXECUTION_MODE</key><string>exe_script_file</string>
      <key>ACTIONUI_WINDOW</key><dict>
        <key>JSON_NAME</key><string>MyWindow</string>
      </dict>
    </dict>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>myapp.open</string>
      <key>EXECUTION_MODE</key><string>exe_script_file</string>
      <key>NEXT_COMMAND_ID</key><string>top!</string>
    </dict>
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""


# actionID cross-check. The main command presents MyWindow; myapp.save is declared;
# myapp.synth has no COMMAND_LIST entry but a script the engine would synthesize into
# a command. Everything a UI document may legitimately target is present here, so any
# warning this bundle produces must come from the two deliberate typos below.
_ACTIONID_BUNDLE = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>EXECUTION_MODE</key><string>exe_script_file</string>
      <key>ACTIONUI_WINDOW</key><dict>
        <key>JSON_NAME</key><string>MyWindow</string>
      </dict>
    </dict>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>myapp.save</string>
      <key>EXECUTION_MODE</key><string>exe_script_file</string>
    </dict>
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""

# A window document exercising each way an actionID may legitimately resolve, plus one
# typo. The handler keys are deliberately non-canonical (onDrop/valueChange/viewDidLoad)
# - the checker matches any key whose name ends in "ActionID", not a fixed list.
_ACTIONID_WINDOW_JSON = """{
  "type": "VStack",
  "children": [
    { "type": "Button", "properties": { "title": "Save", "actionID": "myapp.save" } },
    { "type": "Button", "properties": { "title": "Close", "actionID": "omc.dialog.cancel" } },
    { "type": "List", "properties": { "onDropActionID": "myapp.synth" } },
    { "type": "TextField", "properties": { "valueChangeActionID": "myapp.tpyo" } },
    { "type": "LoadableView", "properties": { "viewDidLoadActionID": "MyApp.main" } }
  ]
}
"""

# MainMenu.json is loaded by the app lifecycle - no command references it - and its root
# is a JSON array. Both facts have to be handled or its wiring goes unchecked. The same
# bad id twice must collapse into one finding that says so.
_ACTIONID_MENU_JSON = """[
  {
    "type": "CommandGroup",
    "children": [
      { "type": "Button", "properties": { "title": "Open", "actionID": "myapp.gone" } },
      { "type": "Button", "properties": { "title": "Open Again", "actionID": "myapp.gone" } }
    ]
  }
]
"""

# A fragment template: a handler substitutes the __TOKENS__ before loading it, so as
# stored it is not JSON at all. It must be skipped without a peep.
_ACTIONID_TEMPLATE_JSON = """{
  "type": "Button",
  "id": __ID_BUTTON__,
  "properties": { "title": "__LABEL__", "actionID": "myapp.never.declared" }
}
"""

# Foundation's JSONSerialization - what the engine parses with - accepts trailing
# commas, so this document loads and renders fine and its wiring must be checked.
# The help string carries a ", }" of its own: the repair tracks string state, so it
# must not be mistaken for a trailing comma.
_ACTIONID_TRAILING_COMMA_JSON = """{
  "type": "VStack",
  "children": [
    { "type": "Button", "properties": { "help": "prints a, } brace", "actionID": "myapp.save", } },
    { "type": "Button", "properties": { "actionID": "myapp.comma.gone", } },
  ],
}
"""

# Case is load-bearing: every engine lookup on this path is case-sensitive, and a
# synthesized COMMAND_ID keeps its script's filesystem case on purpose. 'MyApp.Save'
# against a declared 'myapp.save' is a dead button that reads as correct.
_ACTIONID_CASE_JSON = """{
  "type": "Button",
  "properties": { "title": "Save", "actionID": "MyApp.Save" }
}
"""

# Keys that merely END in a lowercase "actionid" are data, not wiring. Real ActionUI
# handler keys are exactly "actionID" or end in "ActionID" with the capital A.
_ACTIONID_LOOKALIKE_JSON = """{
  "type": "Table",
  "properties": { "transactionID": "not.a.command", "interactionID": "also.not.a.command" }
}
"""

# Documents the engine cannot load as UI for THIS bundle: an example in a docs
# subtree, and a whole nested applet template with its own command list. Both carry
# dangling ids that belong to someone else, and neither may be reported.
_ACTIONID_OUT_OF_SCOPE_JSON = """{
  "type": "Button",
  "properties": { "actionID": "example.only.not.mine" }
}
"""

# COMMAND_ID 'myapp.main' under NAME 'MyApp' only LOOKS like the main command's
# implicit id. The engine normalizes to the 'top!' sentinel on an exact match alone
# (CFStringCompare(id,"main",0) / CFEqual against "<NAME>.main"), so this command
# keeps its literal id: 'myapp.main' dispatches it, while 'MyApp.main', 'main' and
# 'top!' reach nothing at all. Getting this backwards calls a working control dead
# and waves three dead ones through.
_NEAR_MISS_MAIN_BUNDLE = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>myapp.main</string>
      <key>EXECUTION_MODE</key><string>exe_script_file</string>
      <key>ACTIONUI_WINDOW</key><dict>
        <key>JSON_NAME</key><string>Near</string>
      </dict>
    </dict>
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""

_NEAR_MISS_WINDOW_JSON = """{
  "type": "VStack",
  "children": [
    { "type": "Button", "properties": { "title": "Works", "actionID": "myapp.main" } },
    { "type": "Button", "properties": { "title": "Dead", "actionID": "MyApp.main" } },
    { "type": "Button", "properties": { "title": "Dead too", "actionID": "top!" } }
  ]
}
"""

# Degenerate but engine-faithful: a NAME that is present and EMPTY still forms an
# implicit main id, '.main', so this IS the main command and answers to 'top!'. A
# missing NAME would form no implicit id at all.
_EMPTY_NAME_MAIN_BUNDLE = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string></string>
      <key>COMMAND_ID</key><string>.main</string>
      <key>EXECUTION_MODE</key><string>exe_script_file</string>
      <key>ACTIONUI_WINDOW</key><dict>
        <key>JSON_NAME</key><string>Empty</string>
      </dict>
    </dict>
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""

_EMPTY_NAME_WINDOW_JSON = """{
  "type": "Button",
  "properties": { "title": "Go", "actionID": "top!" }
}
"""

# A command file that happens to carry a key ending in ActionID. It is validated by
# Layer 1, never scanned as a UI document.
_ACTIONID_COMMAND_JSON = """{
  "COMMAND_LIST": [
    { "NAME": "MyApp", "COMMAND_ID": "myapp.save", "EXECUTION_MODE": "exe_script_file",
      "onDropActionID": "not.a.ui.document" }
  ],
  "VERSION": 2
}
"""


def _make_bundle(root: Path, plist: str, scripts: list[str],
                 resources: dict[str, str] | None = None) -> Path:
    res = root / "Contents" / "Resources"
    (res / "Scripts").mkdir(parents=True, exist_ok=True)
    (res / "Command.plist").write_text(plist, encoding="utf-8")
    for s in scripts:
        (res / "Scripts" / s).write_text("#!/bin/bash\necho hi\n", encoding="utf-8")
    for rel, content in (resources or {}).items():
        path = res / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
    return root


def test_layer2() -> None:
    print("Layer 2 bundle cross-references:")
    with tempfile.TemporaryDirectory() as d:
        valid = _make_bundle(Path(d) / "Valid.app", _VALID_BUNDLE, ["myapp.run.sh"])
        rc, out = run(str(valid))
        check("valid bundle → exit 0", rc == 0, out.strip())

        # Dialog-only command with no COMMAND must not be flagged (AIChat.app regression).
        dialog = _make_bundle(Path(d) / "Dialog.app", _DIALOG_BUNDLE, [],
                              {"MyWindow.json": "{}\n"})
        rc, out = run(str(dialog))
        check("dialog-only no-COMMAND → exit 0", rc == 0, f"got {rc}: {out.strip()}")
        check("dialog-only: no error/warning emitted",
              "[ERROR]" not in out and "[WARNING]" not in out, out.strip())

        # NIB_DIALOG (removed in 6.0): a warning naming the replacement, no error.
        legacy = _make_bundle(Path(d) / "Legacy.app", _NIB_BUNDLE, [])
        rc, out = run(str(legacy))
        check("NIB_DIALOG → exit 2 (warnings, no errors)", rc == 2, f"got {rc}: {out.strip()}")
        check("NIB_DIALOG: said to be no longer supported, with its replacement",
              "'NIB_DIALOG' is no longer supported; use 'ACTIONUI_WINDOW'" in out, out.strip())
        check("NIB_DIALOG: its missing nib is not looked for", "NIB_NAME" not in out, out.strip())

        # No script, no dialog/chain: a warning, so exit 2 and no error.
        noop = _make_bundle(Path(d) / "Noop.app", _NOOP_BUNDLE, [])
        rc, out = run(str(noop))
        check("command without a script -> exit 2 (warning)", rc == 2, f"got {rc}: {out.strip()}")
        check("command without a script: warning, not error",
              "[WARNING]" in out and "[ERROR]" not in out, out.strip())
        check("command without a script: names it", "no script named 'myapp.missing.*'" in out)
        check("command without a script: no name to suggest", "There is a script named" not in out, out.strip())

        # NEXT_COMMAND_ID referencing the main command by its implicit "<NAME>.main"
        # id must resolve (regression: previously flagged as unresolved).
        mainref = _make_bundle(Path(d) / "MainRef.app", _MAIN_REF_BUNDLE,
                               ["MyApp.main.sh", "myapp.open.sh"],
                               {"MyWindow.json": "{}\n"})
        rc, out = run(str(mainref))
        check("<NAME>.main reference → exit 0", rc == 0, f"got {rc}: {out.strip()}")
        check("<NAME>.main resolves (no dangling error)",
              "'MyApp.main' does not resolve" not in out, out.strip())

        # Explicit COMMAND_ID="<NAME>.main" main command behaves like a no-id main:
        # a legacy "top!" reference resolves, and it is not flagged duplicate/no-op.
        explicit = _make_bundle(Path(d) / "ExplicitMain.app", _EXPLICIT_MAIN_BUNDLE,
                                ["MyApp.main.sh", "myapp.open.sh"],
                                {"MyWindow.json": "{}\n"})
        rc, out = run(str(explicit))
        check("explicit <NAME>.main main → exit 0", rc == 0, f"got {rc}: {out.strip()}")
        check("explicit main: legacy top! reference resolves",
              "'top!' does not resolve" not in out, out.strip())
        check("explicit main: no error/warning",
              "[ERROR]" not in out and "[WARNING]" not in out, out.strip())

        broken = _make_bundle(Path(d) / "Broken.app", _BROKEN_BUNDLE, [])
        rc, out = run(str(broken))
        check("broken bundle → exit 1", rc == 1, f"got {rc}")
        check("missing JSON detected", "no JSON resource named 'NoSuchWindow.json'" in out)
        check("dangling subcommand detected", "does not resolve to any command" in out)


def _missing_script_plist(name: str, command_id: str, extra: str = "", more: str = "") -> str:
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>{name}</string>
      <key>COMMAND_ID</key><string>{command_id}</string>
      <key>EXECUTION_MODE</key><string>exe_script_file</string>
      {extra}
    </dict>
    {more}
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""


def test_missing_scripts() -> None:
    print("Commands whose script is missing:")
    hint = "There is a script named 'Resizer.resize'"
    chooser = "<key>CHOOSE_FILE_DIALOG</key><dict><key>MESSAGE</key><string>Pick</string></dict>"
    longer_declared = ("<dict><key>NAME</key><string>Resizer</string><key>COMMAND_ID</key>"
                       "<string>Resizer.resize</string><key>EXECUTION_MODE</key><string>exe_script_file</string></dict>")
    with tempfile.TemporaryDirectory() as d:
        def verify(bundle: str, plist: str, *scripts: str) -> tuple[int, str]:
            return run(str(_make_bundle(Path(d) / f"{bundle}.app", plist, list(scripts))))

        rc, out = verify("Short", _missing_script_plist("Resizer", "resize"), "Resizer.resize.sh")
        check("a shortened COMMAND_ID is a warning", rc == 2 and "[WARNING]" in out, f"got {rc}: {out.strip()}")
        check("the full name is suggested", hint in out, out.strip())

        rc, out = verify("Full", _missing_script_plist("Resizer", "Resizer.resize"), "Resizer.resize.sh")
        check("the full COMMAND_ID is clean", rc == 0 and "no script named" not in out, f"got {rc}: {out.strip()}")

        rc, out = verify("ShortChooser", _missing_script_plist("Resizer", "resize", chooser), "Resizer.resize.sh")
        check("a shortened COMMAND_ID with a file chooser is a warning too", rc == 2 and hint in out, f"got {rc}: {out.strip()}")

        rc, out = verify("Chooser", _missing_script_plist("Resizer", "pick", chooser), "Resizer.resize.sh")
        check("a file chooser with no such script is not reported", rc == 0 and "no script named" not in out, f"got {rc}: {out.strip()}")

        rc, out = verify("Partial", _missing_script_plist("Resizer", "size"), "Resizer.resize.sh")
        check("only whole name parts are suggested", rc == 2 and "There is a script" not in out, f"got {rc}: {out.strip()}")

        rc, out = verify("Declared", _missing_script_plist("Resizer", "resize", "", longer_declared), "Resizer.resize.sh")
        check("a script that another command has is not suggested", rc == 2 and "There is a script" not in out, f"got {rc}: {out.strip()}")

        rc, out = verify("Disabled", _missing_script_plist("Resizer", "resize", "<key>DISABLED</key><true/>"), "Resizer.resize.sh")
        check("a disabled command is info only", rc == 0 and "[INFO]" in out and hint in out, f"got {rc}: {out.strip()}")

        rc, out = verify("Main", _missing_script_plist("Resizer", "Resizer.main"), "Resizer.resize.sh")
        check("a main command without a script is info only", rc == 0 and "no script named 'Resizer.main.*'" in out, f"got {rc}: {out.strip()}")

        rc, out = verify("BareMain", _missing_script_plist("Resizer", "main"), "Resizer.main.sh")
        check("COMMAND_ID main finds <NAME>.main", rc == 0 and "no script named" not in out, f"got {rc}: {out.strip()}")

        rc, out = verify("LibTail", _missing_script_plist("Resizer", "util", chooser), "lib.util.sh", "lib_x.util.sh")
        check("a library script is not suggested", rc == 0 and "no script named" not in out, f"got {rc}: {out.strip()}")

        external = "<key>EXTERNAL_BUNDLE_PATH</key><string>~/Library/Other.omc</string>"
        rc, out = verify("External", _missing_script_plist("Resizer", "resize", external), "Resizer.resize.sh")
        check("a command with an external bundle is not reported", rc == 0 and "no script named" not in out, f"got {rc}: {out.strip()}")


def test_action_ids() -> None:
    print("Layer 2 ActionUI actionID cross-references:")
    with tempfile.TemporaryDirectory() as d:
        docs = {
            "Base.lproj/MyWindow.json": _ACTIONID_WINDOW_JSON,
            "Base.lproj/MainMenu.json": _ACTIONID_MENU_JSON,
            "card.template.json": _ACTIONID_TEMPLATE_JSON,
            "Base.lproj/Trailing.json": _ACTIONID_TRAILING_COMMA_JSON,
            "Base.lproj/Case.json": _ACTIONID_CASE_JSON,
            "Base.lproj/Lookalike.json": _ACTIONID_LOOKALIKE_JSON,
            "Documentation/Elements/Sample.json": _ACTIONID_OUT_OF_SCOPE_JSON,
            "Templates/Demo.applet/Contents/Resources/Base.lproj/Window.json": _ACTIONID_OUT_OF_SCOPE_JSON,
            # 4000-deep nesting: the walk must not blow the interpreter's stack and
            # take the whole verifier run down with it. This only exercises the walk
            # on a Python whose C json scanner gets this deep (3.12+, and the runtime
            # AppletBuilder embeds is 3.14) - on an older one the parse itself fails
            # first and the document is skipped, which passes for the wrong reason.
            "Base.lproj/Deep.json": "[" * 4000 + "]" * 4000,
        }
        app = _make_bundle(Path(d) / "Actions.app", _ACTIONID_BUNDLE,
                           ["MyApp.main.sh", "myapp.save.sh", "myapp.synth.sh"], docs)
        rc, out = run(str(app))

        check("typo'd actionID -> exit 2 (warnings, no errors)", rc == 2, f"got {rc}: {out.strip()}")
        check("typo'd valueChangeActionID reported",
              "valueChangeActionID 'myapp.tpyo' does not resolve" in out, out.strip())
        check("finding is a warning, never an error",
              "[ERROR]" not in out, out.strip())
        check("finding is labeled by document path",
              "Base.lproj/MyWindow.json:" in out, out.strip())

        # Everything a UI document may legitimately target must stay silent.
        check("declared COMMAND_ID resolves", "actionID 'myapp.save'" not in out, out.strip())
        check("synthesizable script resolves (no COMMAND_LIST entry)",
              "'myapp.synth'" not in out, out.strip())
        check("implicit <NAME>.main resolves", "'MyApp.main'" not in out, out.strip())
        check("engine-reserved omc.dialog.* id resolves",
              "omc.dialog.cancel" not in out, out.strip())

        # MainMenu.json: array root, referenced by no command, still checked - and not
        # complained about for being unreferenced.
        check("array-root MainMenu.json is scanned",
              "actionID 'myapp.gone' does not resolve" in out, out.strip())
        check("repeated bad id collapses into one counted finding",
              out.count("'myapp.gone'") == 1 and "(2 occurrences)" in out, out.strip())
        check("unreferenced document draws exactly one finding, about its wiring",
              len([ln for ln in out.splitlines() if "MainMenu.json" in ln]) == 1, out.strip())

        # Unparsable fragment template: skipped silently, not reported as broken.
        check("placeholder template skipped silently",
              "card.template.json" not in out, out.strip())

        # Trailing commas: Foundation loads such a document, so it must be scanned.
        check("trailing-comma document is scanned",
              "actionID 'myapp.comma.gone' does not resolve" in out, out.strip())
        check("a ', }' inside a string is not mistaken for a trailing comma",
              "actionID 'myapp.save'" not in out, out.strip())

        # Case mismatch: resolvable only when folded, therefore dead at runtime.
        check("case-mismatched actionID reported distinctly",
              "actionID 'MyApp.Save' matches 'myapp.save' only case-insensitively" in out,
              out.strip())

        # Keys that only look like handler keys are data.
        check("transactionID / interactionID are not treated as wiring",
              "not.a.command" not in out, out.strip())

        # Documents the engine cannot load as UI for this bundle.
        check("docs-subtree example not scanned",
              "Documentation/Elements" not in out, out.strip())
        check("nested applet template not scanned",
              "Templates/" not in out and "example.only.not.mine" not in out, out.strip())

        # Deep nesting must not crash the verifier (exit 2 = warnings, not a traceback).
        check("deeply nested document does not crash the run",
              "RecursionError" not in out and "Traceback" not in out, out.strip())

        # Fix the two typos and the same bundle must come back clean.
        clean_docs = dict(docs)
        clean_docs["Base.lproj/MyWindow.json"] = _ACTIONID_WINDOW_JSON.replace("myapp.tpyo", "myapp.save")
        clean_docs["Base.lproj/MainMenu.json"] = _ACTIONID_MENU_JSON.replace("myapp.gone", "myapp.synth")
        clean_docs["Base.lproj/Case.json"] = _ACTIONID_CASE_JSON.replace("MyApp.Save", "myapp.save")
        clean_docs["Base.lproj/Trailing.json"] = _ACTIONID_TRAILING_COMMA_JSON.replace("myapp.comma.gone", "myapp.save")
        good = _make_bundle(Path(d) / "Clean.app", _ACTIONID_BUNDLE,
                            ["MyApp.main.sh", "myapp.save.sh", "myapp.synth.sh"], clean_docs)
        rc, out = run(str(good))
        check("all actionIDs resolving -> exit 0", rc == 0, f"got {rc}: {out.strip()}")

        # A COMMAND_ID that only looks like the implicit main id is not the main
        # command: its literal spelling works, the three main aliases do not.
        near = _make_bundle(Path(d) / "NearMiss.app", _NEAR_MISS_MAIN_BUNDLE,
                            ["myapp.main.sh"], {"Base.lproj/Near.json": _NEAR_MISS_WINDOW_JSON})
        rc, out = run(str(near))
        check("near-miss main: its literal COMMAND_ID resolves",
              "actionID 'myapp.main'" not in out, out.strip())
        check("near-miss main: '<NAME>.main' is reported as case-only match",
              "actionID 'MyApp.main' matches 'myapp.main' only case-insensitively" in out,
              out.strip())
        check("near-miss main: 'top!' resolves to nothing",
              "actionID 'top!' does not resolve" in out, out.strip())

        # An empty NAME still forms the implicit '.main' id, so that command IS main
        # and 'top!' reaches it. (A missing NAME would not.)
        empty = _make_bundle(Path(d) / "EmptyName.app", _EMPTY_NAME_MAIN_BUNDLE,
                             [".main.sh"], {"Base.lproj/Empty.json": _EMPTY_NAME_WINDOW_JSON})
        rc, out = run(str(empty))
        check("empty NAME still forms the implicit main id",
              "actionID 'top!'" not in out, out.strip())

        # The command file is JSON too. It is Layer 1's business, never scanned as a
        # UI document, even when it carries a key ending in ActionID.
        cmdjson = _make_bundle(Path(d) / "CommandJson.app", "", ["myapp.save.sh"],
                               {"Command.json": _ACTIONID_COMMAND_JSON})
        (cmdjson / "Contents" / "Resources" / "Command.plist").unlink()
        rc, out = run(str(cmdjson))
        check("Command.json is not scanned as a UI document",
              "not.a.ui.document" not in out, out.strip())


# -- URL_INVOCABLE and the applet's URL scheme --
def _url_bundle_plist(commands: str) -> str:
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>EXECUTION_MODE</key><string>exe_script_file</string>
    </dict>
{commands}
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""


def _url_command(command_id: str, extra: str = "<key>URL_INVOCABLE</key><true/>") -> str:
    return f"""    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>{command_id}</string>
      <key>EXECUTION_MODE</key><string>exe_script_file</string>
      {extra}
    </dict>"""


_INFO_WITH_SCHEME = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleURLTypes</key><array>
    <dict><key>CFBundleURLSchemes</key><array><string>myapp</string></array></dict>
  </array>
</dict></plist>
"""

_INFO_WITHOUT_SCHEME = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>MyApp</string>
</dict></plist>
"""


def test_url_invocable() -> None:
    print("URL_INVOCABLE and the URL scheme:")
    with tempfile.TemporaryDirectory() as d:
        scheme = {"../Info.plist": _INFO_WITH_SCHEME}
        no_scheme = {"../Info.plist": _INFO_WITHOUT_SCHEME}

        # An opted-in command in an applet with a scheme: nothing to say.
        good = _make_bundle(Path(d) / "Good.app", _url_bundle_plist(_url_command("myapp.open")),
                            ["MyApp.main.sh", "myapp.open.sh"], scheme)
        rc, out = run(str(good))
        check("URL_INVOCABLE with a scheme -> exit 0", rc == 0, f"got {rc}: {out.strip()}")
        check("URL_INVOCABLE with a scheme: no notes at all",
              "[ERROR]" not in out and "[WARNING]" not in out and "[INFO]" not in out, out.strip())

        # A wrong type is caught by the schema.
        typed = _make_bundle(Path(d) / "Typed.app",
                             _url_bundle_plist(_url_command("myapp.open", "<key>URL_INVOCABLE</key><string>yes</string>")),
                             ["MyApp.main.sh", "myapp.open.sh"], scheme)
        rc, out = run(str(typed))
        check("URL_INVOCABLE must be a boolean", rc == 1 and "URL_INVOCABLE" in out, f"got {rc}: {out.strip()}")

        # The engine refuses lifecycle commands whatever the key says.
        for lifecycle_id in ("app.will.launch", "app.did.launch", "app.did.activate",
                             "app.did.deactivate", "app.will.terminate"):
            b = _make_bundle(Path(d) / f"Life-{lifecycle_id}.app", _url_bundle_plist(_url_command(lifecycle_id)),
                             ["MyApp.main.sh", f"{lifecycle_id}.sh"], scheme)
            rc, out = run(str(b))
            check(f"URL_INVOCABLE on {lifecycle_id} -> error",
                  rc == 1 and "application lifecycle command" in out, f"got {rc}: {out.strip()}")

        # A command NAMEd like a lifecycle id is one too: the lifecycle dispatch finds by id or NAME.
        named = """    <dict>
      <key>NAME</key><string>app.will.terminate</string>
      <key>COMMAND_ID</key><string>myapp.cleanup</string>
      <key>EXECUTION_MODE</key><string>exe_script_file</string>
      <key>URL_INVOCABLE</key><true/>
    </dict>"""
        b = _make_bundle(Path(d) / "LifeByName.app", _url_bundle_plist(named),
                         ["MyApp.main.sh", "myapp.cleanup.sh"], scheme)
        rc, out = run(str(b))
        check("URL_INVOCABLE on a command NAMEd app.will.terminate -> error",
              rc == 1 and "'app.will.terminate' is an application lifecycle command" in out, f"got {rc}: {out.strip()}")

        # ... and dialog event handlers, wherever in the list the dialog is declared.
        dialog_owner = """    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>myapp.dialog</string>
      <key>ACTIONUI_WINDOW</key><dict>
        <key>JSON_NAME</key><string>MyWindow</string>
        <key>INIT_SUBCOMMAND_ID</key><string>myapp.dialog.init</string>
        <key>END_OK_SUBCOMMAND_ID</key><string>myapp.dialog.ok</string>
      </dict>
    </dict>"""
        handler = _make_bundle(Path(d) / "Handler.app",
                               _url_bundle_plist(_url_command("myapp.dialog.ok") + "\n" + dialog_owner),
                               ["MyApp.main.sh", "myapp.dialog.init.sh", "myapp.dialog.ok.sh"],
                               {"MyWindow.json": "{}\n", **scheme})
        rc, out = run(str(handler))
        check("URL_INVOCABLE on a dialog event handler -> error",
              rc == 1 and "'myapp.dialog.ok' is a dialog event handler" in out, f"got {rc}: {out.strip()}")
        check("the dialog's other handler is not blamed", "'myapp.dialog.init' is a dialog" not in out, out.strip())

        predefined = _make_bundle(Path(d) / "Predefined.app",
                                  _url_bundle_plist(_url_command("omc.dialog.initialize")),
                                  ["MyApp.main.sh", "omc.dialog.initialize.sh"], scheme)
        rc, out = run(str(predefined))
        check("URL_INVOCABLE on a predefined dialog id -> error",
              rc == 1 and "is a dialog event handler" in out, f"got {rc}: {out.strip()}")

        # The main command named as a handler by its implicit "<NAME>.main" id.
        main_handler = """<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>URL_INVOCABLE</key><true/>
    </dict>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>myapp.dialog</string>
      <key>ACTIONUI_WINDOW</key><dict>
        <key>JSON_NAME</key><string>MyWindow</string>
        <key>INIT_SUBCOMMAND_ID</key><string>MyApp.main</string>
      </dict>
    </dict>
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""
        main_bundle = _make_bundle(Path(d) / "MainHandler.app", main_handler, ["MyApp.main.sh"],
                                   {"MyWindow.json": "{}\n", **scheme})
        rc, out = run(str(main_bundle))
        check("URL_INVOCABLE on a main command named as a dialog handler -> error",
              rc == 1 and "'MyApp.main' is a dialog event handler" in out, f"got {rc}: {out.strip()}")

        # The same errors without a bundle: they need the command list only.
        flat = Path(d) / "Command.plist"
        flat.write_text(_url_bundle_plist(_url_command("app.will.terminate")), encoding="utf-8")
        rc, out = run(str(flat))
        check("lifecycle error is reported for a bare command file too",
              rc == 1 and "application lifecycle command" in out, f"got {rc}: {out.strip()}")

        # Opted in, but no link can arrive.
        unreachable = _make_bundle(Path(d) / "Unreachable.app", _url_bundle_plist(_url_command("myapp.open")),
                                   ["MyApp.main.sh", "myapp.open.sh"], no_scheme)
        rc, out = run(str(unreachable))
        check("URL_INVOCABLE without a scheme -> warning", rc == 2 and "declares no URL scheme" in out,
              f"got {rc}: {out.strip()}")

        # A scheme nothing answers: advisory only, because AppletBuilder adds one to every applet.
        unused = _make_bundle(Path(d) / "Unused.app", _url_bundle_plist(_url_command("myapp.open", "")),
                              ["MyApp.main.sh", "myapp.open.sh"], scheme)
        rc, out = run(str(unused))
        check("scheme with nothing to reach -> exit 0", rc == 0, f"got {rc}: {out.strip()}")
        check("scheme with nothing to reach: info note only",
              "[INFO]" in out and "every link is refused" in out and "[WARNING]" not in out, out.strip())

        # URL_INVOCABLE=false is the same as leaving it out.
        opted_out = _make_bundle(Path(d) / "OptedOut.app",
                                 _url_bundle_plist(_url_command("myapp.open", "<key>URL_INVOCABLE</key><false/>")),
                                 ["MyApp.main.sh", "myapp.open.sh"], scheme)
        rc, out = run(str(opted_out))
        check("URL_INVOCABLE=false counts as not reachable", rc == 0 and "every link is refused" in out,
              f"got {rc}: {out.strip()}")

        # omc.app.handle-url answers the scheme, declared or as a bare script.
        declared = _make_bundle(Path(d) / "Declared.app",
                                _url_bundle_plist(_url_command("omc.app.handle-url", "")),
                                ["MyApp.main.sh", "omc.app.handle-url.sh"], scheme)
        rc, out = run(str(declared))
        check("declared omc.app.handle-url answers the scheme", rc == 0 and "[INFO]" not in out,
              f"got {rc}: {out.strip()}")
        scripted = _make_bundle(Path(d) / "Scripted.app", _url_bundle_plist(""),
                                ["MyApp.main.sh", "omc.app.handle-url.sh"], scheme)
        rc, out = run(str(scripted))
        check("a bare omc.app.handle-url script answers the scheme", rc == 0 and "[INFO]" not in out,
              f"got {rc}: {out.strip()}")

        # No Info.plist at all: nothing can be said about schemes, so nothing is.
        bare = _make_bundle(Path(d) / "Bare.app", _url_bundle_plist(_url_command("myapp.open")),
                            ["MyApp.main.sh", "myapp.open.sh"])
        rc, out = run(str(bare))
        check("no Info.plist -> no scheme notes", rc == 0 and "[WARNING]" not in out and "[INFO]" not in out,
              f"got {rc}: {out.strip()}")


def _input_menu_plist(items: str) -> str:
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>myapp.ask</string>
      <key>EXECUTION_MODE</key><string>exe_shell_script</string>
      <key>COMMAND</key><array><string>echo __DLG_INPUT_TEXT__</string></array>
      <key>INPUT_DIALOG</key><dict>
        <key>INPUT_TYPE</key><string>input_popup_menu</string>
        <key>INPUT_MENU</key><array>{items}</array>
      </dict>
    </dict>
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""


def test_input_menu() -> None:
    """INPUT_MENU items are strings or NAME/VALUE dictionaries (OMC 5.6 reads both)."""
    with tempfile.TemporaryDirectory() as d:
        cases = [
            ("strings", "<string>Low</string><string>High</string>"),
            ("NAME/VALUE dictionaries", "<dict><key>NAME</key><string>Low</string><key>VALUE</key><string>1</string></dict>"
                                        "<dict><key>NAME</key><string>High</string></dict>"),
        ]
        for label, items in cases:
            path = Path(d) / f"{label.split()[0].replace('/', '-')}.plist"
            path.write_text(_input_menu_plist(items))
            rc, out = run(str(path))
            check(f"INPUT_MENU of {label} -> exit 0", rc == 0, f"got {rc}: {out.strip()}")

        path = Path(d) / "noname.plist"
        path.write_text(_input_menu_plist("<dict><key>VALUE</key><string>1</string></dict>"))
        rc, out = run(str(path))
        check("INPUT_MENU dictionary without NAME -> error", rc == 1 and "NAME" in out, f"got {rc}: {out.strip()}")

        path = Path(d) / "number.plist"
        path.write_text(_input_menu_plist("<integer>3</integer>"))
        rc, out = run(str(path))
        check("INPUT_MENU number item -> error", rc == 1, f"got {rc}: {out.strip()}")


def test_output_window_custom_type() -> None:
    """WINDOW_TYPE custom is deprecated since 5.6 (read as floating); a #RRGGBB color is fine."""
    plist = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>myapp.show</string>
      <key>EXECUTION_MODE</key><string>exe_shell_script_with_output_window</string>
      <key>COMMAND</key><array><string>echo hello</string></array>
      <key>OUTPUT_WINDOW_SETTINGS</key><dict>
        <key>WINDOW_TYPE</key><string>custom</string>
        <key>TEXT_COLOR</key><string>#00FF00</string>
      </dict>
    </dict>
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""
    with tempfile.TemporaryDirectory() as d:
        path = Path(d) / "custom.plist"
        path.write_text(plist)
        rc, out = run(str(path))
        check("WINDOW_TYPE custom -> exit 2 (warning)", rc == 2, f"got {rc}: {out.strip()}")
        check("WINDOW_TYPE custom: deprecated, use floating", "'custom' is deprecated; use 'floating'" in out, out.strip())
        check("#RRGGBB color accepted", "not a 6-digit hex" not in out, out.strip())


def _escaping_plist(mode: str, execution_mode: str, command: list[str]) -> str:
    parts = "".join(f"<string>{part}</string>" for part in command)
    escaping = f"<key>ESCAPE_SPECIAL_CHARS</key><string>{mode}</string>" if mode else ""
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>MyApp</string>
      <key>COMMAND_ID</key><string>myapp.open</string>
      <key>EXECUTION_MODE</key><string>{execution_mode}</string>
      <key>COMMAND</key><array>{parts}</array>
      {escaping}
    </dict>
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""


def test_shell_escaping() -> None:
    """Outside data in inline shell text needs an escaping mode that is safe in a shell."""
    print("Shell escaping:")
    flagged = "in shell text can run commands"
    with tempfile.TemporaryDirectory() as d:
        def verify(name: str, mode: str, execution_mode: str, *command: str) -> tuple[int, str]:
            path = Path(d) / f"{name}.plist"
            path.write_text(_escaping_plist(mode, execution_mode, list(command)), encoding="utf-8")
            return run(str(path))

        # The three modes that leave shell characters alone, with a data word: a warning.
        for mode in ("esc_with_percent", "esc_none", "esc_for_applescript"):
            rc, out = verify(f"warn-{mode}", mode, "exe_shell_script", "/usr/bin/open https://example.com/?q=", "__OBJ_TEXT__")
            check(f"{mode} with __OBJ_TEXT__ in shell text -> warning", rc == 2 and flagged in out and "__OBJ_TEXT__" in out,
                  f"got {rc}: {out.strip()}")
        rc, out = verify("percent-all-advice", "esc_with_percent", "exe_shell_script", "/usr/bin/open ", "__OBJ_TEXT__")
        check("esc_with_percent advice names esc_with_percent_all", "'esc_with_percent_all'" in out, out.strip())

        # Every shell mode with an inline COMMAND, and a word the list does not know.
        for execution_mode in ("exe_system", "exe_terminal", "exe_shell_script_with_output_window"):
            rc, out = verify(f"mode-{execution_mode}", "esc_none", execution_mode, "/bin/echo ", "__OBJ_NAME__")
            check(f"esc_none in {execution_mode} -> warning", rc == 2 and flagged in out, f"got {rc}: {out.strip()}")
            check(f"advice in {execution_mode} names the environment variable only where there is one",
                  ("environment variable" in out) == (execution_mode != "exe_system"), out.strip())
        rc, out = verify("view-value", "esc_none", "exe_shell_script", "/bin/echo ", "__ACTIONUI_VIEW_3_VALUE__")
        check("a window value counts as outside data", rc == 2 and "__ACTIONUI_VIEW_3_VALUE__" in out, f"got {rc}: {out.strip()}")

        # Safe modes, and the default, say nothing.
        for mode in ("", "esc_with_backslash", "esc_with_percent_all", "esc_wrap_with_single_quotes_for_shell"):
            rc, out = verify(f"safe-{mode or 'default'}", mode, "exe_shell_script", "/bin/echo ", "__OBJ_TEXT__")
            check(f"{mode or 'the default escaping'} with __OBJ_TEXT__ -> no warning", rc == 0 and flagged not in out,
                  f"got {rc}: {out.strip()}")

        # No outside data: the applet's own values, an environment variable, plain text, a word
        # inside a longer string (not substituted), and words never put in command text.
        for name, command in (("own", ("/bin/ls ", "__MY_BUNDLE_PATH__", " ", "__OMC_SUPPORT_PATH__", " ", "__CURRENT_COMMAND_GUID__")),
                              ("env", ("/bin/echo $OMC_OBJ_TEXT",)),
                              ("plain", ("/bin/date",)),
                              ("embedded", ("/bin/echo __OBJ_TEXT__",)),
                              ("trigger", ("/bin/echo ", "__TRIGGER_URL__", "__ACTIONUI_TRIGGER_CONTEXT__"))):
            rc, out = verify(f"quiet-{name}", "esc_none", "exe_shell_script", *command)
            check(f"esc_none without outside data ({name}) -> no warning", flagged not in out, f"got {rc}: {out.strip()}")

        # AppleScript text is not shell text.
        rc, out = verify("applescript", "esc_for_applescript", "exe_applescript", "display dialog ", "__OBJ_TEXT__")
        check("esc_for_applescript in exe_applescript -> no warning", flagged not in out, f"got {rc}: {out.strip()}")


_REMOTE_VIEW_BUNDLE = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>COMMAND_LIST</key><array>
    <dict>
      <key>NAME</key><string>Remote</string>
      <key>EXECUTION_MODE</key><string>exe_script_file</string>
      <key>ACTIONUI_WINDOW</key><dict>
        <key>JSON_NAME</key><string>Window</string>
        <key>ALLOW_ACTIONS_FROM_LOADED_CONTENT</key>%s
      </dict>
    </dict>
  </array>
  <key>VERSION</key><integer>2</integer>
</dict></plist>
"""


def _remote_view_window(*addresses: str) -> str:
    views = ",".join('{"type": "LoadableView", "id": %d, "properties": {"url": "%s"}}' % (10 + i, a)
                     for i, a in enumerate(addresses))
    return '{"type": "VStack", "children": [%s, {"type": "LoadableView", "id": 5, "properties": {"name": "Part.json"}}]}' % views


def test_remote_loadable_views() -> None:
    print("LoadableView on a web address, and ALLOW_ACTIONS_FROM_LOADED_CONTENT:")
    with tempfile.TemporaryDirectory() as d:
        def verify(name: str, key_value: str, *addresses: str) -> tuple[int, str]:
            app = _make_bundle(Path(d) / (name + ".app"), _REMOTE_VIEW_BUNDLE % key_value, ["Remote.main.sh"],
                               {"Base.lproj/Window.json": _remote_view_window(*addresses)})
            return run(str(app))

        rc, out = verify("https", "<true/>", "https://example.com/view.json")
        check("https address is information, not a warning", rc == 0 and "[INFO] Base.lproj/Window.json: LoadableView loads 'https://example.com/view.json'" in out, f"got {rc}: {out.strip()}")
        check("the key is named", "ALLOW_ACTIONS_FROM_LOADED_CONTENT" in out, out.strip())
        check("a bundle resource is not reported", "Part.json" not in out, out.strip())

        rc, out = verify("http", "<array><string>remote.refresh</string></array>", "http://example.com/view.json")
        check("plain http address is a warning", rc == 2 and "[WARNING] Base.lproj/Window.json: LoadableView loads 'http://example.com/view.json' over plain http" in out, f"got {rc}: {out.strip()}")
        check("true or a list of ids are both accepted for the key", "[ERROR]" not in out, out.strip())

        rc, out = verify("none", "<false/>")
        check("no web address, nothing reported", rc == 0 and "LoadableView" not in out, f"got {rc}: {out.strip()}")

        rc, out = verify("wrongtype", "<string>yes</string>")
        check("a string for the key is an error", rc == 1 and "ALLOW_ACTIONS_FROM_LOADED_CONTENT" in out, f"got {rc}: {out.strip()}")

        not_exported = "<false/><key>VALUES_NOT_EXPORTED</key>"
        rc, out = verify("notexported", not_exported + "<array><integer>100</integer><string>200</string></array>")
        check("VALUES_NOT_EXPORTED takes ids as numbers or strings", rc == 0, f"got {rc}: {out.strip()}")
        rc, out = verify("notexportedwrong", not_exported + "<integer>100</integer>")
        check("one id without a list is an error", rc == 1 and "VALUES_NOT_EXPORTED" in out, f"got {rc}: {out.strip()}")


def main() -> int:
    if not VERIFIER.exists():
        print(f"verifier not found: {VERIFIER}", file=sys.stderr)
        return 1
    test_flat_fixtures()
    test_layer2()
    test_missing_scripts()
    test_action_ids()
    test_url_invocable()
    test_input_menu()
    test_output_window_custom_type()
    test_shell_escaping()
    test_remote_loadable_views()
    print(f"\n{_passed} passed, {_failed} failed.")
    return 1 if _failed else 0


if __name__ == "__main__":
    sys.exit(main())
