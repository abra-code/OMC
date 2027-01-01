---
name: command-workshop
description: >
  Create, edit, debug, rebuild, or codesign Command Workshop (formerly OMC) applets for macOS and Linux. Use when the user asks to build/rebuild or codesign an applet, add a command, write an action script, configure Command.json (or a legacy Command.plist), use omc_dialog_control, chain commands, or work with AppletBuilder (incl. the appletbuilder CLI / Build & Run). For ActionUI JSON UI design, also activate the actionui skill.
Keywords: omc, OMC, On My Command, omc applet, contextual menu applet, Command.json, Command.plist, omc_dialog_control, abracode
version: "6.1.1"
---

# Command Workshop Skill


## What is Command Workshop

Command Workshop (formerly OMC) is a low-code app builder engine for macOS and Linux. Command Workshop **applets** are GUI `.app` bundles, with optional Services menu items (the macOS Services menu; file manager menus on Linux). Each applet combines a declarative command manifest (`Command.json`) with shell scripts, Python scripts, or AppleScript files that implement the actions.

The Command Engine (`Command.framework`) handles app runtime, input routing, UI presentation, and script execution. A developer writes only the application-specific logic.

**User should start a new applet using AppletBuilder** (`Distribution/AppletBuilder.app`) — it creates the correct bundle structure, installs the framework, and generates the initial `Command.json` and starter scripts.

## Command Workshop App Bundle Structure

```
MyApp.app/
├── Contents/
│   ├── Frameworks/
│   │   └── Command.framework       ← OMC engine (copied from AppletBuilder template)
│   ├── MacOS/
│   │   └── MyApp                    ← executable (renamed copy of OMC binary)
│   ├── Linux/                       ← on Linux, in place of MacOS/
│   │   ├── MyApp                    ← executable
│   │   └── install-applet.sh        ← adds the applet to the desktop, installs packages it needs
│   ├── Resources/
│   │   ├── Base.lproj/
│   │   │   ├── MainMenu.json        ← optional menu bar additions (the standard bar is built in code)
│   │   │   └── MyDialog.json        ← optional ActionUI JSON dialog
│   │   ├── Scripts/
│   │   │   ├── lib.myapp.sh         ← shared library: tool paths + control IDs
│   │   │   └── MyApp.*.sh / *.py    ← action handler scripts
│   │   ├── Credits.md               ← expected: Markdown the About window shows (no Credits.rtf)
│   │   └── Command.json             ← command definitions (legacy applets: Command.plist)
│   └── Info.plist
```

## On Linux

The same applet resources (`Command.json`, scripts, ActionUI JSON) run on Linux. A built bundle serves one system: its engine and executable (`Contents/MacOS` or `Contents/Linux`) come from the AppletBuilder that built it, so to move an applet, build it on the other system: the build swaps in that system's engine and executable. What differs, in short:

- `.sh` and shell commands run with bash in POSIX mode; AppleScript and JavaScript for Automation are macOS only.
- macOS-only keys: `exe_applescript`, `PASTE_AFTER_EXECUTION`, the Finder-window activation modes, `ACTIVATE_ONLY_IN` / `NEVER_ACTIVATE_IN`, window position keys; `REQUIRED_MAC_OS_*` is ignored.
- Use `$OMC_APP_DATA_PATH` and the engine's `defaults`, `open` and `pasteboard` tools, never `~/Library/...` paths or macOS commands, and one script serves both systems.
- The icon is `Contents/Resources/<CFBundleIconFile>.svg` (or a `.png`), never the `.icns`. Give an applet the SVG: for one of AppletBuilder's own icons copy its `Contents/Resources/Icons/<Name>.svg`, else make one from the applet's `.icon` with AppletBuilder's `icedit compose_linux`. Do not add a PNG when there is an `.icon`. **Build** makes no icon. The command is in `docs/command_workshop_on_linux.md`, "The icon".
- The bundle is not signed.

Full details: `docs/command_workshop_on_linux.md`.

## Command.json

The command manifest is `Contents/Resources/Command.json`. AppletBuilder creates new applets with it; write every new command file as `Command.json`, and this guide shows JSON throughout.

Applets made before 6.0 may have a legacy `Command.plist` (XML or binary plist) instead, with the same keys and value types (`<integer>2</integer>` for `VERSION`, `<true/>`/`<false/>` for booleans). The Command Engine still reads it, but prefers `Command.json` when both exist, so never leave both: edits to the `Command.plist` would be silently ignored. To move a legacy applet to JSON (on macOS): `plutil -convert json -r -o Command.json Command.plist` (`-r` writes it indented), validate the result, then delete `Command.plist`. Without converting, edit the `Command.plist` in its own format.

**Root structure:**
```json
{
  "COMMAND_LIST": [
    {  }
  ],
  "VERSION": 2
}
```

`VERSION` must be the number `2`; booleans are JSON `true`/`false`.

### Command Identity Keys

*(see docs/ for full reference)*

### Minimal command

```json
{
  "NAME": "MyApp",
  "EXECUTION_MODE": "exe_script_file",
  "ACTIVATION_MODE": "act_file_or_folder"
}
```

## Script Naming Convention

Script files live in `Contents/Resources/Scripts/`. The filename maps directly to a `COMMAND_ID`:

*(see docs/ for full reference)*

The Command Engine resolves the interpreter from the extension: `.sh` / `.bash` / `.zsh` → corresponding shell, `.py` → Python, `.applescript` → AppleScript, `.js` → JSC.

**No shebang line is needed.** The Command Engine supplies the interpreter path automatically.

For Python applets, the embedded Python at `Contents/Library/Python/bin/python3` is used when present — no system Python dependency. When a bundle has embedded Python, the Command Engine exports — for every handler, shell or Python — `PATH` (prepended with the interpreter's `bin/`), `PYTHONPYCACHEPREFIX` (the per-user `/var/folders/.../T/Pyc`, not `$TMPDIR`), and `PYTHONPATH` (prepended with `Contents/Library/Packages/` when it exists). Install third-party modules into `Contents/Library/Packages/` (e.g. `python3 -m pip install --target .../Contents/Library/Packages pkg`) rather than the runtime's own `site-packages`: the `Packages/` dir survives a Python runtime upgrade/rebuild, whereas `Contents/Library/Python/` is replaced wholesale. See `docs/omc_python_scripting_guide.md`.



## Environment Variables

The Command Engine exports these variables into every script's environment:

### Always Available

*(see docs/ for full reference)*

### Window Context

*(see docs/ for full reference)*

### Control Values

*(see docs/ for full reference)*

### ActionUI Trigger Context

Set when a script runs as the handler for an `actionID` or `valueChangeActionID`:

*(see docs/ for full reference)*

**ActionUI remote bridge (version 5.3).** An applet with an ActionUI window also serves a JSON-RPC bridge on a Unix socket, so a **Python** handler can READ window state - which `omc_dialog_control` has never been able to do.

*(see docs/ for full reference)*

```python
import omc                      # in Contents/Library/Packages, already on PYTHONPATH
win = omc.window()
name = win.get_string(101)      # live, not the dispatch-time snapshot
rows = win.get_rows(5)
```

Writing still works either way. Shell handlers keep using `omc_dialog_control`; there is no shell client. See `docs/omc_python_bridge_guide.md`.

## Runtime Tools

All tools are at `$OMC_OMC_SUPPORT_PATH/`. Source a shared library at the top of every script:

```bash
source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.myapp.sh"
```

Set up aliases once in `lib.myapp.sh`:

```bash
dialog_tool="$OMC_OMC_SUPPORT_PATH/omc_dialog_control"
next_cmd="$OMC_OMC_SUPPORT_PATH/omc_next_command"
```

### omc_dialog_control — set control values and state

```bash
# Set text value
"$dialog_tool" "$window_uuid" <id> "value"

# ActionUI: set rich content
"$dialog_tool" "$window_uuid" <id> markdown "# Hello"
"$dialog_tool" "$window_uuid" <id> html "<p>Hello</p>"

# Enable / disable a control
"$dialog_tool" "$window_uuid" <id> omc_enable
"$dialog_tool" "$window_uuid" <id> omc_disable

# Show / hide a control
"$dialog_tool" "$window_uuid" <id> omc_show
"$dialog_tool" "$window_uuid" <id> omc_hide

# Set window title
"$dialog_tool" "$window_uuid" omc_window "My Window Title"

# Feed a table from stdin (tab-separated; each line is a row)
printf "Label1\t/data/1\nLabel2\t/data/2\n" | \
  "$dialog_tool" "$window_uuid" <tableID> omc_table_set_rows_from_stdin

# Select a Table/List row programmatically (works for Table and List; fires no actionID)
"$dialog_tool" "$window_uuid" <tableID> omc_select_row 3              # by 0-based index
"$dialog_tool" "$window_uuid" <tableID> omc_select_row_with_content "Report.pdf"  # first row with text in any column
"$dialog_tool" "$window_uuid" <tableID> omc_select_row_with_content "42" 1        # text must be in column 1 (1-based)
"$dialog_tool" "$window_uuid" <tableID> omc_deselect                  # clear selection

# ActionUI only: set a property directly (value is string or JSON fragment)
"$dialog_tool" "$window_uuid" <id> omc_set_property "options" '["A","B","C"]'
"$dialog_tool" "$window_uuid" <id> omc_set_property "disabled" true

# ActionUI only: present an alert
"$dialog_tool" "$window_uuid" omc_window \
  omc_present_alert "Title" "Message" "OK::ok.action" "Cancel:cancel:"

# ActionUI only: insert / remove elements at runtime
"$dialog_tool" "$window_uuid" <parentID> \
  omc_insert_element '{"id":99,"type":"Text","properties":{"text":"Hi"}}'
"$dialog_tool" "$window_uuid" <elementID> omc_remove_element
```

Button spec for alerts: `"title:role:actionID"` — role is `cancel`, `destructive`, or empty for default.

### omc_next_command — chain to another command

```bash
"$next_cmd" "$OMC_CURRENT_COMMAND_GUID" "MyApp.next.step"
```

Schedules `MyApp.next.step` to run after the current script exits. The chained script runs in a fresh environment with the same window context.

To chain back to the applet's **main command**, target it by `<NAME>.main` (e.g. `MyApp.main`), bare `main`, or the legacy `top!` — all three resolve to the main command whether it was declared with no `COMMAND_ID` or with an explicit `<NAME>.main` / `main` id. The same aliases work in `NEXT_COMMAND_ID`.

### Other support tools (full usage in `docs/<tool>--help.md`)

*(see docs/ for full reference)*



## Hard Rules for Agents — read before writing scripts

Each of these caused a real applet failure for an AI agent. The full
explanations, workaround tables, and a debug-logging recipe are in
`docs/omc_agent_tips_and_troubleshooting.md` — read it when any
of these bites or when behavior can't be explained from the code.

1. **`.sh` scripts run under `/bin/sh` = macOS bash 3.2 in POSIX mode.** There
   is no bash 4/5 on macOS. Process substitution (`done < <(cmd)`),
   `mapfile`, `declare -A`, and `${var,,}` are fatal parse errors that kill
   the script mid-file with no UI feedback. **Validate with `sh -n`, never
   `bash -n`** — `bash -n` passes scripts that die under the Command Engine.
   On Linux the engine runs `.sh` with bash 5 in POSIX mode; a script that
   passes `sh -n` on macOS runs on both systems.
2. **Window init code goes in `INIT_SUBCOMMAND_ID`** (runs before the window
   appears). A non-blocking window's main command script runs at an
   unpredictable time — keep it `exit 0`.
3. **Views inside a not-yet-loaded `LoadableView` can't be targeted** by
   `omc_dialog_control`. Populate them in their `viewDidLoadActionID` handler
   from state files; have init write its readiness file last (atomic `mv`)
   and let handlers poll for it.
4. **Never set a Table's value to select a row** — a plain value (`omc_dialog_control
   <id> "text"`) replaces the rows with one string, it does not move the selection.
   To select programmatically use the dedicated verbs: `omc_select_row <0-based
   index>`, `omc_select_row_with_content <text> [1-based column]` (omit column or
   `0` = match any column; selects the first match), or `omc_deselect` to clear.
   These work on Table and List, fire no actionID, and leave the rows untouched; read the
   result back via `$OMC_ACTIONUI_VIEW_<id>_VALUE`. Feed rows via
   `omc_table_set_rows_from_stdin`; extra tab-separated fields beyond the declared columns
   act as hidden columns (read via `$OMC_ACTIONUI_TABLE_<ID>_COLUMN_<N>_VALUE`).
5. **Pickers deliver (and are set by) the 1-based option INDEX**, not the
   option title; TabView delivers the 0-based tab index as trigger context.
   Persist each picker's ordered option list to a state file and resolve
   index → name in handlers. Validate every control-event value before using
   it — programmatic options/value updates can fire actions with bogus values.
6. **When runtime behavior can't be determined from code, instrument it**:
   add a `dbg()` logger to `/tmp` (gated on a flag file), log
   `$OMC_ACTIONUI_TRIGGER_VIEW_ID/_PART_ID/_CONTEXT` in every handler, ask
   the user to perform the UI operation once, read the log back. Don't guess.
7. **Handlers are testable headlessly — do not hand-roll a stub directory.**
   `appletbuilder test <App.app>` runs `Tests/*.test.sh` against a mock Command Engine
   environment: real handlers, real `plister` and `pasteboard`, a stubbed
   app-modal `alert` with scripted answers, and a recording
   `omc_dialog_control` so you can assert on what a handler pushed toward the
   window (`ui_value`, `ui_rows`, `ui_title`). Shell and Python applets both.
   See the **Testing an Applet** section for the shape and the traps, then read
   `docs/omctest_guide.md` for the full API; copy from `PackageBuilderApp/Tests/`
   or `NotarizeApp/Tests/` if you have them. What it does NOT cover: rendering
   and layout, the `actionID`-to-COMMAND_ID wiring (`validate` cross-checks
   that one statically, so read its warnings), and anything the harness cannot
   intercept — a system binary called by absolute path (`/usr/bin/codesign`,
   `security`), state under `$HOME`, a background worker the handler spawns, or
   a global pasteboard key shared with every other test run. Each of those needs
   an overridable-variable seam in the applet's own lib.
8. **Look at the window before calling an ActionUI change done.** Neither the
   verifier nor the test harness sees a clipped label, a title wrapping onto a
   second line, or a row that squeezes its controls off the edge.
   `appletbuilder preview <UI.json> --screenshot <out.png>` prints the PNG path;
   read the image. It renders off screen, so nothing appears on the user's
   desktop and a locked screen is fine, but it still needs a logged-in GUI
   session and it cannot show what an init handler fills in at runtime (an
   unloaded `LoadableView`, table rows). On a locked screen controls carry the
   inactive gray tint - judge layout, not tint.



## UI Dialogs

Command Workshop applets have two dialog paradigms. Most new applets should use ActionUI JSON.

### ActionUI JSON (recommended, version 5.0+, macOS 14.6+)

A JSON file in `Contents/Resources/Base.lproj/` defines the UI using the ActionUI framework. Connect it to a command via `ACTIONUI_WINDOW` in `Command.json`:

```json
"ACTIONUI_WINDOW": {
  "JSON_NAME": "MainWindow",
  "INIT_SUBCOMMAND_ID": "MyApp.main.init"
}
```

**For ActionUI JSON format** (element types, properties, layout patterns) — read the ActionUI skill. The Command Workshop-specific concerns are:

- `actionID` property value on buttons/pickers/etc. is the `COMMAND_ID` of the handler script that runs on click
- `valueChangeActionID` fires as the value changes (e.g., every keystroke in a TextField)
- Window UUID is `$OMC_ACTIONUI_WINDOW_UUID`
- Read element values via `$OMC_ACTIONUI_VIEW_<id>_VALUE`
- `INIT_SUBCOMMAND_ID` fires when the window loads — populate tables, pickers, and initial state here

**Init script pattern:**

```bash
# MyApp.main.init.sh
source "${OMC_APP_BUNDLE_PATH}/Contents/Resources/Scripts/lib.myapp.sh"

# Populate a picker (element id=20)
"$dialog_tool" "$OMC_ACTIONUI_WINDOW_UUID" 20 \
  omc_set_property "options" '["Option A","Option B","Option C"]'

# Enable a button that starts disabled (element id=10)
"$dialog_tool" "$OMC_ACTIONUI_WINDOW_UUID" 10 omc_enable
```

### NIB Dialogs (removed in 6.0)

Nib (Interface Builder) dialogs predate ActionUI and no longer run: since 6.0 the engine refuses a `NIB_DIALOG` command with an alert, and an applet's `MainMenu.nib` is ignored. An existing NIB applet has to be converted before it works with a 6.0 engine; that port is an agent-doable job with its own guide, `docs/nib_to_actionui_migration.md`. Its appendix describes the old format for that purpose.



## AppletBuilder

AppletBuilder (`Distribution/AppletBuilder.app`) is the tool for creating and
maintaining applets. Humans use its GUI; **AI agents drive the same operations from
the command line** via the bundled `appletbuilder` CLI — create from a template,
validate, prettify/preview ActionUI, and rebuild — running the *same* underlying
code as the GUI.

### Agent CLI

```
Distribution/AppletBuilder.app/Contents/Resources/Agents/appletbuilder <command> [args]
```

Progress and validation detail go to **stderr**; capturable results (a created
applet's path, prettified JSON, a screenshot path, listings) go to **stdout**.
Exit codes: `0` ok · `2` warnings · `1` errors.

*(see docs/ for full reference)*

Example — create a Python applet, then validate and build it:

```bash
AB="Distribution/AppletBuilder.app/Contents/Resources/Agents/appletbuilder"
NEWAPP=$("$AB" create --template "ActionUI Window" --name MyApp --dest ~/Desktop --python --icon Bolt)
"$AB" validate "$NEWAPP"
"$AB" build "$NEWAPP" --thin arm64
```

Full reference: `Distribution/AppletBuilder.app/Contents/Resources/Agents/README.md`.

### Templates

*(see docs/ for full reference)*

The **Name** also becomes the executable name and script prefix. New applets are
created with a `Command.json` manifest. Humans can do the same from the GUI's New
Applet panel.

### For an existing applet

Edit the bundle's files directly:
- `Contents/Resources/Command.json` (a legacy applet may have `Command.plist` instead: edit it in its own format, or convert it, see "Command.json" above; never keep both)
- `Contents/Resources/Scripts/*`
- `Contents/Resources/Base.lproj/*.json` (ActionUI windows and `MainMenu.json`)
- `Contents/Resources/<CFBundleIconFile>.svg` (the Linux icon, see "On Linux" above; the macOS icon is the `.icns` with `Assets.car`)
- `Contents/Resources/Credits.md` (expected - AppletBuilder warns without it: who made the applet, license, what it uses; the engine's About window shows it as Markdown, on macOS and Linux. A `Credits.rtf` is no longer shown: on macOS, Build writes `Credits.md` from it once; check it and delete the RTF)

After editing, run `appletbuilder validate <App.app>` to catch problems.

### Code signing during development

Applets are signed for local execution; editing bundle resources (scripts, ActionUI JSONs, `Command.json`) does not stop the app from launching during development — macOS (as of 26) does not block resource-modified locally-signed apps. Re-sign — `appletbuilder build <App.app>`, the **Build** button in AppletBuilder's Build & Run pane, or `Scripts/codesign_applet.sh` — after changing binaries/frameworks, before distributing, or if the OS refuses to launch the app.

For full GUI-navigation help (Project Editor tabs, Commands editor, UI Files Validate/Preview/Prettify buttons, etc.), see `docs/appletbuilder_user_guide.md`.



## Examples

### Example 1: Contextual menu file action

A command that shows file info when right-clicking a file in Finder.

`Command.json` entry:
```json
{
  "NAME": "ShowInfo",
  "COMMAND_ID": "ShowInfo.main",
  "EXECUTION_MODE": "exe_script_file_with_output_window",
  "ACTIVATION_MODE": "act_file_or_folder"
}
```

`Scripts/ShowInfo.main.sh`:
```bash
echo "=== File Info ==="
echo "Path: $OMC_OBJ_PATH"
/usr/bin/stat -x "$OMC_OBJ_PATH"
```

The Command Engine sets `$OMC_OBJ_PATH` to the right-clicked file's path. The output window shows stdout.

---

### Example 2: ActionUI dialog applet

An applet with a persistent window containing a text field and button.

`Command.json` (the first command is the main command: no `COMMAND_ID`, it opens the window when the app launches; the second is the subcommand the button and the text field fire):
```json
{
  "COMMAND_LIST": [
    {
      "NAME": "MyTool",
      "EXECUTION_MODE": "exe_script_file",
      "ACTIONUI_WINDOW": {
        "JSON_NAME": "MainWindow",
        "IS_BLOCKING": false,
        "INIT_SUBCOMMAND_ID": "MyTool.main.init"
      }
    },
    {
      "NAME": "MyTool",
      "COMMAND_ID": "MyTool.go",
      "EXECUTION_MODE": "exe_script_file"
    }
  ],
  "VERSION": 2
}
```

`Resources/Base.lproj/MainWindow.json` (ActionUI JSON — see ActionUI skill for format):
```json
{
  "type": "VStack",
  "properties": {"spacing": 12, "padding": 16},
  "children": [
    {"type": "TextField", "id": 1, "properties": {"title": "Input", "actionID": "MyTool.go"}},
    {"type": "Button", "id": 2, "properties": {"title": "Go", "buttonStyle": "borderedProminent", "actionID": "MyTool.go"}}
  ]
}
```

`Scripts/MyTool.main.init.sh` (runs when window opens):
```bash
dialog_tool="$OMC_OMC_SUPPORT_PATH/omc_dialog_control"
"$dialog_tool" "$OMC_ACTIONUI_WINDOW_UUID" 2 omc_enable
```

`Scripts/MyTool.go.sh` (runs when button pressed or Enter in text field):
```bash
dialog_tool="$OMC_OMC_SUPPORT_PATH/omc_dialog_control"
alert_tool="$OMC_OMC_SUPPORT_PATH/alert"

# Read the text field value (id=1)
input="$OMC_ACTIONUI_VIEW_1_VALUE"

"$alert_tool" --level info --title "MyTool" "You entered: $input"
```

Key points:
- The main command has no `COMMAND_ID` — the engine runs `Scripts/<NAME>.main.<ext>` on launch and the attached `ACTIONUI_WINDOW` opens the window.
- `ACTIONUI_WINDOW.JSON_NAME` is the JSON filename without `.json` (in `Resources/Base.lproj/`).
- `INIT_SUBCOMMAND_ID` fires when the window loads.
- `actionID` in JSON matches `COMMAND_ID` of the handler script.
- `$OMC_ACTIONUI_VIEW_<id>_VALUE` reads element values by `id`.



## Validating Command.json

After creating or editing a command manifest, validate it before building. The verifier also reads a legacy `Command.plist` (by extension):

```bash
# If you have Python available:
python3 validate_command_plist.py <App.app | Command.json | Command.plist>
```

If you cannot run scripts, manually verify: root VERSION is 2; no unknown keys; value types match (DEFAULT_LOCATION / DEFAULT_FILE_NAME are arrays); EXECUTION_MODE is a current value; and every referenced script file and COMMAND_ID exists in the bundle.

Pass the **applet bundle** (`.app` / `.omc`) rather than the bare file to also run bundle cross-checks (Layer 2); for a bundle the verifier resolves the command file itself, preferring `Command.json` when both exist (as the Command Engine does): every `exe_script_file` command has a matching `Scripts/<COMMAND_ID>.*`, the `ACTIONUI_WINDOW` JSON resources exist, subcommand IDs (`INIT_SUBCOMMAND_ID`, `END_OK_SUBCOMMAND_ID`, `NEXT_COMMAND_ID`, …) resolve, and every `actionID` in the bundle's JSON UI documents points at a command that exists.

Exit codes: `0` clean · `2` warnings only · `1` errors (`[INFO]` lines are advisory and never affect the exit code). Fix every `[ERROR]` before building; investigate each `[WARNING]` (usually a typo, a wrong value type, or a key with no effect in its context); `[INFO]` lines are just FYI.

Common findings:
- **Unknown key** — typo or hallucinated key; check the schema for that dictionary.
- **Wrong value type** — e.g. `DEFAULT_LOCATION` / `DEFAULT_FILE_NAME` must be an *array*; a bare string is silently ignored by the engine.
- **Deprecated `EXECUTION_MODE` alias** — use the modern name (`exe_popen` → `exe_shell_script`).
- **"is removed and ignored by the engine"** - the engine no longer reads the key: drop it. Version 5.6 dropped the output window's `WINDOW_ALPHA`, fades and custom PNG windows (`CUSTOM_*` keys; `WINDOW_TYPE` `custom` is read as `floating`).
- **`VERSION` not `2`** — the engine loads nothing unless the root `VERSION` is `2`.
- **"has no effect unless …"** — the key is ignored in this context (e.g. `FRACT_POSITION_*` without `WINDOW_POSITION=absolute`; `OUTPUT_WINDOW_SETTINGS` / `PROGRESS` without a popen / `*_with_output_window` mode; `INPUT_MENU` without a popup/combo `INPUT_TYPE`).
- **Dangling subcommand ID / missing dialog resource** — a referenced `COMMAND_ID` (`INIT_SUBCOMMAND_ID`, `NEXT_COMMAND_ID`, …) or a `JSON_NAME` resource doesn't exist in the bundle. These are errors. (A `NIB_DIALOG` is a warning: removed in 6.0, the engine refuses the command.)
- **Unresolvable `actionID` (warning)** - a control in a JSON UI document names a command that no `COMMAND_ID`, synthesized script, or engine-reserved id (`omc.dialog.ok`, `omc.dialog.cancel`, ...) provides, so clicking it does nothing. Scanned documents are `Resources/*.json` and `Resources/*.lproj/*.json` (where the engine looks one up by `JSON_NAME`), including `MainMenu.json`; every key that is exactly `actionID` or ends in `ActionID` (`onDropActionID`, `valueChangeActionID`, `viewDidLoadActionID`, ...) is checked. Nothing else statically checks this hop, so read these warnings.
- **`actionID` matching "only case-insensitively" (warning)** - the command exists but is spelled with different case. The engine dispatches case-sensitively, so this control is just as dead as a typo. Match the `COMMAND_ID` exactly, and remember a script-only command's id is its filename's case (`MyApp.Save.sh` -> `MyApp.Save`).
- **"no script named ... exists" (warning)** - a script-file command has no `Scripts/<COMMAND_ID>.*`, so it does nothing, although the control that names it resolves. The usual cause is a shortened id: a button and a command that both say `resize` beside `Resizer.resize.sh`. The engine looks a script up by the whole `COMMAND_ID`, so the id, every `actionID` or subcommand ID that names it, and the script name must all be `Resizer.resize`; the warning names the script it found. A command that presents a dialog or chains via `NEXT_COMMAND_ID` may have no script and is reported only when such a longer-named script exists. For the main command and a `DISABLED` one it is `[INFO]`.
- **"no executable body" (info)** - the same for the inline modes (`exe_shell_script`, ...): the command has no `COMMAND`, no dialog and no chain.

The verifier's key knowledge lives in `Skill/scripts/schemas/` (`Command.json` plus one file per sub-dictionary). Read the relevant schema when unsure about a key name, type, or allowed values. This is the same verifier AppletBuilder runs on **Build** and on the Commands tab **Validate** button.



*Generated by Skill/build_skill.py — edit Skill/master/content/*.md, not this file.*
