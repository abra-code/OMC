# Nib UI Files in Command Workshop Applets

> **Removed in 6.0.** Nib dialogs (`NIB_DIALOG`) and `MainMenu.nib` no longer run: the engine refuses a `NIB_DIALOG` command with an alert, and applets build their menu bar in code. This page describes the old format only so that applets made before 6.0 can be converted; follow the [migration guide](nib_to_actionui_migration.md).

Nib files (`.nib`) are Interface Builder documents used to define UI with AppKit controls. They were the way to build Command Workshop (formerly OMC) applet dialogs before ActionUI JSON was introduced.

## Editing

Nib files must be edited in **Xcode** using Interface Builder. Use the "Edit" button in AppletBuilder to open the selected nib in Xcode.

**Recommended format:** Use bundled `.nib` (a directory containing `designable.nib` and `keyedobjects.nib`). This format allows in-place editing — Xcode can open and save directly without recompilation.

## Making Controls Interactive with Command Workshop

Standard AppKit controls (NSButton, NSTextField, etc.) inserted in Interface Builder are not connected to Command Workshop commands. To make a control interactive, **rename its class** from the NS version to the corresponding OMC version in Xcode's Identity Inspector:

| Standard Class | OMC Class | Purpose |
|---------------|-----------|---------|
| NSButton | OMCButton | Triggers a command on click |
| NSTextField | OMCTextField | Text input with command on Enter |
| NSSecureTextField | OMCSecureTextField | Password input |
| NSComboBox | OMCComboBox | Editable combo box |
| NSPopUpButton | OMCPopUpButton | Popup menu |
| NSSearchField | OMCSearchField | Search field |
| NSSlider | OMCSlider | Slider control |
| NSTableView | OMCTableView | Table with selection/double-click commands |
| NSTextView | OMCTextView | Multi-line text |
| NSImageView | OMCImageView | Image display |
| NSView (Custom View) | OMCWebKitView | Web content (see note below) |
| NSBox | OMCBox | Container box |
| NSView | OMCView | Generic container |
| NSProgressIndicator | OMCProgressIndicator | Progress bar |

**Purely decorational controls** (labels, static images, separators) do not need to be renamed to OMC versions.

**OMCWebKitView note:** Do not insert a WKWebView in Interface Builder. Apple's WKWebView cannot be reconfigured after instantiation from a nib. Instead, insert a **Custom View** (NSView) and change its class to `OMCWebKitView`. The OMC class creates and manages the WKWebView internally.

**Which pages may run commands:** `OMC.execute()` (the `OMC` script message) and `window.omc_env` work only in pages from where the applet loaded its page: any local file (`file://`), or the same scheme, host and port as the web address the applet set (in the nib or with `omc_dialog_control`), including where the server redirected that address. A frame from another site inside the page, or a page of another site reached through a link, cannot run commands and does not see `omc_env`; the engine logs "ignored a command request" when one tries.

**Web page values:** when a command runs from the window, the text of every page element with the class `OMC` and an `id` is exported as `$OMC_NIB_WEBVIEW_<TAG>_ELEMENT_<ID>_VALUE` (the id in uppercase, other characters than A-Z and 0-9 turned into `_`), only while the shown page is one that may run commands. In command text, `__NIB_WEBVIEW_<TAG>_ELEMENT_<ID>_VALUE__` is escaped with the command's `ESCAPE_SPECIAL_CHARS` mode unless the web view sets its own `escapingMode`.

## Connecting Controls to Commands

After renaming a control to its OMC class, add **User Defined Runtime Attributes** in Xcode's Identity Inspector:

- **commandID** (String) — the command identifier to execute when the control is activated. Tables use **selectionCommandID** and **doubleClickCommandID** instead.
- **escapingMode** (String) - how to escape the control's value for the script. It applies to the control's placeholder in command text (`__NIB_DIALOG_CONTROL_<TAG>_VALUE__`, `__NIB_TABLE_<TAG>_COLUMN_<N>_VALUE__`) and replaces the command's `ESCAPE_SPECIAL_CHARS` there. The default is `esc_none`: the value goes into the command exactly as typed or set, so a quote, `;` or `$(...)` in it becomes part of the command. Set `esc_wrap_with_single_quotes_for_shell` (or `esc_for_applescript`) when the value can hold such characters, or read the `$OMC_NIB_...` environment variable in a script, which is never escaped and needs none. Validate in AppletBuilder warns about a placeholder whose control does not set escapingMode; set it to `esc_none` explicitly when the text around the placeholder already makes every value safe.
- **tag** (Number) — numeric identifier for reading/writing control values from scripts. Most controls can use the native Tag field (Identity Inspector → View → Tag) instead; classes without a native tag attribute (`OMCBox`, `OMCIKImageView`, `OMCPDFView`, `OMCProgressIndicator`, `OMCTextView`, `OMCView`, `OMCWebKitView`) must set it as this runtime attribute.

**When is a tag needed?** Only when your script needs to interact with the control — reading its value via environment variables or setting its value/state via `omc_dialog_control`. An OMCButton that simply triggers a command but is never enabled/disabled/hidden from a script does not need a unique tag.

For detailed property reference, see:

- [Command Workshop Controls — User Defined Runtime Attributes](omc_controls_user_defined_runtime_attributes.md)

## Accessing Control Values from Scripts

Control values are available as environment variables:

- `$OMC_NIB_DLG_GUID` — the window UUID (pass to `omc_dialog_control`)
- `$OMC_NIB_DIALOG_CONTROL_<ID>_VALUE` — value of control with given tag
- `$OMC_NIB_TABLE_<ID>_COLUMN_<n>_VALUE` — selected-row value from table column `n` (1-based; column 0 = all columns tab-joined)

## Escaping Modes

| Mode | Description |
|------|-------------|
| `esc_none` | No escaping |
| `esc_with_backslash` | Backslash-escape special characters |
| `esc_with_percent` | Percent-encode special characters |
| `esc_with_percent_all` | Percent-encode all characters |
| `esc_for_applescript` | Escape for AppleScript strings |
| `esc_wrap_with_single_quotes_for_shell` | Wrap in single quotes for shell |

## Command File Integration

Nib dialogs are connected via a `NIB_DIALOG` dictionary in the command file (`Command.json`, or `Command.plist` in an older applet; shown here as property list XML):

```xml
<key>NIB_DIALOG</key>
<dict>
    <key>NIB_NAME</key>
    <string>MyDialog</string>            <!-- .nib bundle in Base.lproj/ -->
    <key>IS_BLOCKING</key>
    <false/>                             <!-- false = modeless window -->
    <key>INIT_SUBCOMMAND_ID</key>
    <string>MyApp.dialog.init</string>
    <key>END_OK_SUBCOMMAND_ID</key>
    <string>MyApp.dialog.ok</string>
    <key>END_CANCEL_SUBCOMMAND_ID</key>
    <string>MyApp.dialog.cancel</string>
</dict>
```
