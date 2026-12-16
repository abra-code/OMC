# Command Workshop Services Reference

## Overview

Command Workshop (formerly OMC) applets integrate with macOS **Services** via the `NSServices` array in `Info.plist`. The Command Engine uses a centralized handler to process all service invocations, routing them to the appropriate command based on the `NSUserData` value.

On Linux the same entries serve the file managers: a service that takes files appears in the Services submenu of GNOME Files, Thunar and Dolphin, and a text service is not shown (see [command_workshop_on_linux.md](command_workshop_on_linux.md#file-manager-services)).

**Key Command Workshop-Specific Requirements** (must be exact):

| Key           | Value                     | Required | Description |
|---------------|---------------------------|----------|-------------|
| `NSMessage`   | `"runOMCService"`         | Yes      | Fixed selector recognized by the Command Engine |
| `NSPortName`  | `"OMCService"`            | Yes      | Fixed Mach port name for service communication |
| `NSUserData`  | Command identifier        | Yes      | Either `NAME` (command group) or `COMMAND_ID` (specific handler) |

The Command Engine listens on the `OMCService` port upon applet launch. When a service is selected, macOS sends the `runOMCService` message. The engine extracts `NSUserData`, resolves it to a command, processes input from the pasteboard based on `NSSendTypes`, sets environment variables, and executes the command.

## `NSUserData` Resolution

- **`NAME`**: Refers to the top-level command group. Suitable when the command has no subcommands or when invoking the default handler.
- **`COMMAND_ID`**: unique string identifier for a specific subcommand. **Preferred** when multiple handlers exist in a command group, as it ensures precise dispatch.

> **Recommendation**: Use `COMMAND_ID` to avoid ambiguity and ensure the exact handler is executed.

The engine runs a service request only when its `NSUserData` is exactly the `NSUserData` of an entry in the applet's own `NSServices`, and takes that entry's `NSSendTypes`, `NSSendFileTypes` and `NSReturnTypes` for the request. A request for any other command is refused, and an entry without `NSUserData` runs nothing (before 6.0 it ran the main command).

## Input Environment Variables

| Pasteboard Type         | Environment Variable | Description |
|-------------------------|----------------------|-------------|
| `NSFilenamesPboardType` | `$OMC_OBJ_PATH`      | file/folder path or a list of file/folder paths |
| `NSStringPboardType`    | `$OMC_OBJ_TEXT`      | Selected text content |

- For multiple files: Iterate over `$OMC_OBJ_PATH`
- Text is also available via stdin if the command uses `STANDARD_INPUT_PIPE` with `__OBJ_TEXT__`.

## Output Handling

- **Return data**: Output to **stdout** — returned to the caller if `NSReturnTypes` includes `NSStringPboardType`.
- **Action-only**: Omit `NSReturnTypes` if no data return is needed.

## Example `Info.plist` Entry

```xml
<key>NSServices</key>
<array>
    <dict>
        <key>NSMenuItem</key>
        <dict>
            <key>default</key>
            <string>Show File Paths</string>
        </dict>
        <key>NSMessage</key>
        <string>runOMCService</string>
        <key>NSPortName</key>
        <string>OMCService</string>
        <key>NSUserData</key>
        <string>show.file.paths</string>  <!-- COMMAND_ID example -->
        <key>NSSendTypes</key>
        <array>
            <string>NSFilenamesPboardType</string>
        </array>
        <key>NSReturnTypes</key>
        <array>
            <string>NSStringPboardType</string>
        </array>
    </dict>
</array>
```

## Real-World Examples

### Find.app at [FindApp](https://github.com/abra-code/FindApp)
- `NSUserData`: `find.new` (corresponding to `COMMAND_ID` in Command.json)
- `NSSendTypes`: `NSFilenamesPboardType`
- Input: `$OMC_OBJ_PATH` as a directory to search

### Xattr.app at [XattrApp](https://github.com/abra-code/XattrApp)
- `NSUserData`: `Xattr` (corresponding to `NAME` in command description)
- `NSSendTypes`: `NSFilenamesPboardType`
- Input: `$OMC_OBJ_PATH` for file or folder to view extended attributes. Multiple selections processed separately.

---


**Summary**  
All Command Workshop services **must** include:

```xml
<key>NSMessage</key>
<string>runOMCService</string>
<key>NSPortName</key>
<string>OMCService</string>
<key>NSUserData</key>
<string>CommandNameOrID</string>
```
