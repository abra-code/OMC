---
id: validation
level: 1
flavors: [claude, capable, lite]
---

## Validating Command.json

After creating or editing a command manifest, validate it before building. The verifier also reads a legacy `Command.plist` (by extension):

```bash
python3 Skill/scripts/validate_command_plist.py <App.app | Command.json | Command.plist>
```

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
