---
id: appletbuilder
level: 1
flavors: [claude, capable, lite]
---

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

| Command | Does |
|---------|------|
| `create (--template <name|path> \| --clone <App.app>) --name <N> --dest <dir> [--bundle-id <id>] [--python] [--icon <name|path>]` | Copy a template (or clone an applet), rename it, install the framework/executable (and Python if `--python`), set the icon, and codesign. Prints the new `.app` path. |
| `validate <App.app \| Command.json \| UI.json \| script>` | Auto-detects the target and runs the matching validator(s). For a bundle: `Info.plist` + command manifest (Layer 1/2) + every script + every ActionUI JSON. |
| `build <App.app> [--identity <id>] [--thin arm64\|x86_64\|none] [--test] [--warnings-as-errors] [--update-python] [--force]` | Full validation, then refresh framework/executable (newer version auto-copies; `--force` re-copies even when unchanged), thin, and codesign. Halts before signing on validation errors, and on a failed architecture slice when `--thin` was asked for (the bundle is then modified and unsigned). Independently, a working embedded Python is left untouched unless `--update-python` is given; a missing/broken runtime is always installed. Replacing the runtime wipes anything pip-installed into its `site-packages` — install deps into `Contents/Library/Packages` (on `PYTHONPATH`) so they survive. `--test` runs the applet's test suite after the refresh and before signing, halting on failure. |
| `test <App.app> [--tests <dir>] [--filter <glob>] [--verbose] [--keep-scratch] [--list]` | Run the applet's `Tests/*.test.sh` against a mock Command Engine environment: real handlers, stubbed `alert`, a recording `omc_dialog_control` you can assert against. Validates the bundle first. Detail to stderr, `omctest: N passed, M failed, K files` to stdout. See `docs/omctest_guide.md`. |
| `thin-python plan\|apply\|plan-apply <App.app> [--plan <file>] [--dry-run] [--skip-verify] [--thin arm64\|x86_64\|none]` | Closure-thin the applet's embedded Python. `plan` analyzes the applet on a clone and writes a committable `<App>.thinning-plan.json` beside the bundle, modifying nothing; `apply` removes what the plan names from the real interpreter and verifies, restoring on failure (`--dry-run` previews, on `apply` and `plan-apply`). Without `--plan`: beside the bundle, else the last plan written for that applet (matched on its bundle identifier). An optional `<App>.thinning-keep.txt` force-keep list is picked up automatically. GUI equivalent: the Embedded Python Thinning group in Build & Run (Write Thinning Plan / Apply Plan / Dry Run, then Execute), disabled for an applet that bundles no Python. See `docs/omc_python_scripting_guide.md`. |
| `prettify <file.json> [--stdout]` | Reformat JSON in place (or to stdout). |
| `preview <UI.json> [--screenshot <out.png>] [--show-window]` | Render an ActionUI view to a PNG and print its path (read the PNG to inspect the layout); a `MainMenu.json` menu-bar doc prints a text summary instead. Renders off screen by default, so no window appears and a locked screen is fine; `--show-window` asks for the old on-screen capture. Still needs a logged-in GUI session. |
| `list-templates` / `list-icons` | Names for `--template` / `--icon`. |

Example — create a Python applet, then validate and build it:

```bash
AB="Distribution/AppletBuilder.app/Contents/Resources/Agents/appletbuilder"
NEWAPP=$("$AB" create --template "ActionUI Window" --name MyApp --dest ~/Desktop --python --icon Bolt)
"$AB" validate "$NEWAPP"
"$AB" build "$NEWAPP" --thin arm64
```

Full reference: `Distribution/AppletBuilder.app/Contents/Resources/Agents/README.md`.

### Templates

| Template | Use when |
|----------|----------|
| `Empty` | Minimal bundle; no dialog |
| `ActionUI Window` | ActionUI JSON dialog (recommended for version 5.0+) |
| `ActionUI Web` | ActionUI dialog with embedded WebView |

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
