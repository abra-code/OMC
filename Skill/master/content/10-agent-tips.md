---
id: agent-tips
level: 1
flavors: [claude, capable, lite]
---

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
