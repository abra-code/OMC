# AppletBuilder test suite

AppletBuilder is an OMC applet, so all of its logic lives in handler scripts under
`AppletBuilder.app/Contents/Resources/Scripts/`. This suite runs those handlers
headlessly through `omctest`, the harness AppletBuilder itself ships.

    appletbuilder test Distribution/AppletBuilder.app

or the **Test** button in AppletBuilder's own Build & Run pane, with AppletBuilder
open as a project in itself. `Documentation/omctest_guide.md` is the reference for
writing the files; this README is the map of what AppletBuilder does and how much
of it is covered.

Current state: **724 checks across 7 files, all passing** when run on a copy of
the bundle (the self-guard checks of `50-thin-python` fail on the bundle in place
in the repository; fewer where `defaults` cannot reach cfprefsd - see section 4 -
which skips two sections and says so).

---

## 1. What AppletBuilder is, structurally

| Piece | Where | What it is |
|---|---|---|
| 91 commands | `Resources/Command.json` | one per UI action, dispatched by `COMMAND_ID` |
| 110 handler scripts | `Resources/Scripts/` | the actual logic, one file per command plus 9 shared libs |
| 14 window documents | `Resources/Base.lproj/*.json` | ActionUI windows, sheets and the menu bar |
| 3 applet templates | `Resources/Templates/*.applet` | what "New Applet" copies from |
| 2 verifiers | `Contents/Library/{command,actionui}_verifier/` | Python schema validators |
| ActionUI verifier (Swift) | `Contents/Helpers/actionui-verify` | preferred over the Python ActionUI verifier, which is the fallback; reads its `schemas/` |
| agent CLI | `Resources/Agents/appletbuilder` | `create`/`validate`/`build`/`test`/`prettify`/`preview` |
| the harness | `Resources/Agents/omctest.sh` | shipped here, used by every OMC applet |

The shared libraries are where the reusable logic is, and where most of the value
of testing is concentrated:

| Lib | Responsibility |
|---|---|
| `lib.common.sh` | view ids, per-window state keys, UI setters, the `ab_log`/`ab_report`/`ab_confirm` reporting indirection |
| `lib.build.sh` | the whole build pipeline: validate, framework/Python refresh, thin, junk sweep, codesign, run tests |
| `lib.create.sh` | New Applet: copy a template, rename everything in it, install binaries and icon |
| `lib.validate.sh` | script/command/ActionUI validation |
| `lib.plist.sh` | Info.plist and Command.json read/write/edit |
| `lib.tables.sh` | the three list views |
| `lib.prefs.sh` | two user settings in a `defaults` domain |
| `lib.errors.sh`, `lib.help.sh` | error/reference output windows, Markdown-to-HTML help cache |

**The reporting indirection is the key design fact for testing.** Pipeline code
never touches the UI directly: it calls `ab_log`, `ab_report` and `ab_confirm`,
which the GUI handlers override and the CLI leaves pointing at stderr. That is why
a build phase can be tested by reading its transcript instead of a window
(`ab_call_log` in `lib.test.appletbuilder.sh`).

---

## 2. Functional areas, and coverage

| # | Area | Handlers | Covered by | State |
|---|---|---|---|---|
| A | Dispatch and project lifecycle | `main`, `project*`, `save`, `reveal` | `10-project` | good |
| B | General tab / Info.plist identity | `general.*` (7) | `10-project` | good |
| C | The three editors: UI Files, Scripts, Commands | `uifiles.*` (15), `scripts.*` (12), `commands.*` (14) | `20-editors` | good |
| D | Validation | `lib.validate.sh`, `*.validate` | `30-validation` | good |
| E | Build hygiene and the junk sweep | `clean_build_junk`, `validate_project` | `40-build-hygiene` | good |
| F | Agent CLI | `Agents/appletbuilder` | `30-validation` s13 | smoke only |
| G | New Applet creation | `new.*` (10), `lib.create.sh` | - | **not covered** |
| H | Services (NSServices) editing | `services.*` (5) | partial (picker feed only) | **thin** |
| I | Build pipeline proper | `build`, `run`, `buildrun.loaded` | - | **not covered** |
| J | Help viewer | `help.*` (10), `lib.help.sh` | - | **not covered** |
| K | Settings | `settings.*` (3) | - | **not covered** |
| L | Error, reference and template windows | `show.errors`, `show.reference`, `show.template` | indirectly, via `chain_asked` | thin |
| M | Embedded-Python thinning | `thin.python`, `applet_thin_python` | `50-thin-python` | good |
| N | Linux PNG icon | `icon_png.py` | `60-icon-png` | good |
| O | Install Agent Skill | `skill.*` (5), `lib.skill.sh`, `install_agent_skill.py` | `70-agent-skill` | good |

### What each test file establishes

**`10-project.test.sh`** (67 checks) - the path before anything else. `main` routes
a dropped `.app` to the project window and anything else to New Applet, and refuses
a directory named `.app` with no `Info.plist`. `project.init` and `general.loaded`
both claim the applet from the hand-off pasteboard (they race, and either can win).
The General tab shows the applet's identity and feeds the Services command picker.
Renaming derives a bundle id, writes it through to the plist, and is a no-op when
the name has not actually changed. `cleanup_state` clears every key, not just the
path.

**`20-editors.test.sh`** (161 checks) - the same machine three times over: a table,
a detail pane, a dirty flag, a fingerprint of the file as loaded, and a three-way
alert when the file changed underneath. All three branches of that alert are
exercised, because that is where a wrong answer silently destroys a user's work:
Save Anyway overwrites, Reload from Disk keeps the disk copy and does not write,
Cancel leaves both copies alone and keeps the document dirty. Also: the UI Files
table excludes the command manifest, a `.nib` left from before 6.0 gets only the buttons that apply to
it and says it is unused, Prettify and Validate report through the error window, the Commands tab edits
one manifest entry in place, invalid JSON never reaches the manifest, and the Element picker shows a template (its ids moved to the next free ones) in its window and puts nothing on the clipboard. Two sections guard things a handler
test cannot reach on its own: that a manifest save leaves the file's permissions
alone, and that every `mktemp` template in the shipped bundle - handlers, agent
CLI, helpers and the applet templates themselves - ends in its `X`s.

**`30-validation.test.sh`** (159 checks) - the gate every build passes through.
Scripts are checked with the shell OMC would actually run them with, so bash-only
syntax in a `.sh` file is an error with an explanation. The bash-4 heuristic scanner
is checked construct by construct, along with both of its escape hatches (comments,
`bash4-ok`) and a positive control that the same line unexempted still fires. Three
of its rules provably cannot fire and the file pins down why. Also: manifest and
ActionUI validation, `Command.json`-over-`Command.plist` resolution, framework
version comparison (including `5.10` above `5.9`), and unique command id generation.
Section 13b covers the CLI's argument surface, where the failure is a hang rather
than a wrong answer: `shift 2` with one argument left shifts nothing and returns
non-zero, so an option arriving as the last argv token spins the parser forever at
100% CPU. Every command that takes an option value is checked, under a hard time
cap - without one, a regression would hang the suite instead of failing it.

**`40-build-hygiene.test.sh`** (76 checks) - what the build refuses to ship.
`clean_build_junk` is the last thing between a working tree and a signed artifact,
and the property under test is that it is **loud**: it names what it removed, names
config directories individually rather than folding them into a count, reports a
repository inside the bundle and never deletes it, sweeps a symlink wearing a junk
name without touching its target, and escalates junk that survived. Profiling
droppings are a validation warning that names the file rather than a silent delete,
because the file is evidence of its own cause.

Section 9 covers the other end of the same problem: keeping junk from being
created at all. Running a bundled verifier, or opening Help, imports a Python
package that lives inside the app, and Python caches bytecode next to whatever it
imports - so a single `validate` once left 14 `__pycache__` directories inside
`AppletBuilder.app`, only two of them visible to `git status`. `lib.common.sh`
now exports `PYTHONPYCACHEPREFIX` outside the bundle, and the section checks the
outcome (all three importers leave nothing behind) as well as the seam (an
inherited prefix is never overruled, which is what omctest's own isolation rests
on). Every check strips `PYTHONPYCACHEPREFIX` from the child first: the harness
exports its own, and would otherwise answer for the applet.

**`50-thin-python.test.sh`** (177 checks) - Python thinning, from the
arguments up. The analysis it drives is Python-Embedding's and is tested there;
what belongs here is every decision AppletBuilder makes around it, so the front
end is named through `AB_THIN_PYTHON_TOOL` and pointed at
`helpers/thin_recorder.py`, which records its argv and honors the one part of
the real contract the phase leans on - a successful `plan` leaves a plan file.
Running the real thing would cost minutes and an applet with a working 60 MB
interpreter per case, and would prove nothing about the applet's own logic.

The properties pinned: an applet with no embedded Python is refused by reason
rather than by a path three directories deep; the plan lands beside the bundle;
the pane's architecture choice and an optional `<App>.thinning-keep.txt` reach
the front end, and only when they should; all three plan-resolution routes
(explicit, beside the bundle, and the plan remembered for that applet, matched on its bundle identifier,
after it was copied elsewhere) behave, including a remembered path whose file has
since been deleted; both answers to the confirmation, because "nothing ran" alone
would pass for a handler that never got as far as asking; plan-and-apply ordering,
and a failed plan stopping before the apply - which is the case the ordering
exists for, since an apply after a failed plan would remove whatever some older
file named. Sections 12 to 12h drive the pane itself: that the thinning group's three
checkboxes are a product and every combination lands on the action it reads as,
that neither box ticked runs nothing and says what to tick, that Dry Run follows
Apply Plan (and is cleared on the way down, so re-ticking Apply cannot silently
turn a real run into a preview), that the group is disabled with a note for an
applet bundling no Python - and left alone when no project is open, which is a
different claim - and that the log, verdict row and buttons all end up where a
user would expect. Section 12g is static and crosses the one hop nothing else
checks: that the checkboxes name their handler through `actionID`, the property a
Toggle reads on a change. Slider, TextField, DatePicker and others do fire
`valueChangeActionID`; a Toggle does not, and ActionUI accepts the property on
any view, so a
checkbox wired that way parses, validates, resolves to a real `COMMAND_ID` - and
never calls it. Section 12h covers what a run does to the group: the checkboxes
are disabled with the buttons (leaving them live let a click mid-apply re-arm
Execute through the changed handler, and a second thinning would share one
`.thinbak` with the first), and the end of a run restores Dry Run and Execute
from the boxes rather than flat, so a build cannot revive Execute on a pane where
both boxes are clear.

Several sections exist because two rounds of independent review found what they
now pin: a plan path built
from a relative applet argument (`cd MyDir && appletbuilder thin-python plan
MyApp.app`) used to be recorded relative and resolved later against a different
working directory; a plan whose `packages.dir` points into another bundle would
have had the applier delete from *that* bundle; AppletBuilder would apply a plan
to itself, deleting modules out from under the interpreter running the thinning;
and a guard that reported without logging left the previous run's transcript in
the pane under a red verdict. The second round found two holes the first round's
fixes had opened: an exported `CDPATH` redirected every `cd` used to resolve
those paths - defeating the self-thinning guard outright - and the Packages
check treated an answer it could not parse as permission. Section 2c and section
6d are those, and 6c now carries the control that keeps the classifier from
refusing everything. Section 13 covers the CLI's own surface, including
that `--dry-run` on a verb that removes nothing is a usage error rather than a
silent no-op.

The remembered-plan section is guarded by `ab_prefs_usable`: that record lives in
a `defaults` domain, and cfprefsd is unreachable from a sandboxed run, where
`defaults write` exits 0 having written nothing.

**`60-icon-png.test.sh`** (5 checks) - the PNG icon a Linux applet carries,
which the build writes from the applet's .icns with `icon_png.py`. Linux icon
themes stop at 512 pixels, so the PNG is the largest image of at most 512, else
the smallest larger one; an .icns with no PNG is refused and nothing is written.
`helpers/make_icns.py` writes the fixtures: each entry a PNG signature and IHDR
with its size, tagged so a check can tell which entry was copied.

**`70-agent-skill.test.sh`** (79 checks) - Install Agent Skill: the dialog's
controls for each target, the folder chooser (and its Cancel), installing for
Claude Code into the test file's own home (the dialog closes and a notification
says where), the question before replacing an installed skill (Cancel keeps it
and the dialog, Replace leaves one whole skill), removing the skill under its
earlier name `omc` (a link to it goes, what it points to stays; another tool's `omc` stays), the folder form
for another agent, folders named like the skill that are not one (kept, with a
reason), a link to a skill (replaced, never followed), and the Welcome window's
Agent Skill line.

---

## 3. Known gaps, and why

**New Applet creation (area G) is the largest.** `applet_create_from_template`
calls `xcrun actool`, `xcrun ibtool` and `lsregister` by absolute path, and OMC
convention means those cannot be intercepted through `$OMC_OMC_SUPPORT_PATH`. The
guide's answer is a convention in the applet, not a mechanism in the harness: route
them through overridable variables (`AB_ACTOOL_TOOL`, `AB_IBTOOL_TOOL`) the way
`$python3` already is. Until then, the parts of the pipeline that do not need them
(name and bundle-id derivation, the Python-vs-shell main script choice, clone
detection, icon cleanup) are testable and the parts that do are not.

**The build pipeline proper (area I)** ends in `codesign_applet.sh`. Signing is
safe to run for real but slow and identity-dependent; the phases before it are
already covered through `40-build-hygiene`.

**The help viewer (area J)** renders Markdown into a WebView. The conversion is
testable (`ensure_help_docs_converted` is a staleness check over mtimes); the
viewer is not.

**Nothing here tests the engine.** The harness simulates the documented contract in
`omc_runtime_context_reference.md`. It also never synthesizes UI events, so a
typo'd `actionID` is invisible to these tests - `appletbuilder validate` is what
catches that, and it runs first on every `test` invocation.

---

## 4. Three things specific to testing this applet

**Its documents are other applets.** Fixtures are whole `.app` bundles, built at run
time by `ab_make_project` from the templates the bundle already ships. Nothing
binary is committed, and the fixtures cannot drift from what New Applet produces.
`ab_make_project` sweeps junk out of the copy, so a `.DS_Store` or a `__pycache__`
sitting in the developer's template tree cannot make a test non-deterministic.

**It keeps two settings in a `defaults` DOMAIN.** cfprefsd keys the user domain by
uid rather than by `$HOME`, so no test run can isolate it - omctest reports the
construct at the start of every run. `lib.prefs.sh` therefore reads its domain from
`AB_PREFS_DOMAIN`, and `ab_prefs_isolate` points that at a plist inside the
per-file fake home. `defaults` accepts a path in place of a domain, so the same code
runs against a file that dies with the scratch.

`defaults` is fussy about the path in two ways that both fail SILENTLY - it exits
0 having written nothing:

- **It will not write through a symlink.** `$TMPDIR` lives under `/var`, which is
  a symlink to `/private/var`, so the isolated domain has to be the physical path.
  `ab_prefs_isolate` resolves it with `pwd -P`.
- **It cannot reach cfprefsd from a sandbox** that has no access to the Mach
  service.

Either one would leave every preferences assertion quietly describing the built-in
fallback instead of a stored value. Two things guard against that: `ab_prefs_usable`
probes for a working `defaults` and `ab_skip_section` says so out loud when there
is not one, and section 14 of `10-project.test.sh` asserts `check_exists` on the
isolated file itself. The `check_exists` is what actually caught the symlink case.

**Do not mutation-test the seam by reverting `lib.prefs.sh` without protection.**
With the seam gone the suite writes `BundleIDPrefix` and `ExternalEditor` into the
real `com.abracode.applet-builder` domain - which is the hazard the seam exists to
prevent, so it is working as designed, but the keys have to be deleted afterwards.

**Compare paths as paths.** macOS hands an app a `TMPDIR` with a trailing slash, so
the harness scratch carries an interior `//` that any code doing `cd`/`pwd` removes.
Two spellings of the same directory can coexist inside one run.

---

## 5. Adding to the suite

Files run in lexical order, each in its own environment; no registration step.
Name them `NN-topic.test.sh`. Put AppletBuilder-specific vocabulary in
`lib.test.appletbuilder.sh` rather than in a file - it already provides:

| Helper | Use |
|---|---|
| `ab_make_project <Name> [template]` | build a fixture applet in `$OMCTEST_WORK` |
| `ab_add_executable <app>` | give it a `Contents/MacOS/<exe>` |
| `ab_open_project <path>` | what `project.init` would have recorded |
| `ab_pb_get` / `ab_pb_set <PB_KEY>` | the applet's per-window state |
| `ab_reset_state` | clear every key it keeps, not just the path |
| `ab_call <lib> <fn> [args]` | call a library function directly |
| `ab_call_rc` / `ab_call_out` / `ab_call_log` | its exit code / a global it set / what it reported |
| `ab_py <module> <expr> [args]` | evaluate against a Python helper module |
| `ab_cli <args>` | the agent CLI |
| `ab_prefs_usable` | whether `defaults` can actually write here (see section 4) |
| `ab_skip_section <why>` | print a greppable SKIP line when a precondition is absent |

`AB_STATE_KEYS` holds every per-window key the applet keeps, imported from
`lib.common.sh` rather than listed here, so a key added to the applet is reset
and asserted on without anyone remembering to update the suite.
| `ab_command_file <app>` | the manifest the applet would resolve |

**Before believing a new check, break the thing it names and watch it go red.**
Every section in this suite was verified that way; the mutations used are recorded
in the commit notes. A check that cannot fail is worse than no check, because it
reads as coverage.
