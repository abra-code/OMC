# Command Workshop Command Reference

## Introduction

This reference documents the **command format** (`Command.json`, or a legacy `Command.plist`) of **Command Workshop (formerly OMC)**, a low-code engine for building **applets** (standalone mini-apps) for macOS and Linux, and macOS contextual menu items. [command_workshop_on_linux.md](command_workshop_on_linux.md) lists what differs on Linux. Commands are defined as dictionaries in the command file, enabling shell scripts, AppleScripts, or command-line tools to execute in response to user actions via UI triggers such as buttons, menus, or file drops.

This document reorganizes and updates the legacy [Command Description Manual](https://www.abracode.com/free/cmworkshop/Command_Description_Manual.html) by:
- Grouping keys **logically**.
- Highlighting **latest best practices**.
- Marking **deprecated patterns**.

> **Terminology**:
> - **Command** = A description of action to execute in form of a dictionary in the command file.
> - **Action Handler** = A command triggered by a user action (e.g., button click, file drop, dialog init).
> - **Command Group** = Multiple action handlers sharing the same `NAME` but with unique `COMMAND_ID`s (e.g., one group for a dialog: init, OK, cancel, table selection).
> - **Applet** = A standalone mini-app (formerly "droplet").
> - **OnMyCommandCM.plugin** = Legacy contextual menu plug-in formerly loaded in-proc by applications in early macOSes. Apple removed that functionality and nowadays the only way to load and execute old style contextual menu plug-ins is via [Abracode Shortcuts.app](https://github.com/abra-code/Shortcuts).

---


## 0. Root Structure

The starting point for the Command Engine is the applet's command file in `MyApp.app/Contents/Resources/`: `Command.json`, which AppletBuilder creates, or a legacy `Command.plist` (when both are there, `Command.json` is read). For `OnMyCommandCM.plugin` it is `/Users/<username>/Library/Preferences/com.abracode.OnMyCommandCMPrefs.plist`. Write new commands in `Command.json`; the examples in this reference are JSON. A legacy `Command.plist` holds the same root dictionary with the same keys and values in property list form, and the Command Engine still reads it.

| Key | Type | Required | Description |
|-----|------|----------|-------------|
| `COMMAND_LIST` | Array of Dictionaries | Yes | Contains all **action handlers** (commands). Each dictionary follows the format described in subsequent sections. |
| `VERSION` | Integer | Yes | **Command format version** – indicates the command file schema version understood by the Command Engine. **Current value: `2`**. This is **not** the same as the optional `VERSION` inside individual commands (which is ignored by the Command Engine). |

### Root Structure

`COMMAND_LIST` holds the action handlers, one dictionary each:

```json
{
  "COMMAND_LIST": [
    {
      "NAME": "My Applet",
      "EXECUTION_MODE": "exe_script_file"
    }
  ],
  "VERSION": 2
}
```

> **Best Practice**:
> - Always set `"VERSION": 2` at the root level for the latest Command Engine.

---


## 1. Command Structure & Identity

| Key | Type | Required | Description & Best Practice | Example |
|-----|------|----------|-------------------------------|----------|
| `NAME` | String or Array<String> | Yes | Visible label in menus. Use array for dynamic labels. Shared across a **command group**. | `["Set Xattr: ", "__OBJ_NAME__"]` (only `__FOO__` form works here) |
| `COMMAND_ID` | String | Recommended | **Unique identifier** for the action handler. **Unique readable strings are recommended**. Used to name script files and for subcommand chaining. If omitted, the engine assigns the internal ID `top!` (valid only for a single top-level command per group). The **main command** may instead set this explicitly to `<NAME>.main` (or bare `main`); the engine normalizes either form to the same `top!` sentinel, so it behaves identically to omitting `COMMAND_ID`. References to the main command — launch, `NEXT_COMMAND_ID`, `omc_next_command`, subcommand chaining — resolve it by `<NAME>.main`, `main`, or `top!`. For `exe_script_file` action handlers, a matching script file in `Scripts/` without a command file entry is auto-synthesized — see note below. | `"my.action.handler"` |
| `VERSION` | Integer or String | No | Semantic version for your reference (ignored by the Command Engine). | `"1.0"` |
| `NOTES` | String | No | Developer comments (ignored by the Command Engine). | `"Removes quarantine bit"` |
| `DISABLED` | Boolean | No | `true` disables the action handler. | — |
| `CATEGORIES` | Array<String> | No | For organization of commands in a catalog (ignored by the Command Engine). | `["File", "Extended Attributes"]` |
| `SUBMENU_NAME` | String | No | Menu nesting path in contextual menus for managing many items. Use `"/"` for root. | `"/File Commands"` |

> **Best Practices**:
> - Group related action handlers (e.g., dialog init, OK, cancel) under **one `NAME`** with **unique `COMMAND_ID`s**. A command group shows as one item in a menu.
> - `VERSION`, `DISABLED`, `CATEGORIES`, `SUBMENU_NAME` are rarely used. Skip adding unnecessary key-value pairs for concise and readable command description.

> **Automatic synthesis of undeclared `exe_script_file` action handlers (applets only)**
>
> When the Command Engine loads an applet's command file (`Command.json`, or a legacy `Command.plist`), it scans the bundle's `Scripts/` directory and automatically creates command entries for any script file whose name-without-extension has no matching `COMMAND_ID` in the file. This means an ActionUI `actionID` (e.g. `onDropActionID: "MyApp.layer.drop"`) will dispatch correctly even if the corresponding command entry was accidentally omitted, as long as the script file exists.
>
> **Naming convention for group assignment.** The synthesized command is assigned to the command group whose `NAME` matches the prefix of the script filename — the segment before the first `.` or `_`. For example, `MyApp.layer.drop.py` is assigned to the group named `MyApp`. If no group name matches the prefix, the first command group is used as a fallback.
>
> **Filtering.** Scripts whose names begin with `lib_` or `lib.` are treated as helper modules and never synthesized. The reserved names `main` and `top!` are also excluded.
>
> **Scope.** Synthesis applies only to the main application bundle (applets). Extern `.omc` plugin bundles must still declare all command entries explicitly.

---


## 2. Execution Modes

Declared with the `EXECUTION_MODE` key. Default `exe_shell_script` if key not present and `COMMAND` exists or `exe_script_file` if `COMMAND` is not specified.

| Mode | Async/Sync | Env Vars? | Best For | Notes |
|------|------------|-----------|---------|-------|
| `exe_script_file` | **Async** (unless `WAIT_FOR_TASK_COMPLETION=true`) | Yes | **Applets** | **Recommended**. Script at `Resources/Scripts/<COMMAND_ID>.sh` |
| `exe_shell_script` | **Async** (unless wait) | Yes | **Contextual menus** | Inline script; default for simple cases |
| `exe_system` | **Sync** | No | Legacy sync | **No env vars** — use `__FOO__` only |
| `exe_applescript` | **Sync** | No | UI scripting, driving other apps (macOS only) | **No env vars** — use `__FOO__` |
| `exe_terminal` / `exe_iterm` | **Async** | Yes | Debugging, commands for advanced users | Opens in Terminal/iTerm; on Linux, in the first terminal found |
| `exe_shell_script_with_output_window` | **Async** (unless wait) | Yes | User feedback | Shows output pane |
| `exe_script_file_with_output_window` | **Async** (unless wait) | Yes | Applet + feedback | |
| `exe_applescript_with_output_window` | **Sync** | No | AppleScript + output | |

> **Deprecated aliases**:
> - `exe_popen`, `exe_silent_popen`, `exe_silent`: use `exe_shell_script` 
> - `exe_popen_with_output_window`: use `exe_shell_script_with_output_window`
> - `exe_silent_system`: use `exe_system`
>
> **New in v4.3**: `WAIT_FOR_TASK_COMPLETION` (boolean) forces sync for some async modes.
>
> **Do not use the Python bridge (`omc.window()`) from a `WAIT_FOR_TASK_COMPLETION` handler started by a value change in an ActionUI window**: a Picker, Toggle, Slider, Stepper, DatePicker or ColorPicker change, a field's `valueChangeActionID`, or a Table or List row selection. ActionUI delivers those actions after the change, from the main queue, and while the handler runs the window cannot answer a bridge call: each call stalls the applet for 10 seconds, then fails with error 1005 (`mainThreadUnavailable`) and is not applied. Button presses and a field's submit `actionID` are not affected. Use `omc_dialog_control`, which does not wait for an answer, or leave `WAIT_FOR_TASK_COMPLETION` off for that handler.


> **Best Practices**:
> - **For Applets**: Use `exe_script_file` + external script files in `MyApp.app/Contents/Resources/Scripts/`. Script file name matches `COMMAND_ID` name (plus known extension like `.sh` or `.bash`)
> - **For Contextual Menus (OnMyCommandCM)**: Use `exe_shell_script` + inline `COMMAND` array (or single string with env vars).
> - **Prefer `$OMC_FOO` env vars**; fall back to `__FOO__` only in `exe_system` or `exe_applescript`.
> - **Always quote env vars**: `"${OMC_OBJ_PATH}"`.
> - **Use unique descriptive `COMMAND_ID`s** (early 4-character limit is deprecated).

---


## 3. Activation & Context

Controls **when** an action handler is available and what primary runtime context it expects.

| Key | Type | Default | Description |
|-----|------|---------|-----------|
| `ACTIVATION_MODE` | String | `act_always` | Trigger context. See table below. |
| `ACTIVATION_EXTENSIONS` | Array<String> | — | File extensions (without dot). Case-insensitive. |
| `ACTIVATION_FILE_TYPES` | Array<String> | — | UTI codes (e.g., `"public.zip-archive"`). |
| `ACTIVATION_OBJECT_STRING_MATCH` | Dict | — | Advanced regex/name/path matching |

### Activation Modes

| Mode | Description |
|------|-----------|
| `act_always` | Always available |
| `act_file` | File(s) selected or dropped |
| `act_folder` | Folder(s) |
| `act_file_or_folder` | Either |
| `act_selected_text` | Text selected or in clipboard |
| `act_file_or_folder_not_finder_window` | Excludes Desktop/Finder window |

### Running a Command from a URL (`URL_INVOCABLE`)

An applet that declares a URL scheme in its `Info.plist` (`CFBundleURLSchemes`) can be asked to run a command by a link:

```
myapp://exe?commandID=myapp.open.item&text=some%20text
myapp://exe?commandID=myapp.import&file=/Users/me/a.txt&file=/Users/me/b.txt
```

| Key | Type | Default | Description |
|-----|------|---------|-----------|
| `URL_INVOCABLE` | Boolean | `false` | When `true`, the applet's `exe` URL may run this command. Without it the URL is refused. |

A link can come from anywhere: a web page, an email, a document, another application, or text shown inside the applet itself. The sender picks the command id and the context, so a command is reachable this way **only when it opts in**.

Rules for the `exe` URL:

- `commandID` names the command. It must set `URL_INVOCABLE` to `true`.
- `text` becomes the text context (`$OMC_OBJ_TEXT`). `file`, which may repeat, becomes the file context (`$OMC_OBJ_PATH`). When both are given, the files win.
- Each `file` must be the absolute path of an existing file or folder. One bad value refuses the whole URL.
- Never run by a URL, whatever the key says:
  - application lifecycle commands: `app.will.launch`, `app.did.launch`, `app.did.activate`, `app.did.deactivate`, `app.will.terminate`, whether that is the command's `COMMAND_ID` or its `NAME`;
  - dialog event handlers: any id named by `INIT_SUBCOMMAND_ID`, `END_OK_SUBCOMMAND_ID`, `END_CANCEL_SUBCOMMAND_ID`, `WINDOW_DID_ACTIVATE_SUBCOMMAND_ID` or `WINDOW_DID_DEACTIVATE_SUBCOMMAND_ID` of a `NIB_DIALOG` or `ACTIONUI_WINDOW`, and the predefined `omc.dialog.*` ids. This includes the main command when a dialog names it by `main` or `<NAME>.main`.
- The command runs with no window, so it gets no control values.
- When the URL carries no `text`, `$OMC_OBJ_TEXT` is not empty by rule: as in any run with no text context, a command that declares the text object (`__OBJ_TEXT__` in its `COMMAND`, or `OMC_OBJ_TEXT` in its `ENVIRONMENT_VARIABLES`) gets the clipboard text; one that does not gets it empty (`omc_runtime_context_reference.md`, step 2a). Use `$OMC_TRIGGER_URL` to see what the link itself said.
- A refused URL runs nothing and writes one line to the system log, starting with `OMC: URL refused`, naming the command id and the reason.

Any URL that is sent to the applet, on its own scheme or another one, and whose host is not `exe`, runs the command with id `omc.app.handle-url`, if the applet has one, with the whole URL as text context. That command needs no key: receiving URLs is its only purpose.

Every run started by a URL exports the URL as `$OMC_TRIGGER_URL`. The variable is absent for every other run. It is also set for the commands chained after it (`NEXT_COMMAND_ID`, `omc_next_command`) and for the handlers of a window the command opens.

> **Treat link content as untrusted input**:
> - Set `URL_INVOCABLE` only on commands meant to be entry points. Do not set it on a command that deletes, overwrites, installs or sends something without asking the user first.
> - Validate `$OMC_OBJ_TEXT` and `$OMC_OBJ_PATH` before using them: the sender chose them. Never pass them to `eval`, and always quote them.
> - A command that is also run from a menu or a button can check `$OMC_TRIGGER_URL` and be stricter when it is set, for example by showing a confirmation first.
> - `exe_system` and the `exe_applescript` modes get no environment variables, so they cannot see `$OMC_TRIGGER_URL`. Prefer `exe_script_file` for URL-invocable commands.

---


## 4. Command Definition: Two Recommended Patterns

### Pattern A: **Applet Action Handler** (`exe_script_file`)

**Use when building standalone applets.**

```json
{
  "NAME": "Clear Quarantine",
  "COMMAND_ID": "clear_quarantine",
  "ACTIVATION_MODE": "act_file_or_folder",
  "EXECUTION_MODE": "exe_script_file"
}
```

`EXECUTION_MODE` may be left out here: `exe_script_file` is the default when `COMMAND` is absent.

**Script file**:  
`MyApp.app/Contents/Resources/Scripts/clear_quarantine.sh`

```bash
#!/bin/bash
xattr -dr com.apple.quarantine "${OMC_OBJ_PATH}"
```

> **Advantages**:
> - Clean separation of logic.
> - Full shell scripting (functions, error handling).
> - Easy debugging and reuse.

---

### Pattern B: **Contextual Menu Command** (`exe_shell_script`)

**Use in `OnMyCommandCM` or simple applets.**

```json
{
  "NAME": "Uncompress GZip",
  "COMMAND_ID": "uncompress_gzip",
  "ACTIVATION_MODE": "act_file",
  "ACTIVATION_EXTENSIONS": [
    "gz",
    "tgz"
  ],
  "EXECUTION_MODE": "exe_shell_script",
  "COMMAND": [
    "gzip -d \"${OMC_OBJ_PATH}\""
  ]
}
```

`EXECUTION_MODE` may be left out here: `exe_shell_script` is the default when `COMMAND` is present.

> **Best Practices**:
> - Any special context keyword in form of `__FOO__` must be a separate string in the `COMMAND` array
> - When using environment variables you don't need to chop the script into multiple strings in `COMMAND` array so one string is sufficient.
> - **Always quote** environment variables: `"${OMC_OBJ_PATH}"`
> - Use `{}` to avoid shell parsing issues.
> - Multiple strings in `COMMAND` array are concatenated without spaces. So an array like: `["gzip", "-d", "${OMC_OBJ_PATH}"]` becomes `gzip-d/path` and is **broken**.

---

## 5. Runtime Context: Environment Variables vs Special Words

See the full **[Command Workshop Runtime Context Reference](omc_runtime_context_reference.md)** for complete list.

**Summary**:
- **Env Vars** (`$OMC_FOO`): Preferred in scripts. Exported if `OMC_FOO` appears in `COMMAND`.
- **Special Words** (`__FOO__`): Inline substitution. Required in `NAME` arrays and for `exe_system`/`exe_applescript`.

**Best Practices**:
- Use `$OMC_FOO` in scripts.
- Use `__FOO__` only in `NAME` arrays or when env vars are unavailable.
- Force export for `exe_script_file` via the `ENVIRONMENT_VARIABLES` dictionary.

---


## 6. NIB_DIALOG (removed in 6.0)

Nib (Interface Builder) dialogs are no longer supported: since 6.0 a command with `NIB_DIALOG` shows an alert naming the command and saying to use `ACTIONUI_WINDOW`, and is canceled. AppletBuilder's verifier reports the key as a warning. Convert each nib dialog to an ActionUI JSON window (section 6.1); [nib_to_actionui_migration.md](nib_to_actionui_migration.md) walks through it. `OMC_NIB_DLG_GUID` remains: it is the window's UUID, the same value as `OMC_ACTIONUI_WINDOW_UUID`.

---

## 6.1. ACTIONUI_WINDOW – ActionUI JSON Dialogs (version 5.0 or higher)

`ACTIONUI_WINDOW` allows an **action handler** to present a **custom dialog** defined by a JSON content view description using the [ActionUI library](https://github.com/abra-code/ActionUI). The JSON file is loaded from the applet bundle, and the Command Engine bridges controls to command execution via **subcommands** and **runtime tools**.

> **Note**: ActionUI is supported in version 5.0 or higher and required macOS 14.6 or higher. The ActionUI library provides SwiftUI-like declarative UI definitions in JSON format.

---

### `ACTIONUI_WINDOW` Dictionary Keys

| Key | Type | Required | Description & Best Practices |
|-----|------|----------|------------------------------|
| `JSON_NAME` | String | Yes | Name of the `json` file **without extension** in app bundle resources. Case-sensitive. |
| `IS_BLOCKING` | Boolean | No (default: `true`) | If `false`, dialog is non-modal. |
| `INIT_SUBCOMMAND_ID` | String | No | `COMMAND_ID` to run **before** dialog appears (e.g., populate values). |
| `END_OK_SUBCOMMAND_ID` | String | No | `COMMAND_ID` to run on **OK / Confirm** button (actionID matching button's actionID). |
| `END_CANCEL_SUBCOMMAND_ID` | String | No | `COMMAND_ID` to run on **Cancel** (actionID matching button's actionID). |
| `WINDOW_DID_ACTIVATE_SUBCOMMAND_ID` | String | No | `COMMAND_ID` to run when the window becomes key (gains focus). Use to detect external changes or refresh content. |
| `WINDOW_DID_DEACTIVATE_SUBCOMMAND_ID` | String | No | `COMMAND_ID` to run when the window resigns key (loses focus). |
| `WINDOW_TITLE` | String | No | Static window title. Overrides the default title derived from the associated file or command name. |
| `WINDOW_TYPE` | String | No | Window type: `floating` (utility panel, stays above normal windows), `global_floating` (utility panel, stays above all windows including from other apps). Default is a regular window. |
| `ALLOW_ACTIONS_FROM_LOADED_CONTENT` | Boolean or Array | No (default: none) | Whether content that a `LoadableView` of the window loads from outside the applet may run commands (since 6.1.1): `true` for every command, or an array of the `COMMAND_ID`s it may run. See the note below. |
| `VALUES_NOT_EXPORTED` | Array<Integer> | No (default: none) | Ids of the views whose values the window's commands do not get as `OMC_ACTIONUI_VIEW_N_VALUE` or `OMC_ACTIONUI_TABLE_N_COLUMN_M_VALUE` (since 6.2). For text editors, whose text can be long. See the note below. |

> **Note**: `ACTIONUI_WINDOW` uses **actionIDs** defined in the JSON. Buttons in the JSON should have an `actionID` property that matches the `COMMAND_ID` of the handler you want to execute.
>
> **Window types**: `floating` and `global_floating` create an `NSPanel` with the utility window appearance (small title bar). `floating` uses `NSFloatingWindowLevel` and hides when the app is deactivated. `global_floating` uses `kCGUtilityWindowLevel` and remains visible even when the app is not active. These match the behavior of `OUTPUT_WINDOW_SETTINGS` window types.
>
> **Long texts** (since 6.2): every command of a window gets the values of all its views as environment variables. macOS gives a process 1 MB for its arguments and its environment together, so with more text than that in the window no command of it starts, not even one that does not use the text. List such views in `VALUES_NOT_EXPORTED`, for example `[100, 200]`, and let the command that needs the text read it from its standard input, which has no such limit: `"STANDARD_INPUT_PIPE": ["__ACTIONUI_VIEW_100_VALUE__"]`. A Python handler can read it with `omc.window().get_string(100)` instead. Do not put the `__ACTIONUI_VIEW_100_VALUE__` of a long text into `COMMAND`: it becomes an argument there.
>
> **Content loaded from outside the applet** (since 6.1.1): a `LoadableView` can show ActionUI JSON from a web address (`url`) or from a file that is not in the applet (`filePath`). That content is not the applet's own: whoever serves the address, or can write the file, decides what it is. Its `actionID`s (also the ones that fire without a click, such as `onAppearActionID`) therefore run no command unless the window allows it with `ALLOW_ACTIONS_FROM_LOADED_CONTENT`. Prefer the array form and list only commands that are safe to run for anyone who controls that content; remember that the values of its controls reach the command too. A refused action writes one line to the system log, starting with `OMC: action refused`. The window's own JSON, and what a `LoadableView` loads from the applet's resources by `name`, are not affected.
>
> **Window size**: the `frame` of the JSON's root view sets the window's limits. `minWidth` and `minHeight` are its smallest size; a number for `maxWidth` or `maxHeight` is its largest (since 6.1). For a window the user can make wider but not taller, give `minHeight` and `maxHeight` the same number and `maxWidth` `"infinity"`. An exact `width` and `height` make a window that cannot be resized. The largest size also limits `omc_resize`, and it is read when the window opens: changing the root view's `frame` later does not change it.
>
> **On Linux** GTK windows have no maximum size. A height or width whose smallest and largest sizes are the same stays as it is when the window is resized with the mouse at its edges and by `omc_resize`; the desktop's own resizing (its shortcuts, a modifier key with the mouse, tiling, maximizing) can still change it, so lay the content out to take extra space. A largest size above the smallest one has no effect.

---

### Example: Full ACTIONUI_WINDOW Definition

**JSON File** (`Resources/SettingsDialog.json`):
```json
{
  "type": "VStack",
  "properties": {
    "spacing": 10.0,
    "padding": "default"
  },
  "children": [
    {
      "type": "Text",
      "properties": {
        "text": "Settings"
      },
      "id": "title"
    },
    {
      "type": "TextField",
      "properties": {
        "placeholder": "Enter name"
      },
      "id": 1
    },
    {
      "type": "Button",
      "properties": {
        "title": "OK",
        "buttonStyle": "borderedProminent",
        "actionID": "save_settings"
      },
      "id": 2
    },
    {
      "type": "Button",
      "properties": {
        "title": "Cancel",
        "actionID": "cancel_settings"
      },
      "id": 3
    }
  ]
}
```

**The commands** (in `Command.json`): the first opens the window; `init_settings` sets the initial values, `save_settings` handles OK and `cancel_settings` handles Cancel.
```json
{
  "COMMAND_LIST": [
    {
      "NAME": "Edit Settings",
      "COMMAND_ID": "show_settings_dialog",
      "EXECUTION_MODE": "exe_script_file",
      "ACTIONUI_WINDOW": {
        "JSON_NAME": "SettingsDialog",
        "INIT_SUBCOMMAND_ID": "init_settings",
        "WINDOW_TITLE": "Settings",
        "WINDOW_TYPE": "floating"
      }
    },
    {
      "NAME": "Edit Settings",
      "COMMAND_ID": "init_settings",
      "EXECUTION_MODE": "exe_script_file"
    },
    {
      "NAME": "Edit Settings",
      "COMMAND_ID": "save_settings",
      "EXECUTION_MODE": "exe_script_file"
    },
    {
      "NAME": "Edit Settings",
      "COMMAND_ID": "cancel_settings",
      "EXECUTION_MODE": "exe_script_file"
    }
  ],
  "VERSION": 2
}
```

**Script** (`Scripts/init_settings.sh`):
```bash
#!/bin/bash
# Set initial values for controls via runtime tool
# View ID 1 is a TextField - set its value using omc_dialog_control
omc_dialog_control "${OMC_ACTIONUI_WINDOW_UUID}" 1 set_value "Default Value"
```

---

### ActionUI View Access

View values are accessed via environment variables and special words:

| Special Word | Environment Variable | Description |
|--------------|---------------------|-------------|
| `__ACTIONUI_WINDOW_UUID__` | `OMC_ACTIONUI_WINDOW_UUID` | Unique window identifier |
| `__ACTIONUI_VIEW_N_VALUE__` | `OMC_ACTIONUI_VIEW_N_VALUE` | Value of view with ID N |

> **Note**: ActionUI uses integer IDs for views (defined as `id` in JSON). Access them using the numeric ID: `__ACTIONUI_VIEW_1_VALUE__` or `$OMC_ACTIONUI_VIEW_1_VALUE`.

---

### ActionUI Table Views

ActionUI Table views use **1-based column indexing**. Column 0 is special - it returns all columns combined as a tab-separated string.

#### Hidden Columns

Declare fewer columns in JSON than you provide in data. Extra data elements are automatically hidden.

   JSON: `"columns": ["Name"]` (1 visible column)  
   Data: `"John	secret	extra"` (3 elements tab separated - 2 are hidden)

#### Accessing Table Data

```bash
# Get selected row, column 2 (1-based)
path="$OMC_ACTIONUI_TABLE_10_COLUMN_2_VALUE"

# Get all rows in column 2
all_paths="$OMC_ACTIONUI_TABLE_10_COLUMN_2_ALL_ROWS"

# Get all columns combined (column 0)
all_data="$OMC_ACTIONUI_TABLE_10_COLUMN_0_VALUE"
```

| Environment Variable | Description |
|---------------------|-------------|
| `OMC_ACTIONUI_TABLE_<ID>_COLUMN_<N>_VALUE` | Selected row value in column N (1-based) |
| `OMC_ACTIONUI_TABLE_<ID>_COLUMN_<N>_ALL_ROWS` | All rows in column N |
| `OMC_ACTIONUI_TABLE_<ID>_COLUMN_0_VALUE` | All columns combined (tab-separated) |

---

### ActionUI Runtime Control

Use `omc_dialog_control` with `omc_set_property` and `omc_set_state` to modify ActionUI views at runtime:

```bash
# Set a view property
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" 1 omc_set_property "foregroundStyle" "blue"

# Set a view state (for views with observable state)
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" 2 omc_set_state "isLoading" true

# Set window title dynamically
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" omc_window "My Window Title"

# Close the window
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" omc_window omc_terminate_cancel
```

---

---

### ActionUI Template Containers

Any ActionUI container view (VStack, HStack, ZStack, List, DisclosureGroup, Group, GroupBox, LazyHStack, LazyVStack, Section) can render **data-driven repeated content** from a row dataset when its JSON uses a `"template"` key instead of `"children"`. The same `omc_dialog_control` commands used for List and Table — `omc_list_*` and `omc_table_*` — work for any container with a non-zero `id`. The Command Engine does not restrict row operations to List/Table views.

#### Template JSON

Define the container with `"template"` and a non-zero `"id"`. Placeholder tokens `$1`, `$2`, … (1-based column index) are substituted per row:

```json
{
  "type": "VStack",
  "id": 5,
  "template": {
    "type": "Label",
    "properties": {
      "title": "$2",
      "systemImage": "$1"
    }
  }
}
```

#### Populating Template Containers at Runtime

```bash
# Single-column template: use omc_list_set_items (one value per row, use $1)
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" 5 omc_list_set_items "Apple" "Banana" "Cherry"

# Multi-column template: use omc_table_set_rows (tab-separated columns, use $1, $2, …)
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" 5 omc_table_set_rows \
    "star.fill	Favorites" \
    "heart.fill	Liked"

# Append additional rows without replacing existing ones
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" 5 omc_list_append_items "More"

# Clear all rows
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" 5 omc_list_remove_all
```

> **Requirement**: The container element must have a non-zero integer `"id"` in its JSON so ActionUI registers a ViewModel for it — the same requirement as any interactive view.

> **Note**: Template elements are stateless blueprints; only the parent container has a ViewModel. Buttons inside templates dispatch with the container's viewID and the 0-based row index as viewPartID. Retrieve the clicked row via `getElementRows` or read `states["content"]`.

---

### ActionUI Modal Presentation

ActionUI windows support **programmatic modal overlays** triggered from subcommand scripts via `omc_dialog_control`. All operations are fire-and-forget (async) — the script sends the IPC message and continues. User interactions with modals are handled via **actionID callbacks** that fire the corresponding `COMMAND_ID` as a subcommand.

#### Presenting a Sheet or Full-Screen Cover

Load a JSON file from the app bundle and present it as a sheet attached to the window:

```bash
# Present a sheet
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" omc_window \
    omc_present_modal "ConfirmSheet" "sheet.dismissed"

# Dismiss programmatically (also fires the onDismissActionID if set)
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" omc_window omc_dismiss_modal
```

`omc_present_modal` arguments:
1. **resource name or path** — bundle resource name (without `.json` extension) searched in the same bundle chain as the main window JSON, or an absolute file path.
2. **dismiss action ID** *(optional)* — `COMMAND_ID` dispatched as a subcommand when the modal is dismissed (either programmatically or via a button inside the modal).

#### System Alert and Confirmation Dialog

Present a system-style alert or action-sheet confirmation dialog attached to the window:

```bash
# Alert with two buttons; tapping "Delete" fires the "delete.confirmed" subcommand
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" omc_window \
    omc_present_alert "Delete File?" "This cannot be undone." \
    "Cancel:cancel:" \
    "Delete:destructive:delete.confirmed"

# Confirmation dialog (action-sheet style on iPad/Mac Catalyst)
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" omc_window \
    omc_present_confirmation_dialog "Save Changes?" "" \
    "Save::save.action" \
    "Discard:destructive:discard.action" \
    "Cancel:cancel:"

# Dismiss the active alert/confirmation dialog programmatically
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" omc_window omc_dismiss_dialog
```

#### Button Spec Format

Each button is specified as a single argument in the format `"title:role:actionID"`:

| Field | Values | Notes |
|-------|--------|-------|
| `title` | Any string | Required — button label |
| `role` | `cancel` \| `destructive` \| *(empty)* | Optional — empty string means default role |
| `actionID` | A `COMMAND_ID` string \| *(empty)* | Optional — empty means no subcommand on tap |

Examples:
- `"Cancel:cancel:"` — Cancel button, default role, no callback
- `"Delete:destructive:delete.confirmed"` — destructive button, fires `delete.confirmed`
- `"OK::ok.action"` — default button, fires `ok.action`
- `"OK::"` — default button, no callback

#### Modal Subcommand Callback

When a modal button fires an actionID or `omc_dismiss_modal` fires an `onDismissActionID`, the Command Engine dispatches the matching `COMMAND_ID` as a subcommand. The subcommand runs with the full ActionUI window context, including `$OMC_ACTIONUI_WINDOW_UUID`, so it can read control values or send further `omc_dialog_control` messages:

```bash
# Command handler for "delete.confirmed"
dialog_tool="$OMC_OMC_SUPPORT_PATH/omc_dialog_control"
item_path="$OMC_ACTIONUI_VIEW_1_VALUE"   # read text field value
rm -f "$item_path"
"$dialog_tool" "$OMC_ACTIONUI_WINDOW_UUID" omc_window omc_terminate_ok
```

> **Synchronous blocking**: Modal operations are intentionally async. For a blocking (run-loop-based) alert not attached to a window, use the standalone `alert` tool instead.

---

### ActionUI Runtime Structural Mutations

Inject or remove view elements from a live ActionUI window at runtime without rebuilding the whole hierarchy. All three operations are async (fire-and-forget via IPC) — use an init subcommand or an actionID callback to sequence them with other control operations.

#### Inserting Elements into Flat Containers

`omc_insert_element` inserts a JSON-encoded element into any flat container (VStack, HStack, LazyVStack, LazyHStack, ZStack, ScrollView, Form, List, NavigationStack, Section, Group, GroupBox, ControlGroup, DisclosureGroup, Tab, TabView, Menu, HSplitView, VSplitView, NavigationSplitView).

**Argument format:**

```bash
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" <parentID> omc_insert_element <json> [container] [position]
```

| Argument | Required | Description |
|----------|----------|-------------|
| `<parentID>` (controlID) | Yes | The integer `id` of the container element to insert into |
| `<json>` | Yes | JSON string encoding the new element object (must include `"type"`) |
| `[container]` | No | Container name — e.g. `children`, `destinations`; auto-derived when unambiguous |
| `[position]` | No | Insert position (see table below); defaults to `append` |

**Position values:**

| Value | Effect |
|-------|--------|
| `append` *(default)* | Add after the last existing child |
| `prepend` | Add before the first existing child |
| `at:<index>` | Insert at the given 0-based index |
| `before:<siblingID>` | Insert immediately before the element with the given id |
| `after:<siblingID>` | Insert immediately after the element with the given id |

```bash
# Append a Text element to VStack id=10
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" 10 omc_insert_element \
    '{"id":30,"type":"Text","properties":{"text":"New Item"}}'

# Prepend (explicit container name)
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" 10 omc_insert_element \
    '{"id":31,"type":"Text","properties":{"text":"First"}}' children prepend

# Insert after the sibling whose id is 12
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" 10 omc_insert_element \
    '{"id":32,"type":"Text","properties":{"text":"After B"}}' children after:12

# Insert a Button at index 0
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" 10 omc_insert_element \
    '{"id":33,"type":"Button","properties":{"title":"Go"},"actionID":"go.tapped"}' children at:0
```

#### Inserting Rows into Grid Containers

`omc_insert_element_row` inserts a row of cells into a Grid's `rows` container. The JSON argument must be an array of cell objects.

**Argument format:**

```bash
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" <parentID> omc_insert_element_row <json> [container] [position]
```

Valid positions: `append` (default), `prepend`, `at:<index>`. `before:` and `after:` are not supported for rows (rows have no addressable identity).

```bash
# Append a two-cell row to Grid id=5
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" 5 omc_insert_element_row \
    '[{"id":40,"type":"Text","properties":{"text":"Col A"}},{"id":41,"type":"Text","properties":{"text":"Col B"}}]'

# Insert a row at the top of the grid
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" 5 omc_insert_element_row \
    '[{"id":42,"type":"Text","properties":{"text":"Header"}}]' rows at:0
```

#### Removing Elements

`omc_remove_element` removes the element with the given viewID from its parent container. All descendant ViewModels are cascade-removed. The root element of a window cannot be removed.

```bash
# Remove element id=11 (the controlID is the target viewID)
omc_dialog_control "$OMC_ACTIONUI_WINDOW_UUID" 11 omc_remove_element
```

#### ID Requirements

- Every element passed to `omc_insert_element` or `omc_insert_element_row` must have a unique `"id"` field (non-zero integer). If `"id"` is `0` or omitted, ActionUI assigns a synthetic ID automatically.
- IDs must not conflict with any element already present in the live window — ActionUI checks before inserting and returns an error on conflict.

---

### Chat Windows with ACP Agents (`CommandChatEnablesACP`)

The `Chat` element's `acp` protocol starts an Agent Client Protocol (ACP) agent as a local process (macOS only), and `acp-remote` reaches an agent on another machine through a bridge. The engine makes these two transports available only to an applet whose `Info.plist` asks for them:

```xml
<key>CommandChatEnablesACP</key>
<true/>
```

Without the key, a `Chat` window that asks for `acp` or `acp-remote` falls back to the `local` transport and logs it; the `local`, `local-p2p` and OpenAI-compatible transports are always available. The key exists because a `Chat` window's configuration, including the agent command it starts, can be set at run time, so only applets that use agents should carry that ability. The engine reads it once, at launch.

### Best Practices

- **Prefer `exe_script_file`** for subcommands/action handlers.
- **Use descriptive view IDs** in your JSON for easier scripting.
- **Set initial values dynamically** using `omc_dialog_control` in init subcommand script.
- **Assign non-zero `id` to any view** you need to control at runtime (template containers, dynamic lists, tables, insertion targets).
- **Unique IDs are required** for `omc_insert_element` and `omc_insert_element_row` — conflicts cause the insert to fail silently in scripts; check `omc_dialog_control` exit code to detect errors.

---

*See [Command Workshop Runtime Context Reference](omc_runtime_context_reference.md) for ActionUI-related special words and env vars.

---

## 7. File Navigation Dialogs Options

The sub-dictionaries `SAVE_AS_DIALOG`, `CHOOSE_FILE_DIALOG`, `CHOOSE_FOLDER_DIALOG`, and `CHOOSE_OBJECT_DIALOG` customize built-in file/folder selection dialogs. They are placed directly in an action handler and affect the behavior of dialogs triggered by context variables like `OMC_DLG_SAVE_AS_PATH` or `OMC_DLG_CHOOSE_FILE_PATH`.

All four dialogs share **most options**. Only `DEFAULT_FILE_NAME` option is exclusive to `SAVE_AS_DIALOG`. Omit the dictionary for default behavior.

---

### Shared Options (All Dialogs)

| Key | Type | Default | Applies To | Description & Best Practices | Example |
|-----|------|---------|-------------|------------------------------|---------|
| `MESSAGE` | String | `"Save As..."` / `"Choose File..."` / `"Choose Folder..."` / `"Choose..."` | All | Custom prompt text. | `"Select Output Folder:"` |
| `DEFAULT_LOCATION` | Array<String> | None | All | Starting directory (resolved via special words). Use array for fallbacks. **Setting this forces the panel to open at this directory every time, which overrides macOS's own memory of the last folder the user navigated to — so the panel will _not_ reopen at the last-used location. Omit `DEFAULT_LOCATION` if you want the panel to reopen wherever the user last went** (see "Remembering the last-used folder" below). | `["__OBJ_PARENT_PATH__", "~"]` |
| `SHOW_INVISIBLE_ITEMS` | Boolean | `false` | All | Show hidden files/folders. | `true` for system paths |
| `USE_PATH_CACHING` | Boolean | `false` | All | Reuse a path already chosen earlier in the **same command run** so a follow-up subcommand does not re-prompt. This is in-run reuse only — it is **not** cross-launch memory of the last-used folder (that is handled by macOS when `DEFAULT_LOCATION` is omitted). | `true` for repeat workflows |
| `ALLOW_MULTIPLE_ITEMS` | Boolean | `false` | `CHOOSE_FILE_DIALOG`, `CHOOSE_FOLDER_DIALOG`, `CHOOSE_OBJECT_DIALOG` | Allow selecting multiple items. When true, the corresponding context variable (e.g., `OMC_DLG_CHOOSE_FILE_PATH`) will contain all selected paths combined using the multi-object separator, prefix, and suffix from `MULTIPLE_OBJECT_SETTINGS`. By default there is one path per line. The three settings require `PROCESSING_MODE` `proc_together`: they are ignored without it. A command run from a window and without these settings takes those of the command that opened the window. | `true` for selecting multiple files/folders |
| `DIALOG_IDENTIFIER` | String | `COMMAND_ID` (if set) or none | All | Panel identifier for AppKit state persistence. Defaults to `COMMAND_ID`, so panels are already persisted per command even without setting this. macOS saves per-identifier state in the app's prefs — both window **size/position** and the **last-used directory** (stored as `<identifier> - NSOSPLastRootDirectory`). Use the **same** identifier across commands to share that state (e.g. one extract location for several extract commands). The remembered directory is restored on open **unless `DEFAULT_LOCATION` forces a directory** (which overrides it — see `DEFAULT_LOCATION`). | `"com.example.sharedPanel"` |
| `BUTTON_PROMPT` | String | `"Open"` / `"Save"` | All | Custom button text (e.g., "Import", "Select", "Choose"). Improves context for users. | `"Import"` for import dialogs |
| `ALLOWED_CONTENT_TYPES` | Array<String> | None | All | Array of UTI strings to filter visible files (e.g., `public.image`, `public.audio`, `com.adobe.pdf`). Uses the `allowedContentTypes` property of `NSOpenPanel`/`NSSavePanel`. When set, only files matching the specified Uniform Type Identifiers are selectable. | `["public.image", "public.jpeg"]` for image-only selection |

---

### `SAVE_AS_DIALOG` – Exclusive Option

| Key | Type | Default | Description & Best Practices | Example |
|-----|------|---------|------------------------------|---------|
| `DEFAULT_FILE_NAME` | Array<String> | None | Pre-filled filename in the save field (fragments are combined). Must be an array — a plain string is **ignored**. | `["Backup-", __OBJ_NAME__, ".zip"]` |

---

### Remembering the last-used folder

macOS persists each save/open panel's last-used directory (along with its size and position) in the app's preferences, keyed by the panel's identifier — `DIALOG_IDENTIFIER`, or the `COMMAND_ID` when that is not set (so panels are already remembered per command by default). The directory is stored under `<identifier> - NSOSPLastRootDirectory`. The panel restores that directory the next time it opens — **unless the Command Engine forces a starting directory from `DEFAULT_LOCATION`, which overrides it**. So:

- **Want the panel to reopen at the last-used folder?** Omit `DEFAULT_LOCATION`; the panel restores the remembered directory on its own. Give several commands the **same** `DIALOG_IDENTIFIER` to make them remember one shared location.
- **Want the panel to always start at a fixed folder?** Set `DEFAULT_LOCATION`; the panel opens there every time and the remembered directory is not used.

There is no built-in "use `DEFAULT_LOCATION` only the first time, then remember": setting it overrides the remembered location on every open. It is one or the other.

---

### Example: Shared + Exclusive Usage

A command with a Save As dialog (a pre-filled name, a cached location and a custom button) and a Choose Folder dialog that shares its panel state with other commands:

```json
{
  "SAVE_AS_DIALOG": {
    "MESSAGE": "Save Processed File",
    "DEFAULT_FILE_NAME": [
      "Processed-",
      "__OBJ_NAME__"
    ],
    "DEFAULT_LOCATION": [
      "__OBJ_PARENT_PATH__"
    ],
    "USE_PATH_CACHING": true,
    "BUTTON_PROMPT": "Export"
  },
  "CHOOSE_FOLDER_DIALOG": {
    "MESSAGE": "Select Destination",
    "DEFAULT_LOCATION": [
      "~"
    ],
    "USE_PATH_CACHING": true,
    "DIALOG_IDENTIFIER": "com.example.folderPicker",
    "BUTTON_PROMPT": "Select"
  },
  "COMMAND": [
    "cp \"${OMC_OBJ_PATH}\" \"${OMC_DLG_SAVE_AS_PATH}\""
  ]
}
```

---

### `OPEN_OBJECT_DIALOG` – Main Command Open Dialog

`OPEN_OBJECT_DIALOG` customizes the open dialog shown when the **main command** requires file/folder context (via `ACTIVATION_MODE` set to `act_file`, `act_folder`, `act_file_or_folder`, etc.) but no files were provided — for example, when the applet is launched by double-clicking rather than by dropping files on it.

Unlike `CHOOSE_FILE_DIALOG` / `CHOOSE_FOLDER_DIALOG` / `CHOOSE_OBJECT_DIALOG`, which are triggered by `OMC_DLG_*` context variables during command execution, `OPEN_OBJECT_DIALOG` controls the **startup open dialog** that gathers the main object context. The files or folders selected by the user become the primary context and are accessible via `OMC_OBJ_PATH` (and other `__OBJ_*__` special words), just as if they had been dropped on the applet icon.

The dialog type (files only, folders only, or both) is automatically determined by the command's `ACTIVATION_MODE`. Without `OPEN_OBJECT_DIALOG`, a generic "Choose Objects To Process" dialog is shown with multiple selection enabled.

**Supported options**: `MESSAGE`, `DEFAULT_LOCATION`, `SHOW_INVISIBLE_ITEMS`, `ALLOW_MULTIPLE_ITEMS`, `DIALOG_IDENTIFIER`, `BUTTON_PROMPT`, `ALLOWED_CONTENT_TYPES` (same as other navigation dialogs). `USE_PATH_CACHING` is not applicable — the open dialog always presents a fresh panel.

A main command with a customized open dialog, for an image processor:

```json
{
  "ACTIVATION_MODE": "act_file",
  "OPEN_OBJECT_DIALOG": {
    "MESSAGE": "Select images to process",
    "BUTTON_PROMPT": "Import",
    "ALLOW_MULTIPLE_ITEMS": true,
    "DEFAULT_LOCATION": [
      "~/Pictures"
    ],
    "ALLOWED_CONTENT_TYPES": [
      "public.image"
    ]
  }
}
```

---

> ### Best Practices:
> - **Dynamic Paths**: Use `__OBJ_PARENT_PATH__` or `~` in `DEFAULT_LOCATION`.
> - **A Window's Values**: In a command run from an ActionUI window (a view's `actionID`), `DEFAULT_LOCATION` and `DEFAULT_FILE_NAME` (and an `INPUT_DIALOG` default) may name the window's values, such as `__ACTIONUI_VIEW_12_VALUE__`. They are read as the window has them when the command starts, before the panel opens, so a value the window's handlers set earlier is there.
> - **Caching**: Enable `USE_PATH_CACHING` for consistent user experience.
> - **Panel Identity**: Use `DIALOG_IDENTIFIER` to share panel state across commands, or leave unset to default to `COMMAND_ID`.
> - **Button Labels**: Use `BUTTON_PROMPT` to clarify action (e.g., "Import" instead of "Open").
> - **Error Handling**: Always check for cancellation:
>   
>   if [ -z "${OMC_DLG_SAVE_AS_PATH}" ]; then
>     echo "Save canceled" >&2
>     exit 1
>   fi
>   
> - **Granular Access**: Use `$OMC_DLG_SAVE_AS_NAME`, `$OMC_DLG_CHOOSE_FILE_PARENT_PATH`, etc. for fine control.
> *See [Command Workshop Runtime Context Reference](omc_runtime_context_reference.md) for all dialog-related variables.

---

## 8. OUTPUT_WINDOW_SETTINGS – Customizing Output Feedback

The `OUTPUT_WINDOW_SETTINGS` dictionary controls the **output window** shown when using execution modes that support user-visible feedback (`exe_shell_script_with_output_window`, `exe_script_file_with_output_window`, `exe_applescript_with_output_window`).

This provides a lightweight alternative to a full `ACTIONUI_WINDOW` for displaying command results or logs.

The window shows the command's **standard output only**; standard error is not captured. A command that wants its errors shown there redirects them to stdout: `2>&1` on a command, or `exec 2>&1` at the top of a shell script (`sys.stderr = sys.stdout` in Python).

---

### `OUTPUT_WINDOW_SETTINGS` Dictionary Keys

| Key | Type | Default | Description & Best Practices | Example |
|-----|------|---------|------------------------------|---------|
| `WINDOW_TITLE` | String or Array<String> | Command `NAME` | Window title. Use array for dynamic content. | `["Result: ", __OBJ_NAME__]` |
| `WINDOW_TYPE` | String | `"floating"` | Window behavior: `"regular"` (standard window), `"floating"` (a utility panel above the app's windows, hidden while the app is not active), `"global_floating"` (a utility panel above all windows, shown also while the app is not active; the default in a process that is not a regular app). `"custom"` is read as `"floating"` since 5.6. | `"regular"` |
| `WINDOW_POSITION` | String | `"alert"` | Positioning: `"absolute"` (fixed coords), `"alert"` (alert-like), `"center"` (screen center), `"cascade"` (stacked). macOS only: on Linux the desktop places windows. | `"center"` |
| `WINDOW_WIDTH` | Integer | `400` | Width of the text area in points. | `600` |
| `WINDOW_HEIGHT` | Integer | `200` | Height of the text area in points. | `400` |
| `FRACT_POSITION_LEFT` | Real | None | Places the window's middle at this fraction of the screen width (0.0=left, 1.0=right) instead of `ABSOLUTE_POSITION_LEFT`. Requires `WINDOW_POSITION="absolute"`. | `0.1` (left side) |
| `FRACT_POSITION_TOP` | Real | None | Places the window's middle at this fraction of the screen height (0.0=top, 1.0=bottom) instead of `ABSOLUTE_POSITION_TOP`. Requires `WINDOW_POSITION="absolute"`. | `0.9` (bottom) |
| `ABSOLUTE_POSITION_TOP` | Integer | `50` | Absolute top position (points; for `"absolute"`). | `100` |
| `ABSOLUTE_POSITION_LEFT` | Integer | `50` | Absolute left position (points; for `"absolute"`). | `100` |
| `TEXT_FONT` | String | `"Monaco"` | Font name. Where the font is missing, the monospaced system font is used. | `"Menlo-Regular"` |
| `TEXT_SIZE` | Integer | `12` | Font size in points. | `14` |
| `TEXT_COLOR` | String | System text color | Text color: 6 hex digits RRGGBB, with or without a leading `#`. Without it the text follows the system's light or dark appearance. | `"#002B36"` |
| `BACKGROUND_COLOR` | String | System text background | Background color: 6 hex digits RRGGBB, with or without a leading `#`. Without it the background follows the system's light or dark appearance. | `"#FDF6E3"` |
| `AUTO_CLOSE_TIMEOUT` | Real | None (stays open) | Closes the window this many seconds after the command ends; `0` closes it at once. | `5.0` |
| `AUTO_CLOSE_ON_SUCCESS_ONLY` | Boolean | `true` | With `AUTO_CLOSE_TIMEOUT`: close only after a command that succeeded, so a failed command's output stays visible. `false` closes after a failure too. | `false` |

> **Removed in version 5.6**: the output window is a built-in ActionUI document, and these keys are ignored (the verifier warns): `WINDOW_ALPHA` (transparency), `WINDOW_OPEN_FADE_IN`, `WINDOW_CLOSE_FADE_OUT`, `CUSTOM_WINDOW_PNG_IMAGE` and every `CUSTOM_TEXTBOX_*`, `CUSTOM_CLOSEBOX_*` and `CUSTOM_RESIZEBOX_*` key (custom PNG-shaped windows).

---

### Execution Mode Requirements

| Mode | Sync/Async | Output Window |
|------|------------|---------------|
| `exe_shell_script_with_output_window` | Async | Yes |
| `exe_script_file_with_output_window` | Async | Yes |
| `exe_applescript_with_output_window` | Sync | Yes |

> **Note**: Standard modes do **not** show output windows.

---

### Example: Positioned Output Window that Closes by Itself

```json
{
  "NAME": "Run Diagnosis",
  "COMMAND_ID": "run_diagnostic",
  "EXECUTION_MODE": "exe_script_file_with_output_window",
  "OUTPUT_WINDOW_SETTINGS": {
    "WINDOW_TITLE": [
      "Diagnosis: ",
      "__OBJ_NAME__"
    ],
    "WINDOW_TYPE": "regular",
    "WINDOW_POSITION": "absolute",
    "FRACT_POSITION_LEFT": 0.66,
    "FRACT_POSITION_TOP": 0.33,
    "WINDOW_WIDTH": 500,
    "WINDOW_HEIGHT": 300,
    "TEXT_FONT": "Menlo-Regular",
    "TEXT_SIZE": 13,
    "TEXT_COLOR": "#002B36",
    "BACKGROUND_COLOR": "#FDF6E3",
    "AUTO_CLOSE_TIMEOUT": 5.0
  }
}
```

**Script** (`Scripts/run_diagnostic.sh`):
```bash
#!/bin/bash
echo "Starting diagnostic on: ${OMC_OBJ_PATH}"
echo "----------------------------------------"
system_profiler SPHardwareDataType
echo "----------------------------------------"
echo "Done."
exit 0
```

---

> ### Best Practices:
> - **Fonts**: Use monospaced like `Menlo` for logs.
> - **Positioning**: `FRACT_POSITION_*` for relative; `ABSOLUTE_*` for fixed.
> - **Custom**: PNG must match window size; define clickable close area.
> - **Colors**: 6-hex without `#`.
> - **Fades/Auto-Close**: Enhance UX for transient output.

---


## 9. Pre-Built Dialog `END_NOTIFICATION` – Task Completion Alert

Displays a notification dialog when an asynchronous task ends. Only for async modes (e.g., `exe_shell_script`, `exe_shell_script_with_output_window`). Falls back to last output line if no `MESSAGE`.

| Key | Type | Default | Description & Best Practices | Example |
|-----|------|---------|------------------------------|---------|
| `TITLE` | String | Command `NAME` | Alert title. | `"Task Complete"` |
| `MESSAGE` | String | Last output line | Custom message. | `"Processing finished for ${OMC_OBJ_NAME}"` (use `__OBJ_NAME__` for dynamic) |

**Example**:
```json
{
  "NAME": "Process File",
  "EXECUTION_MODE": "exe_shell_script",
  "END_NOTIFICATION": {
    "TITLE": "Complete!",
    "MESSAGE": "File \"${OMC_OBJ_NAME}\" has been optimized."
  }
}
```

**Notes**:
- No output from `exe_system` means no fallback `MESSAGE`.
- Use with `WAIT_FOR_TASK_COMPLETION=false` for true async feedback.

---

## 10. Pre-Built Dialog `PROGRESS` – Progress Bar Dialog

Shows a progress dialog parsing command output. Only for popen-based modes (e.g., `exe_shell_script_with_output_window`). Supports **three sub-modes**:

1. `DETERMINATE_STEPS` – Fixed text matches  
2. `DETERMINATE_COUNTER` – Regex-extracted counter  
3. **Indeterminate (default)** – Auto-advances per object or shows last output line  

---

#### Shared Keys (All Modes)

| Key | Type | Default | Description & Best Practices | Example |
|-----|------|---------|------------------------------|---------|
| `TITLE` | String | `"Progress"` | Dialog title. | `"Processing Files"` |
| `DELAY` | Real | `0.0` | Seconds to wait before showing (avoids showing UI if action is quick). | `1.0` |
| `SUPPRESS_NON_MATCHING_TEXT` | Boolean | `false` | Hide non-matching output lines in log (determinate modes only). | `true` |


#### 1. `DETERMINATE_STEPS` – Fixed Text Matches
Matches fixed text in output to set progress percentages.

| Key | Type | Default | Description & Best Practices | Example |
|-----|------|---------|------------------------------|---------|
| `MATCH_METHOD` | String | `"match_contains"` | `"match_exact"`, `"match_contains"`, `"match_regular_expression"`. | `"match_regular_expression"` for flexibility |
| `COMPARE_CASE_INSENSITIVE` | Boolean | `false` | Ignore case in matches. | `true` |
| `STEPS` | Array<Dict> | None | Steps array. Each dict: `STRING` (match text), `VALUE` (0-100 integer), `STATUS` (optional replacement text). | See example |

**Example**:
```json
{
  "PROGRESS": {
    "DETERMINATE_STEPS": {
      "MATCH_METHOD": "match_contains",
      "COMPARE_CASE_INSENSITIVE": false,
      "SUPPRESS_NON_MATCHING_TEXT": false,
      "STEPS": [
        {
          "STRING": "Starting",
          "VALUE": 0,
          "STATUS": "Initializing..."
        },
        {
          "STRING": "Processing",
          "VALUE": 50,
          "STATUS": "Halfway done"
        },
        {
          "STRING": "Finished",
          "VALUE": 100
        }
      ]
    }
  }
}
```

#### 2. `DETERMINATE_COUNTER` – Regex Counter
Extracts numeric counter from output via regex (e.g., "Task 3 of 10") and maps to progress.

| Key | Type | Default | Description & Best Practices | Example |
|-----|------|---------|------------------------------|---------|
| `REGULAR_EXPRESSION_MATCH` | String | None | Regex with subgroups for counter/range (e.g., `"Task (.+) of (.+)"`). | Use non-capturing groups if needed |
| `STATUS` | String | None | Replacement text with `$1`/`$2` for groups. | `"Progress: $1/$2"` |
| `SUBSTRING_INDEX_FOR_COUNTER` | Integer | 1 | Subgroup index for current value. | `1` (first capture) |
| `SUBSTRING_INDEX_FOR_RANGE_END` | Integer | 2 | Subgroup index for max value. | `2` |
| `SUBSTRING_INDEX_FOR_RANGE_START` | Integer | 0 | Subgroup index for min value (optional). | Omit for 0 start |
| `IS_COUNTDOWN` | Boolean | `false` | Treat as decreasing counter (end=0). | `true` for timers |
| `RANGE_START` | Real | `0` | Progress min (ignored if subgroups used). | `0` |
| `RANGE_END` | Real | `100` | Progress max (ignored if subgroups used). | `100` |

**Example**:
```json
{
  "PROGRESS": {
    "DETERMINATE_COUNTER": {
      "REGULAR_EXPRESSION_MATCH": "Task (.+) of (.+)",
      "STATUS": "Task $1 of $2 complete",
      "SUBSTRING_INDEX_FOR_COUNTER": 1,
      "SUBSTRING_INDEX_FOR_RANGE_END": 2,
      "IS_COUNTDOWN": false,
      "RANGE_START": 0.0,
      "RANGE_END": 100.0
    }
  }
}
```

**Notes**:
- Output must print matching lines for progress to update.
- Use with output-window modes for combined log + bar.
- `STATUS` localizable; supports `$N` placeholders.

---

#### 3. **Indeterminate (Default)**
- Indeterminate bar for single object.
- Advances per object if multiple objects are processed.
- Shows last output line as status.

**Example (Indeterminate)**:
```json
{
  "PROGRESS": {
    "TITLE": "Task in progress",
    "DELAY": 2.0
  }
}
```

---

> ### Best Practices:
> - **Async Only**: Pair with async modes + `WAIT_FOR_TASK_COMPLETION=false`.
> - **Output Design**: Scripts should print exact match strings for reliable progress.
> - **User-Friendly**: Use `STATUS` for polished messages; suppress noise with `SUPPRESS_NON_MATCHING_TEXT=true`.
> - **Window Alternative**: For interactive progress, use `omc_dialog_control` on a `ProgressView` in an `ACTIONUI_WINDOW`

---


### 11. `INPUT_DIALOG` – User Input Prompt

Prompts **before** command runs. Value available via `$OMC_DLG_INPUT_TEXT`.

| Key | Type | Default | Description & Best Practices | Example |
|-----|------|---------|------------------------------|---------|
| `INPUT_TYPE` | String | `"input_clear_text"` | One of `"input_clear_text"`, `"input_password_text"`, `"input_popup_menu"`, `"input_combo_box"`. | `"input_password_text"` for secure |
| `MESSAGE` | String | `""` | Prompt text. | `"Enter name:"` |
| `DEFAULT_VALUE` | Array<String> | `""` | Pre-filled value, array form (fragments are combined; supports `__FOO__` tokens). A plain string under this key is **ignored** — use `DEFAULT` for a string value. | `["User: ", __OBJ_NAME__]` |
| `DEFAULT` | String | `""` | Pre-filled value, string form (alternative to `DEFAULT_VALUE`). | `"__OBJ_NAME__"` |
| `INPUT_MENU` | Array<String or Dict> | None | Menu items for `input_popup_menu` / `input_combo_box`: strings (each shown and returned), or dictionaries with `NAME` (shown) and an optional `VALUE` (returned instead of the name). With `LOCALIZATION_TABLE_NAME` the shown names are localized; a string item still returns the string as written. | `["Option 1", "Option 2"]` |
| `OK_BUTTON_NAME` | String | System default | Custom confirm-button label. | `"Apply"` |
| `CANCEL_BUTTON_NAME` | String | System default | Custom cancel-button label. | `"Dismiss"` |

> **Note**: There is no `TITLE` key. The dialog's window title is the command's `NAME`.

**Examples**:

**Text Input**:
```json
{
  "INPUT_DIALOG": {
    "INPUT_TYPE": "input_clear_text",
    "MESSAGE": "Please enter a name:",
    "DEFAULT": "__OBJ_NAME__"
  }
}
```

**Password**:
```json
{
  "INPUT_DIALOG": {
    "INPUT_TYPE": "input_password_text",
    "MESSAGE": "Enter password:"
  }
}
```

**Popup Menu**:
```json
{
  "INPUT_DIALOG": {
    "INPUT_TYPE": "input_popup_menu",
    "MESSAGE": "Select option:",
    "INPUT_MENU": [
      "Low",
      "Medium",
      "High"
    ],
    "DEFAULT": "Medium"
  }
}
```

**Notes**:
- `$OMC_DLG_INPUT_TEXT` returns:
  - `input_clear_text` / `input_password_text`: entered string
  - `input_popup_menu`: the chosen item's `VALUE`, else the item itself (its `NAME`)
  - `input_combo_box`: the text in the field; when it is an item's name, that item's `VALUE`
- Use `__DLG_INPUT_TEXT__` in `COMMAND` for substitution.
- Dialog is **blocking**.
- `input_combo_box` allows typing; `input_popup_menu` is dropdown only.

---

## Miscellaneous Command Description Options

These options handle advanced behaviors like multi-object processing, input piping, shell customization, command chaining, and escaping. They are placed directly in an command description dictionary.

---

### `MULTIPLE_OBJECT_SETTINGS` – Multi-Object Processing

Controls how multiple selected objects (files/folders) are handled. Defaults to separate execution per object.

| Key | Type | Default | Description & Best Practices | Example |
|-----|------|---------|------------------------------|---------|
| `PROCESSING_MODE` | String | `"proc_separately"` | `"proc_separately"` (run command per object) or `"proc_together"` (single run with composed paths). | `"proc_together"` for batch tools like `tar`. |
| `PREFIX` | String | `""` | Text before each path (e.g., `"`). | `"` for quoted paths. |
| `SUFFIX` | String | `""` | Text after each path (e.g., `"`). | `"` |
| `SEPARATOR` | String | `"\n"` | Text between paths. The default, a new line, suits scripts. A `COMMAND` that names the paths as arguments needs a space, because a new line ends a shell command. `""` puts nothing between them. Before version 6.1.1 the default was `""`. | `" "` for space-separated. |
| `SORT_METHOD` | String | `"sort_none"` | `"sort_none"` or `"sort_by_name"`. | `"sort_by_name"` for ordered input. |
| `SORT_OPTIONS` | Dict | `{}` | Sub-keys for sorting (if `SORT_METHOD` != none): `SORT_ASCENDING` (bool, default `true`), `COMPARE_CASE_INSENSITIVE` (bool, default `false`), `COMPARE_NONLITERAL` (bool, default `false`), `COMPARE_LOCALIZED` (bool, default `false`), `COMPARE_NUMERICAL` (bool, default `false`). | `{ "SORT_ASCENDING": true, "COMPARE_CASE_INSENSITIVE": true }` for Finder-like sort. |

**Example** (Batch quote and space-separate paths):
```json
{
  "MULTIPLE_OBJECT_SETTINGS": {
    "PROCESSING_MODE": "proc_together",
    "PREFIX": "\"",
    "SUFFIX": "\"",
    "SEPARATOR": " ",
    "SORT_METHOD": "sort_by_name",
    "SORT_OPTIONS": {
      "SORT_ASCENDING": true,
      "COMPARE_CASE_INSENSITIVE": true
    }
  },
  "COMMAND": [
    "ls -1"
  ]
}
```

**Notes**: Paths compose as `<PREFIX>path1<SUFFIX><SEPARATOR><PREFIX>path2<SUFFIX>`. Use with `act_file` for selections.

---

### `STANDARD_INPUT_PIPE` – Stdin Piping

Pipes context (e.g., text) to command stdin. Array of strings/special words (no env vars). Works only with popen modes (`exe_shell_script`, `exe_script_file`, etc.).

| Key | Type | Default | Description & Best Practices | Example |
|-----|------|---------|------------------------------|---------|
| `STANDARD_INPUT_PIPE` | Array<String> | None | Content to pipe (e.g., `__OBJ_TEXT__`). | `["__OBJ_TEXT__"]` for selected text. |

**Related Keys**:
- `TEXT_REPLACE_OPTION` (String): `"txt_replace_none"` (default), `"txt_replace_cr_with_lf"`, etc., for line endings.

**Example** (Grep selected text):
```json
{
  "STANDARD_INPUT_PIPE": [
    "__OBJ_TEXT__"
  ],
  "TEXT_REPLACE_OPTION": "txt_replace_cr_with_lf",
  "COMMAND": [
    "grep 'hello'"
  ],
  "EXECUTION_MODE": "exe_shell_script_with_output_window"
}
```

**Example** (the whole text of a window's text editor with id 100, for the script `MyApp.save.sh`, which reads it with `/bin/cat`):
```json
{
  "NAME": "MyApp",
  "COMMAND_ID": "MyApp.save",
  "EXECUTION_MODE": "exe_script_file",
  "STANDARD_INPUT_PIPE": [
    "__ACTIONUI_VIEW_100_VALUE__"
  ]
}
```

**Notes**: Avoids shell escaping; ideal for large/sensitive data. Command tool must read stdin.

---

### `POPEN_SHELL` – Custom Popen Shell

Overrides default shell (`/bin/sh -c <command>`) for popen modes like `exe_shell_script`

| Key | Type | Default | Description & Best Practices | Example |
|-----|------|---------|------------------------------|---------|
| `POPEN_SHELL` | Array<String> | `["/bin/sh", "-c"]` | Shell path + flags (command appended by the Command Engine). | `["/bin/zsh", "-c"]` for zsh. |

**Example** (Use tcsh):
```json
{
  "POPEN_SHELL": [
    "/bin/tcsh",
    "-c"
  ],
  "COMMAND": [
    "env"
  ],
  "EXECUTION_MODE": "exe_shell_script_with_output_window"
}
```

**Notes**: Useful for shells with better features (e.g., zsh arrays). Test for compatibility.

---

### `NEXT_COMMAND_ID` – Static Command Chaining

Unconditionally chains to another command on success (no cancel).

| Key | Type | Default | Description & Best Practices |
|-----|------|---------|------------------------------|
| `NEXT_COMMAND_ID` | String | None | ID of next command (overridden by dynamic `omc_next_command`). |

**Example**:
```json
{
  "NEXT_COMMAND_ID": "post.process"
}
```

**Notes**: Use for fixed sequences; dynamic tool takes precedence. No env var export to next. To chain to the applet's **main command**, use `<NAME>.main`, bare `main`, or the legacy `top!` — all resolve to the main command whether it was declared with no `COMMAND_ID` or with an explicit `<NAME>.main` / `main` id.

---

### `PASTE_AFTER_EXECUTION` - Paste the Result into the Front App

macOS only (on Linux nothing is pasted). After the command ends successfully, the Command Engine presses Command-V for the user, so whatever the command put on the clipboard is pasted into the app in front. It was made for text selections: a command that transforms the selected text copies its result to the clipboard, and the paste replaces the selection.

| Key | Type | Default | Description & Best Practices |
|-----|------|---------|------------------------------|
| `PASTE_AFTER_EXECUTION` | Boolean | `false` | Press Command-V 50 ms after the command ends without an error. |

**Example**:
```json
{
  "COMMAND": [
    "/usr/bin/printf '%s' __OBJ_TEXT__ | /usr/bin/tr a-z A-Z | /usr/bin/pbcopy"
  ],
  "PASTE_AFTER_EXECUTION": true
}
```

**Notes**:
- The Command Engine does not copy the command's output: the command puts the text on the clipboard itself (`pbcopy`, `pasteboard`).
- The paste goes to the app in front. That is another app only when the Command Engine works in the background: a Service, or the contextual menu plugin loaded by Shortcuts.app. From an applet's own menu the applet is in front, so the paste goes to the applet.
- macOS sends the keystroke only for an app the user allowed in **System Settings > Privacy & Security > Accessibility**: Shortcuts.app for the contextual menu plugin, the Command Workshop Services app for a Service, the applet itself otherwise. The first time it is not allowed, the Command Engine asks macOS to show its permission prompt; until it is allowed, nothing is pasted and the reason is logged (Console, `OMC: PASTE_AFTER_EXECUTION did not paste`).
- Integration test launches never paste (`omcitest_guide.md`).

---

### `ESCAPE_SPECIAL_CHARS` – Special Char Escaping

Escapes inserted objects (paths/text) for safe execution. Applies only to inline objects in form of `__FOO__`. Not applied when exporting `OMC_FOO` environment variables.

| Key | Type | Default | Description & Best Practices | Example |
|-----|------|---------|------------------------------|---------|
| `ESCAPE_SPECIAL_CHARS` | String | `"esc_with_backslash"` | Options: `"esc_none"`, `"esc_with_backslash"` (backslash spaces/LF/CR), `"esc_with_percent"` (URL; not safe in shell text), `"esc_with_percent_all"` (full URL; safe in shell text), `"esc_for_applescript"` (AS quotes), `"esc_wrap_with_single_quotes_for_shell"` (quoted shell). | `"esc_wrap_with_single_quotes_for_shell"` for complex paths. |

**Example** (Shell-quoted):
```json
{
  "ESCAPE_SPECIAL_CHARS": "esc_wrap_with_single_quotes_for_shell",
  "COMMAND": [
    "ls",
    "__OBJ_PATH__"
  ]
}
```

**Notes**: `"esc_with_backslash"` default for inline paths/text objects. Avoid with quoted inserts. Use `"esc_for_applescript"` for AppleScript modes.

**Shell text and outside data**: a special word such as `__OBJ_TEXT__`, `__OBJ_PATH__` or `__DLG_INPUT_TEXT__` carries text the applet did not write: a selection, a file name, what the user typed. In an inline `COMMAND` run by a shell, use `"esc_wrap_with_single_quotes_for_shell"` for such a value, and keep the word outside any quotes of your own (inside double quotes the added single quotes protect nothing). `"esc_with_percent_all"` is safe too, for a value placed inside a URL, such as a search term; it also encodes `:` and `/`, so it does not suit a whole URL. The default, `"esc_with_backslash"`, is meant for file paths; for free text such as a selection, use one of the two modes above. `"esc_with_percent"` leaves `$ ( ) ; & ' * !` as they are, `"esc_none"` changes nothing, and `"esc_for_applescript"` escapes for AppleScript only, so with any of these three a selection or file name holding `$(...)` runs a command. Better still, read the value from its environment variable (`"$OMC_OBJ_TEXT"`, in double quotes), which is never parsed as shell text; only `exe_system` does not receive these variables. AppletBuilder's verifier warns about the three modes when the command's shell text holds such a word.

---

> ### Best Practices:
> - **Multi-Object**: Test composed paths in scripts; use sorting for consistency.
> - **Piping**: Prefer for text-heavy context objects and passwords or other secrets.
> - **Chaining**: Use static for simple flows.

---



## App Lifetime Events

The Command Engine automatically dispatches commands for application and window lifecycle events. These are triggered by matching `COMMAND_ID` values — no special configuration is needed beyond defining the command in `COMMAND_LIST`.

### App-Level Events

These fire once for the entire application, regardless of how many windows are open:

| `COMMAND_ID` | Trigger | Typical Use |
|--------------|---------|-------------|
| `app.will.launch` | `NSApplicationWillFinishLaunchingNotification` | Pre-launch setup |
| `app.did.launch` | `NSApplicationDidFinishLaunchingNotification` | Post-launch initialization |
| `app.did.activate` | `NSApplicationDidBecomeActiveNotification` | App came to foreground |
| `app.did.deactivate` | `NSApplicationDidResignActiveNotification` | App went to background |
| `app.will.terminate` | `NSApplicationWillTerminateNotification` | Cleanup before quit |

**Example** — detect when the app returns from background:

```json
{
  "COMMAND_ID": "app.did.activate",
  "EXECUTION_MODE": "exe_script_file",
  "NAME": "MyApp"
}
```

> **Note**: App-level events have no window context. For per-window activation handling, use `WINDOW_DID_ACTIVATE_SUBCOMMAND_ID` instead.

### Window-Level Events

These fire per-window and run in the window's command context (with access to the window's UUID and controls). Configure them in `ACTIONUI_WINDOW`:

| Key | Trigger | Typical Use |
|-----|---------|-------------|
| `WINDOW_DID_ACTIVATE_SUBCOMMAND_ID` | Window becomes key (gains focus) | Reload content that may have been modified externally |
| `WINDOW_DID_DEACTIVATE_SUBCOMMAND_ID` | Window resigns key (loses focus) | Save draft state |

**Example** — refresh file lists when switching back to a window:

```json
{
  "ACTIONUI_WINDOW": {
    "JSON_NAME": "Editor",
    "IS_BLOCKING": false,
    "INIT_SUBCOMMAND_ID": "myapp.editor.init",
    "WINDOW_DID_ACTIVATE_SUBCOMMAND_ID": "myapp.editor.activated"
  }
}
```

Window-level events are especially useful in multi-window apps where each window edits a different document. Each window's activation callback runs in its own context, so `OMC_ACTIONUI_WINDOW_UUID` correctly identifies which window was activated.

---

## Related Documentation

The Command Workshop project includes additional help files in the same directory as this reference. These documents cover companion tools and utilities shipped with the engine:

| File | Description |
|------|-------------|
| [`plister--help.md`](plister--help.md) | Help for `plister`, a tool for reading and writing property lists. |
| [`command_workshop_on_linux.md`](command_workshop_on_linux.md) | What differs on Linux: supported systems, installation, the bundle layout, keys and tools that behave differently, file manager services, AppletBuilder. |
| [`defaults--help.md`](defaults--help.md) | Help for `defaults`, an applet's own settings on macOS and Linux, kept out of the user's settings under test. |
| [`open--help.md`](open--help.md) | Help for `open`, opening files, folders, URLs and applications, and showing files in the file manager, on macOS and Linux. |
| [`pasteboard--help.md`](pasteboard--help.md) | Help for `pasteboard`, a command-line interface to the macOS pasteboard (clipboard). |
| [`omc_next_command--help.md`](omc_next_command--help.md) | Help for `omc_next_command`, used to chain execution to another action handler. |
| [`omc_dialog_control--help.md`](omc_dialog_control--help.md) | Full command reference for `omc_dialog_control` – manipulate dialog controls, tables, progress, etc. |
| [`notify--help.md`](notify--help.md) | Help for `notify`, sending user notifications via Notification Center. |
| [`loco--help.md`](loco--help.md) | Help for `loco`, a localization string extraction and management tool. |
| [`filt--help.md`](filt--help.md) | Help for `filt`, a text filtering and transformation utility. |
| [`b64--help.md`](b64--help.md) | Help for `b64`, base64 encoding/decoding from command line. |
| [`alert--help.md`](alert--help.md) | Help for `alert`, displaying modal alert dialogs. |

> **Note**: These files are located in the [Documentation](https://github.com/abra-code/OMC/tree/master/Documentation) folder of the Command Workshop GitHub repository.

---


## Example Full Applets:

[Find.app](https://github.com/abra-code/FindApp)<br>
[Delta.app](https://github.com/abra-code/DeltaApp)<br>
[Xattr.app](https://github.com/abra-code/XattrApp)<br>
[Cadabra.app](https://github.com/abra-code/Cadabra)<br>

---


