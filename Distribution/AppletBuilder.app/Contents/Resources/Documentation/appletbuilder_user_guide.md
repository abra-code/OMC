# AppletBuilder User Guide

AppletBuilder (`Distribution/AppletBuilder.app`) is the GUI tool for creating and editing Command Workshop (formerly OMC) applets. It is itself a Command Workshop applet.

This guide describes the AppletBuilder UI workflows. It is intended for human users navigating the app. AI agents do the same work with the `appletbuilder` command line (`Contents/Resources/Agents/appletbuilder` in AppletBuilder.app) and by editing the applet's files.

## Creating a New Applet

Launch AppletBuilder and its **Welcome** window opens:

- **New Applet** opens the New Applet dialog, described below. **New** in the File menu opens the same dialog.
- **Clone...** makes a new applet as a copy of an existing one, with its own name and identifier.
- **Open...** opens an existing applet for editing. Dropping its `.app` onto AppletBuilder does the same, without the Welcome window.
- The list shows the applets you opened or made recently: double-click one to open it.

The window closes when an applet opens. **Welcome to AppletBuilder** in the File menu brings it back.

The New Applet dialog starts from a template:

| Template | What it creates |
|----------|----------------|
| `Empty` | Minimal bundle; shell main script; no dialog |
| `ActionUI Window` | ActionUI JSON dialog + init script; `ACTIONUI_WINDOW` in Command.json |
| `ActionUI Web` | ActionUI dialog with embedded WebView |

Fields: **Name** (becomes the executable name, COMMAND_ID prefix, and script prefix), **Bundle ID**, optional icon (an Icon Composer `.icon` gives the applet both its macOS and its Linux icon, see [The icon](command_workshop_on_linux.md#the-icon)), Python toggle (installs embedded Python distribution).

AppletBuilder copies the template, renames all files to match the applet name, installs `Command.framework`, codesigns the bundle, and opens the project editor.

## Installing the Agent Skill

AppletBuilder carries the agent skill: instructions that teach a coding agent how applets are made (the command file, scripts, ActionUI windows and the `appletbuilder` command line). **Install Agent Skill...** in the Help menu, or **Install...** in the Agent Skill area at the bottom of the Welcome window, opens a dialog that installs it:

| Install for | Where it goes |
|---|---|
| Claude Code | `~/.claude/skills/command-workshop/`, where every project finds it |
| Another agent | `command-workshop/` in a folder you choose, where your agent looks for skills; the full skill is for capable models, the short one for smaller ones |

Either way the skill is a folder: its SKILL.md refers to the `docs/` and `scripts/` beside it, which are copies of AppletBuilder's documentation and its command file verifier, so the skill keeps working when AppletBuilder moves. The skill has the version of the Command Workshop release it came with. When a skill is already there, the dialog says which version and asks before replacing it. A folder of yours that has the skill's name but no SKILL.md is left alone, and nothing is installed. Before 6.0 the skill was called `omc`: installing removes a skill of that name beside the new one (a folder or link whose SKILL.md says `name: omc`; a link goes, what it points to stays). Once the skill is installed the dialog closes and a notification says where it went; Claude Code finds it in its next session. Installing again after updating AppletBuilder refreshes it. The Welcome window says whether Claude Code has the skill, and when this AppletBuilder carries a different version.

## Project Editor Tabs

**General** — Applet name, bundle ID, version, minimum OS, icon. Choosing an icon also writes the Linux one, an SVG or a PNG in `Resources`; Build does not, so choose the icon again for an applet that has none for Linux (see [The icon](command_workshop_on_linux.md#the-icon)). Add or edit System Services. Save writes to `Info.plist`. **Allow plain http pages in web views** (macOS) decides whether the applet's web views load `http:` pages: off, as in every applet made from a template (a clone keeps its source's setting), they load `https:` pages, local files and pages served by the same Mac (`http://localhost`); on, they also load plain http from anywhere, which anyone on the network path can read and change, so turn it on only for an applet that has to show such a page. It is the App Transport Security key `NSAllowsArbitraryLoadsInWebContent` in `Info.plist`; an applet made from a template before this checkbox existed has the key, and shows the checkbox on.

**Build & Run** — The applet's Command Engine version (its Command.framework, with the version a build would update it to when AppletBuilder's is newer; an applet built before 6.0 carries Abracode.framework, which its next build replaces with Command.framework and a new executable), codesign identity picker + build log, the buttons that act on the applet (**Build**, **Run**, **Test**, **Integration Test**, and **Show**, which reveals it in the Finder), and, in the second column, the embedded Python version above an **Embedded Python Thinning** group.

**Trust & Build** (macOS, for a downloaded applet) - Run, Test, Integration Test and the thinning group's Execute run the applet's own scripts with your rights. Build does not run them (it checks their syntax; for an applet with an embedded Python it starts that interpreter once to read its version), but it removes the quarantine extended attribute (`com.apple.quarantine`) that makes macOS check an applet before its first launch, signs the applet with the identity chosen in the pane, and registers it, so after a build it starts unchecked. For an applet made on this Mac nothing is asked and nothing in the pane differs. An applet that carries the quarantine attribute (on its folder or its executable) and is notarized by Apple, with nothing changed since it was signed, has passed the check macOS makes before a first launch: it is trusted without a question. AppletBuilder looks for Apple's notarization ticket on this Mac only (stapled to the applet, or already held by macOS) and does not go to the network, so it asks about a notarized applet whose ticket is not here. It also asks when a Tests folder sits beside the applet: Test and Integration Test run the scripts in it, and no signature covers them. For any other applet that carries the attribute, AppletBuilder asks once, before it first opens the project, whether you trust it. The project opens whatever you answer, and you can read and edit it. Until it is trusted, Run, Test, Integration Test and Execute are disabled, the line under the buttons says why, and the Build button is red and reads **Trust & Build**: choosing it is the answer, and the build goes on. **Force Update Binaries** starts ticked for such an applet, so that build replaces the engine and the executable the applet came with by AppletBuilder's own; helper programs and an embedded Python that it brought stay as they came. The build removes the attribute, the button reads Build again, and there is nothing left to decide. The answer is remembered for the applet at that path as that download: it follows the applet when you rename it in General, and a later download put in its place is asked about again. A clone of a downloaded applet that is not trusted keeps the quarantine attribute, so you are asked about it too. The `appletbuilder` command line does not ask: running it on an applet is the decision. On Linux there is no quarantine attribute and no notarization, so AppletBuilder cannot tell a downloaded applet from one made on this machine: nothing is asked, nothing in the pane differs, and every action is available. Look at a downloaded applet's scripts yourself before you run or test it there.

Click **Build** to validate the project (Info.plist, Command.json, scripts, ActionUI JSON) and then sign the applet; required after editing scripts or binaries. Validation errors halt the build before signing; warnings are reported and can be made blocking via the "Treat Validation Warnings As Errors" toggle. A failed architecture slice halts it too - if "Thin Universal Executables" is set and a binary cannot be sliced to that architecture, the build stops rather than signing an applet that still carries the architecture you asked to drop, and the log says the bundle was modified and left unsigned. Other options: "Force Update Binaries" re-copies the framework/executable even when unchanged (a bundle copied from the other system, macOS or Linux, gets this system's engine, executable and embedded Python without it); "Thin Universal Executables" slices the binaries (and embedded Python) to a single architecture; "Update Embedded Python" allows replacing the applet's working embedded Python with AppletBuilder's runtime (off by default — it overwrites `Contents/Library/Python` wholesale and wipes anything pip-installed into its `site-packages`; a missing or broken runtime is always installed regardless). Install third-party modules into `Contents/Library/Packages` so they survive Python upgrades.

Click **Test** to run the applet's `omctest` suite — every `*.test.sh` in the `Tests/` directory **next to** the `.app`. The bundle is validated first (a bash 4-ism or a dangling `COMMAND_ID` is named in one line here instead of surfacing as a baffling mid-test handler failure), then each test file runs in its own simulated Command Engine environment; the whole transcript streams into the same log as the build. This is the GUI equivalent of `appletbuilder test <App.app>`. Applets with no `Tests/` directory get a one-line note in the log — see the [omctest guide](omctest_guide.md) for how to write a suite. Build does not run tests, deliberately: an applet whose tests are momentarily red still has to be re-signable mid-refactor. For the scripted "only sign a green build" flow, use `appletbuilder build <App.app> --test`.

Click **Integration Test** to run the applet's integration tests - every `*.itest.sh` in the same `Tests/` directory - against the real applet, in place: each file gets a fresh process of the applet, launched for the test, and drives it over its bridge (runs its commands, reads and sets its controls, answers its file panels and alerts). The bundle is validated first, as for Test, and the transcript streams into the same log. This is the GUI equivalent of `appletbuilder itest <App.app>`. The applet's windows open and take the focus while it runs, and a run can take minutes, which is why it is a button of its own. The engine allows a test launch only for an applet signed to run locally (ad hoc, or a development certificate), never one signed for distribution or with the hardened runtime, so build with "Sign to Run Locally (ad-hoc)" first; the log says so when the signature is the reason. If the applet is already running, from Run or from another copy of it, AppletBuilder asks whether to quit it first (as its Quit menu item would, so it may ask about unsaved work) or cancel; the tests never run beside it, since both copies would share its preferences. See the [omcitest guide](omcitest_guide.md) for how to write these tests.

Use the **Embedded Python Thinning** group, in the second column of the pane, to strip the unused parts of the applet's embedded Python - a full universal distribution of some 60 MB, of which a typical applet imports a small slice. Two checkboxes say what its **Execute** button does and a third qualifies them: **Write Thinning Plan** analyzes the applet and writes `<App>.thinning-plan.json` next to the bundle without touching the applet (the analysis runs on a clone); **Apply Plan** removes what the plan names from the real interpreter and then verifies against the workload the plan recorded, restoring automatically if that workload breaks; **Dry Run** turns an apply into a listing of what it would remove, ending in a summary of the sizes involved - the embedded Python as it stands, what the plan's modules occupy, and what would be left. Ticking both boxes plans and applies in one click - the shortcut for a distribution copy you have just made. Dry Run is available only while Apply Plan is ticked, and the button is live only when there is something for it to do. Everything that removes modules asks for confirmation first, naming the applet and the plan, and the transcript streams into the same log as a build.

The whole group is disabled, with a note saying so, for an applet that bundles no Python - there is nothing to thin. A build can install a runtime into an applet with Python handlers that had none, so the group is re-checked after every build.

The usual flow is to write and review the plan against your development copy - planning cannot damage it - commit the plan beside the applet, then open the release copy and apply. An apply with no plan beside the bundle falls back to the last plan AppletBuilder wrote for that applet - matched on its bundle identifier, so another applet of the same name cannot lend you its plan - and says so in the log; since verification only re-runs what that plan recorded, launch the applet once after applying a plan written against a different build. AppletBuilder will not apply a plan to itself - the thinning runs under its own interpreter - nor one whose `Packages` section names a directory in another bundle. The "Thin Universal Executables" choice is carried into the plan, so an applet sliced to one architecture gets an interpreter sliced the same way. Thinning is deliberately not part of Build. The CLI equivalent is `appletbuilder thin-python plan|apply|plan-apply <App.app>`; `Documentation/omc_python_scripting_guide.md` has the full workflow, including the optional `<App>.thinning-keep.txt` force-keep list.

**Commands** — Table of the commands in `Command.json` (or a legacy `Command.plist`). Right panel: the selected command as text to edit, a JSON object (an XML `<dict>` for a legacy `Command.plist`). Buttons:
- **Validate** — checks the syntax (Python's `json.tool` for JSON, `plutil -lint` for a plist), then runs the Python command verifier (`Contents/Library/command_verifier/validate_command_plist.py`): key/type/enum/required checks, conditional rules (e.g. `CUSTOM_*` need `WINDOW_TYPE=custom`), deprecated/removed keys (`NIB_DIALOG` is reported as no longer supported, a warning), and Layer-2 bundle cross-references (script files, `JSON_NAME` resources, subcommand IDs, a command whose script does not exist, duplicate `COMMAND_ID`s, and every `actionID` in the bundle's JSON UI documents).
- **Save** — writes to the command file
- external editor

**Scripts** — Table of files in `Scripts/`. Right panel: text editor. Buttons: Save, external editor, reveal in Finder.

**UI Files** — Table of ActionUI JSON files (`.json` in `Base.lproj/` and `Resources/`). Right panel: text editor. Buttons:
- **Validate** — runs the Python ActionUI verifier (`Contents/Library/actionui_verifier/validate_actionui.py`)
- **Preview** — opens the view in ActionUIViewer, as a live window you can click through. (The agent CLI's `appletbuilder preview` renders the same view off screen to a PNG instead, so it shows no window and works with the screen locked.)
- **Prettify** — formats JSON
- **Save** — writes to disk
- **Edit** — opens in external editor

The Element picker (below the text, at the right) shows the ActionUI JSON template of the element you pick in a window, to copy from and paste into your file. Its ids already come after the largest id in the file you are editing, so it can be pasted in as it is. The View entry shows the properties every element accepts.

**The executable's own identity.** Every signing (New Applet and Build) first gives the applet's executable in `Contents/MacOS` a Mach-O UUID of its own, derived from the bundle identifier. The executable is a copy of AppletBuilder's, and macOS identifies a program by that UUID for Local Network privacy: with one UUID in every applet, the "find devices on local networks" prompt and the row in System Settings > Privacy & Security > Local Network name whichever applet the Mac saw first, and one answer applies to all of them. The UUID depends only on the bundle identifier, so it is the same after every build and engine update and the user is not asked again; changing the bundle identifier makes the applet a new program to macOS. `Command.framework` is not changed. An applet that reaches the local network (or starts a tool that does) should also carry `NSLocalNetworkUsageDescription` in its Info.plist, the sentence macOS shows in the prompt. An applet built before this change keeps the shared UUID until it is built again. `Scripts/macho_set_uuid.py --show <executable>` in AppletBuilder prints the UUIDs.

## Common Workflows

**Add a command**: Commands tab → `+` → New Command dialog (Name, COMMAND_ID, execution mode, activation mode, script type) → Create. AppletBuilder appends the entry to `Command.json` and creates the matching script file in `Scripts/`.

**Edit a script**: Scripts tab → select file → edit in panel → Save.

**Edit ActionUI JSON**: UI Files tab → select file → edit → Validate → Preview → Save.

**Reload**: The reload button (↻) in the Scripts and UI Files tabs re-reads the file from disk, discarding unsaved edits.

## What AppletBuilder Cannot Do

AppletBuilder does not edit `Info.plist` directly beyond the General tab fields. For adding custom `NSDocumentTypes`, or URL schemes, edit `Info.plist` manually using Xcode or `plutil`. Keep `Info.plist` an XML property list: on Linux the file manager plug-ins read it with an XML parser (for the icon of their Launch item) and cannot read a binary one. Build rewrites a binary `Info.plist` as XML; `plutil -convert xml1 Info.plist` does the same by hand. A new applet gets one URL scheme derived from its name; a link can run only the commands that set `URL_INVOCABLE` (see "Opening the Applet with a URL" in [Building Command Workshop Applets](building_omc_applet.md)).
