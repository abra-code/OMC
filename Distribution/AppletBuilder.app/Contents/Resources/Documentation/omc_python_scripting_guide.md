# Command Workshop Python Scripting Guide

Python scripts are a natural alternative to shell scripts for implementing action handlers in Command Workshop (formerly OMC) applets. Python applets come with an embedded relocatable Python distribution, so your scripts run without requiring any system-wide Python installation.

## Python Environment

When an applet bundles its own Python at `Contents/Library/Python/`, the Command Engine sets up the environment automatically for **every** command it runs — including `.sh` handlers that shell out to `python3`:

- **PATH** is prepended with the embedded interpreter's `bin/` directory (`YourApp.app/Contents/Library/Python/bin/`), so `python3` and any console scripts installed next to it resolve without full paths.
- **PYTHONPATH** is prepended with `Contents/Library/Packages/` whenever that directory exists, so third-party modules installed there are importable. This is the recommended home for dependencies — see [Installing Python Packages](#installing-python-packages).
- **PYTHONPYCACHEPREFIX** is set to `Pyc` inside the per-user temporary directory macOS creates for your uid (`/var/folders/.../T/Pyc`), so `.pyc` files are written there instead of polluting (or being blocked from) the app bundle. Note this is the directory `NSTemporaryDirectory()` returns, which on macOS is not `$TMPDIR` - redirecting `TMPDIR` does not move the engine's cache.
- No shebang line is needed — the Command Engine determines the interpreter from the file extension.

These variables are exported regardless of the handler's language, so a shell handler that invokes the embedded `python3` gets the same module resolution as a `.py` handler.

## Typical Script Structure

A typical Python handler looks something like this:

```python
import os
import subprocess

# Tool paths
omc_support = os.environ.get("OMC_OMC_SUPPORT_PATH", "")
dialog_tool = os.path.join(omc_support, "omc_dialog_control")
next_cmd = os.path.join(omc_support, "omc_next_command")
alert_tool = os.path.join(omc_support, "alert")

# Window context
dlg_guid = os.environ.get("OMC_ACTIONUI_WINDOW_UUID", "")
cmd_guid = os.environ.get("OMC_CURRENT_COMMAND_GUID", "")

# Read inputs
# Do work
# Update UI
# Chain to next command or exit
```

## The `omc` Module

Command Workshop ships two Python modules into every applet that embeds Python and has Python handlers:
`omc` and `actionui_remote`. They land in `Contents/Library/Packages/`, which is already on
`PYTHONPATH`, so a handler just imports them - there is nothing to install.

`omc` replaces most of the boilerplate above:

```python
import omc

win = omc.window()                  # the ActionUI window that dispatched this handler
ctx = omc.context()                 # the runtime environment, parsed and named

name = win.get_string(101)          # READ what is on screen, right now
win.set_rows(5, [[name, "ready"]])  # write
if not name:
    win.terminate_cancel()
```

**Reading is the part that is new.** `omc_dialog_control` has only ever been able to write; the
values a handler could read were the snapshot the engine took when the command was dispatched
(`$OMC_ACTIONUI_VIEW_101_VALUE` and friends, still available as `ctx.view_value(101)`). Anything
the user changed afterwards was invisible. `win.get_value()`, `win.get_rows()`,
`win.get_property()` and the rest ask the live window.

The module uses two mechanisms behind one surface. Everything ActionUI defines - values, rows,
properties, state, element insertion, modals, toasts - travels over the remote bridge, because
that is the only way to read. Everything Command Workshop defines on top of a window - `terminate_ok()`,
`terminate_cancel()`, `bring_to_front()`, `set_title()`, `resize()`,
`move()`, and `omc.next_command()` - runs the same helper tool a shell handler would, so there is
one implementation of each verb rather than two.

`omc.context()` gives you the environment without `os.environ.get` calls:

| Field | Variable |
| --- | --- |
| `ctx.window_uuid` | `$ACTIONUI_WINDOW_UUID` |
| `ctx.endpoint` | `$ACTIONUI_REMOTE_ENDPOINT` |
| `ctx.command_guid` | `$OMC_CURRENT_COMMAND_GUID` |
| `ctx.app_bundle_path`, `ctx.support_path`, `ctx.resources_path` | the `OMC_*_PATH` trio |
| `ctx.obj_path`, `ctx.obj_text` | `$OMC_OBJ_PATH`, `$OMC_OBJ_TEXT` |
| `ctx.trigger` | `.view_id`, `.view_part_id`, `.context` (JSON-decoded when it parses) |
| `ctx.view_value(101)`, `ctx.table_value(5, 1)` | the dispatch-time snapshots |

Errors come in three kinds:

- `omc.OMCError` when a runtime variable is missing or a helper tool fails. `omc.window()` raises
  it with a specific message when the applet is not serving a bridge, which is the case for any
  command file with no `ACTIONUI_WINDOW`.
- `omc.RemoteError` when the bridge refuses a call. Its `.code` follows `PROTOCOL.md` - 1001
  unknown window, 1002 unknown view.
- `omc.EndpointError` when the socket cannot be reached at all. Worth catching separately and
  easy to miss: `omc.window()` only checks that the variables are set, and the connection is
  opened lazily on the first verb, so a host that stopped its server after this handler was
  launched fails at the first `get_value()` rather than at `omc.window()`.

```python
try:
    win = omc.window()
    value = win.get_string(101)
except omc.EndpointError:
    ...          # the window's host is gone
except omc.RemoteError as err:
    ...          # err.code says what the host refused
except omc.OMCError:
    ...          # not running under OMC, or a helper tool failed
```

`actionui_remote` can also be used directly, and is the same module any non-OMC ActionUI
application ships; `omc.window()` returns a subclass of its `Window`. Shell handlers continue to
use `omc_dialog_control`, which is unchanged and fully supported.

The full reference - every method, batching, error handling, and when to reach for
`omc_dialog_control` instead - is in the [Python Bridge Guide](omc_python_bridge_guide.md).

## Shared Setup

If you have multiple Python scripts, you may want to create a shared module (e.g. `lib_myapp.py`) in the Scripts directory. Import it at the top of your handler scripts:

```python
import os
import sys
import subprocess

# Ensure Scripts directory is importable
scripts_dir = os.path.join(os.environ.get("OMC_APP_BUNDLE_PATH", ""), "Contents/Resources/Scripts")
if scripts_dir not in sys.path:
    sys.path.insert(0, scripts_dir)

import lib_myapp
```

This is useful for defining tool paths, control IDs, and reusable helper functions in one place — avoiding repetition across scripts.

## Reading Control Values

The Command Engine exports control values as environment variables. The same patterns from the [Shell Scripting Guide](omc_scripting_guide.md) apply — `os.environ.get()` is the Python equivalent:

```python
# Text field (id 4)
watch_pattern = os.environ.get("OMC_ACTIONUI_VIEW_4_VALUE", "")

# Toggle (id 2) — "true" for on, "false" for off
recursive = os.environ.get("OMC_ACTIONUI_VIEW_2_VALUE", "false") == "true"

# Text field (id 101)
name = os.environ.get("OMC_ACTIONUI_VIEW_101_VALUE", "")

# Table (id 1) column value (selected row)
selected_path = os.environ.get("OMC_ACTIONUI_TABLE_1_COLUMN_4_VALUE", "")

# File/folder chooser result
chosen = os.environ.get("OMC_DLG_CHOOSE_OBJECT_PATH", "")

# Input object path
obj_path = os.environ.get("OMC_OBJ_PATH", "")
```

## Updating UI Controls

Use `subprocess.run()` to invoke `omc_dialog_control`. Wrapping common operations in functions can keep your scripts readable:

```python
def set_value(control_id, value):
    subprocess.run([dialog_tool, dlg_guid, str(control_id), value])

def set_enabled(control_id, enabled):
    cmd = "omc_enable" if enabled else "omc_disable"
    subprocess.run([dialog_tool, dlg_guid, str(control_id), cmd])

def set_visible(control_id, visible):
    cmd = "omc_show" if visible else "omc_hide"
    subprocess.run([dialog_tool, dlg_guid, str(control_id), cmd])
```

Then in your scripts:

```python
set_value(STATUS_TEXT_ID, "Processing complete")
set_enabled(SAVE_BTN_ID, False)
set_visible(DETAIL_ROW_ID, True)
```

## Working with Tables

Tables expect tab-separated rows. Building the data in Python and piping it via stdin works well:

```python
# Set up table columns and widths
subprocess.run([dialog_tool, dlg_guid, "1", "omc_table_set_columns",
                "Time", "Type", "Event", "Path"])
subprocess.run([dialog_tool, dlg_guid, "1", "omc_table_set_column_widths",
                "120", "20", "20", "580"])

# Clear existing rows
subprocess.run([dialog_tool, dlg_guid, "1", "omc_table_remove_all_rows"])

# Add rows from data
rows = "\n".join(f"{name}\t{path}" for name, path in items)
subprocess.run([dialog_tool, dlg_guid, "1", "omc_table_add_rows_from_stdin"],
               input=rows, encoding="utf-8")
```

## Handling Table Selection

A common pattern is enabling or disabling action buttons based on whether a row is selected:

```python
has_selection = os.environ.get("OMC_ACTIONUI_TABLE_1_COLUMN_1_VALUE", "") != ""
enable_cmd = "omc_enable" if has_selection else "omc_disable"

for button_id in [REVEAL_BTN, INFO_BTN, COPY_BTN]:
    subprocess.run([dialog_tool, dlg_guid, str(button_id), enable_cmd])
```

## Working with Selected Rows

Column 0 is special — it returns all columns combined as a tab-separated string. For multi-row selections, values are newline-separated:

```python
# All columns for selected row(s)
selected_text = os.environ.get("OMC_ACTIONUI_TABLE_1_COLUMN_0_VALUE", "")

# A specific column for selected row(s)
file_paths = os.environ.get("OMC_ACTIONUI_TABLE_1_COLUMN_4_VALUE", "")

# Iterate over selected rows
for path in file_paths.strip().split('\n'):
    path = path.strip()
    if not path:
        continue
    # process each selected path
```

## Clipboard Operations

```python
text = os.environ.get("OMC_ACTIONUI_TABLE_1_COLUMN_0_VALUE", "")
env = os.environ.copy()
env["LANG"] = "en_US.UTF-8"
subprocess.run(["/usr/bin/pbcopy", "-pboard", "general"],
               input=text, encoding="utf-8", env=env)
```

Setting `LANG` to `en_US.UTF-8` helps ensure proper handling of special characters.

## Alert Dialogs

```python
alert_tool = os.path.join(omc_support, "alert")

# Simple alert
subprocess.run([alert_tool, "--level", "caution",
                "--title", "MyApp", "Something went wrong."])

# Alert with custom buttons
subprocess.run([alert_tool, "--level", "critical",
                "--title", "MyApp", "--ok", "OK",
                "File does not exist."])
```

## Chaining Commands

`omc_next_command` schedules another command to run after the current script finishes:

```python
next_cmd = os.path.join(omc_support, "omc_next_command")
cmd_guid = os.environ.get("OMC_CURRENT_COMMAND_GUID", "")

subprocess.run([next_cmd, cmd_guid, "MyApp.next.action"])
```

## Background Processes

For long-running tasks (like file monitoring), use `subprocess.Popen()` instead of `subprocess.run()` so the script can finish while the process continues:

```python
process = subprocess.Popen(args)
print(f"Started background process with PID: {process.pid}")
```

Keep in mind that background processes need explicit cleanup. A handler for `app.will.terminate` can take care of this:

```python
# app.will.terminate.py
import os
import subprocess

python_bin = os.path.join(
    os.environ.get("OMC_APP_BUNDLE_PATH", ""),
    "Contents", "Library", "Python", "bin", ""
)
subprocess.run(["/usr/bin/pkill", "-U", os.environ.get("USER", ""),
                "-f", f"{python_bin}.*"])
```

## File Operations

Python's standard library is well-suited for file operations that would otherwise require multiple shell tools:

```python
import os

# Check existence
if os.path.exists(path):
    ...

# Reveal in Finder
subprocess.run(["/usr/bin/open", "-R", path])

# Get file info
result = subprocess.run(["/usr/bin/stat", "-x", path],
                        capture_output=True, text=True)
print(result.stdout)

# Write to file
with open(save_path, "w", encoding="utf-8") as f:
    f.write(content)
```

## Installing Python Packages

Third-party packages can live in one of two places. **Prefer `Contents/Library/Packages/`**: it is on `PYTHONPATH`, it is kept separate from the standard library, and — unlike the runtime itself — AppletBuilder never overwrites it when it refreshes or upgrades the embedded Python. Modules installed *inside* `Contents/Library/Python/` are wiped whenever that runtime is replaced.

### Recommended: install into Contents/Library/Packages

Install with `pip --target`, pointing at the applet's `Packages/` directory:

```bash
APP="YourApp.app"
PY="$APP/Contents/Library/Python/bin/python3"
export PYTHONPYCACHEPREFIX="$TMPDIR/Pyc"
"$PY" -m pip install --target "$APP/Contents/Library/Packages" package_name
```

On an Apple Silicon Mac, build universal wheels so the applet also runs on Intel:

```bash
export ARCHFLAGS="-arch x86_64 -arch arm64"
arch -x86_64 "$PY" -m pip install --target "$APP/Contents/Library/Packages" \
    --force-reinstall --no-binary :all: package_name
```

`import package_name` then works directly, because the Command Engine puts `Packages/` on `PYTHONPATH`. A package that ships a command-line entry point (e.g. `watchmedo` from `watchdog`) installs its launcher into `Packages/bin/`, but you can also invoke it as a module — `"$PY" -m watchdog.watchmedo …` — which avoids depending on the launcher's location.

### Legacy: install into the embedded Python

The embedded distribution includes `pip`, so you *can* install straight into its `site-packages`:

```bash
cd YourApp.app/Contents/Library/Python/bin
export PYTHONPYCACHEPREFIX="$TMPDIR/Pyc"
./python3 -m pip install package_name
```

This works, but anything installed here is **destroyed when the runtime is replaced** — for example when AppletBuilder upgrades the applet's Python (the "Update Embedded Python" build option) or reinstalls a missing/broken runtime. Use `Packages/` for anything you want to survive a rebuild.

## Reducing Bundle Size: Thinning the Embedded Python

The embedded Python is a full, universal (arm64 + x86_64) distribution - roughly 60 MB+ - and a typical applet imports only a small slice of the standard library. The unused parts can be stripped, from the GUI or from a script.

Thinning is **analysis-driven and verified**, not a guess: it reads what your handler scripts import, loads those modules and records the closure that results (transitively, including C extensions and anything reached across a `subprocess`/bin-script boundary), removes the rest, then re-runs that workload to prove nothing needed was deleted - restoring automatically if it was. No handler script is executed by default; `--execute-entry-points` on the script front end runs them instead, which finds imports that only happen at runtime. It works in two phases with a reviewable, committable **plan** in between.

Three front doors, all running the same code - `thin_applet_python.py`, a front end over the reusable [Python-Embedding](https://github.com/abra-code/Python-Embedding) toolkit:

- **AppletBuilder's Build & Run pane** - the **Embedded Python Thinning** group.
- **`appletbuilder thin-python`** - the agent CLI.
- **`thin_applet_python.py`** in `AppletBuilder.app/Contents/Library/python_thinning` - the script itself, which is where the advanced options live.

AppletBuilder carries the whole toolkit in `Contents/Library/python_thinning`, so the button, the CLI and the script work with no Python-Embedding checkout on the machine.

### In AppletBuilder

Open the applet and use the **Embedded Python Thinning** group in the second column of the pane: tick what you want, click **Execute**.

| Write Thinning Plan | Apply Plan | Dry Run | What happens |
|:---:|:---:|:---:|--------------|
| x | | | Analyzes the applet and writes `<App>.thinning-plan.json` beside the bundle. The applet is never modified: the analysis clones it and runs only the clone. |
| | x | | Removes what the plan names from the applet's real interpreter, then verifies. Confirms first. |
| | x | x | Lists what that would remove, and what removing it would save: the interpreter's size now, the modules and megabytes the plan names, and the size it would leave. Removes nothing. |
| x | x | | Both, in one click - the shortcut for a distribution copy you have just made. Confirms first. |
| x | x | x | Writes a fresh plan, then lists what applying it would remove. |

Dry Run is enabled only while Apply Plan is ticked - there is no removal to preview otherwise - and the button is live only when at least one of the two is. The group is disabled entirely, with a note saying why, for an applet that bundles no Python.

The transcript streams into the Build & Run log, with the spinner and the verdict row, exactly like a build or a test run.

**Thinning is deliberately not part of Build.** Removing modules from an interpreter is not something a routine rebuild should do behind your back, and the plan half of the workflow exists so the removal can be reviewed before it happens.

**Usually you thin a distribution copy, not your working applet.** Write and review the plan against the development copy - planning cannot damage it - commit the plan next to it, then open the release copy in AppletBuilder and apply. Confirmation before an apply names the bundle it is about to rewrite.

**The pane's "Thin Universal Executables" choice is carried into the plan.** An applet sliced to arm64 has no use for the x86_64 half of its interpreter, and recording the arch *in* the plan keeps a later re-apply doing what the first one did. It is read when the plan is written, so changing the picker and clicking Apply Plan changes nothing - re-plan to change the architecture.

**Verification proves the plan against itself.** The workload it re-runs is the one recorded in the plan, so it catches a plan that removed more than that plan's own analysis needed - not a plan that was written for a different build of the applet, or before a handler grew a new import. After applying a plan you did not just write against that exact bundle, launch the applet once.

### Two optional files beside the bundle

| File | Purpose |
|------|---------|
| `<App>.thinning-plan.json` | The plan. Written by `plan`, read by `apply`, and meant to be committed next to the applet. |
| `<App>.thinning-keep.txt` | Force-keep list, one module name per line, picked up automatically when it exists. The escape hatch for a module no analysis can discover - one imported under a name built at runtime, or loaded by a plugin host. |

An `apply` looks for a plan in this order: the path you gave it, then beside the bundle, then the last plan AppletBuilder wrote for that applet (matched on its bundle identifier, so an unrelated applet of the same name cannot lend you its plan; it says so in the log, and copying that plan next to the bundle makes the run repeatable). That last fallback is what makes "plan on the development copy, apply on the release copy" work without hand-carrying the file.

### From the CLI

```bash
AB="OMC/Distribution/AppletBuilder.app/Contents/Resources/Agents/appletbuilder"

"$AB" thin-python plan       MyApp.app                 # writes MyApp.thinning-plan.json
"$AB" thin-python apply      MyApp.app --dry-run       # preview the removal
"$AB" thin-python apply      MyApp.app                 # remove, then verify
"$AB" thin-python plan-apply MyApp.app --thin arm64    # both, arm64 slice only
```

`--plan <file>` points at a plan elsewhere; `--skip-verify` turns off the re-run that restores a bad thin (rarely what you want). The verb is the confirmation - the CLI does not prompt.

### From the script, for the options a button cannot hold

```bash
THIN="/Applications/AppletBuilder.app/Contents/Library/python_thinning/thin_applet_python.py"

# 1) PLAN - trace the workload(s) and write a committable plan next to the bundle.
"$THIN" plan MyApp.app \
    --trace "MyApp.app/Contents/Resources/Scripts/MyApp.monitor.start.py" \
    --arch arm64                                  # writes MyApp.thinning-plan.json

# 2) APPLY - perform the removal recorded in the plan, then verify (restores on failure).
"$THIN" apply MyApp.app                            # add --dry-run to preview
```

The wrapper knows the Command Workshop layout, so it automatically thins `Contents/Library/Python`, uses `Contents/Resources/Scripts` as a coverage cross-check, and exports `PYTHONPATH=Contents/Library/Packages` while tracing and verifying - so modules you installed in `Packages/` import the same way they do at runtime. **`Packages/` is never thinned**: only the interpreter's own stdlib/`site-packages` are trimmed.

Key points:

- **Commit the plan.** `MyApp.thinning-plan.json` records module *names* plus options (arch, `include/`, bytecode). Review or hand-tweak `remove.modules`, commit it next to the app, and re-run `apply` any time - for example after AppletBuilder reinstalls a fresh, full Python (which wipes the previous thinning). `apply` resolves names against the *current* interpreter, so it re-thins correctly.
- **Scripts in the interpreter's `bin/` go too** (since 6.1.1): those of the removed packages, such as `pip3` and `uPip`, and `idle3`, `pydoc3` and `python3-config`. A script that a `--trace` runs stays. `"bin_scripts": false` in the plan's `remove` keeps them all.
- **Coverage is the rule.** Pass one `--trace` per distinct Python entry point your applet runs (each handler/command, not just the main one). The `--static` cross-check (automatic on the Scripts directory) warns when a handler imports something no trace exercised - heed it, or that module gets removed.
- **`--trace` is the command after `python3 -X importtime`** - pass the script/module + args, with no leading `python3`. For a module entry point use `--trace "-m package.module ..."`.

See the Python-Embedding README for the underlying `analyze_python_deps.py` / `thin_with_plan.sh` tools and the full methodology.

## Naming Conventions

Script files follow the same pattern as shell scripts — `AppName.area.action.py`, matching the `COMMAND_ID` in Command.json:

| File | COMMAND_ID |
|------|-----------|
| `MyApp.monitor.init.py` | `MyApp.monitor.init` |
| `MyApp.monitor.start.py` | `MyApp.monitor.start` |
| `MyApp.export.events.py` | `MyApp.export.events` |
| `lib_myapp.py` | *(shared module, not a command)* |

The Command Engine determines the interpreter from the file extension, so a command can be implemented as either `.sh` or `.py` — just provide one file with the matching name.

## Debugging

- **Print to stdout**: use `print()` statements. Hold the Control key when triggering a command to see output in a window, or temporarily set `EXECUTION_MODE=exe_script_file_with_output_window`. The window shows stdout only, so a traceback (which goes to stderr) does not appear there; to see it, put `sys.stderr = sys.stdout` at the top of the handler while debugging
- **Dump environment**: `for name in sorted(os.environ): print(f"{name} = {os.environ[name]}")`
- **Log to file**: `with open("/tmp/myapp_debug.log", "a") as f: f.write("checkpoint\n")`

## Related Documentation

- [Shell Scripting Guide](omc_scripting_guide.md) — Shell-specific patterns for Command Workshop applets
- [Command Workshop Command Reference](omc_command_reference.md) — the command file format (Command.json) and all configuration keys
- [Python Bridge Guide](omc_python_bridge_guide.md) — Reading an ActionUI window from a Python handler: the full `omc` module reference
- [Command Workshop Runtime Context Reference](omc_runtime_context_reference.md) — All environment variables and special words
- [omc_dialog_control](omc_dialog_control--help.md) — Full command reference for UI manipulation
- [omc_next_command](omc_next_command--help.md) — Command chaining
- [alert](alert--help.md) — Alert dialog tool
