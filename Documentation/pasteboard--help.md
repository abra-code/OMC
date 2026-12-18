./pasteboard --help

```
NAME
	pasteboard - set or get Mac OS X pasteboard string

SYNOPSIS
	pasteboard "Pasteboard Name" put[set]|get "String To Set"

DESCRIPTION
	pasteboard allows you set or get a string in Mac OS X pasteboard
	It supports private (named) pasteboards as well as global "general" and "find" pasteboards
	It can be used for interprocess communication through private pasteboards
	You can use either "put" or "set" command for putting the string in the pasteboard
```

## On Linux

The same command line, from a program (`pasteboard/linux/pasteboard.c` in the repository) in the framework's Support folder:

- A named pasteboard is a file in a private folder of the user's: `$XDG_RUNTIME_DIR/omc-pasteboards` (which lives as long as the login session, as macOS's pasteboard server does), or `${TMPDIR:-/tmp}/omc-pasteboards-<user id>` when `XDG_RUNTIME_DIR` is not set; `OMC_PASTEBOARD_PATH`, a folder, takes their place. Any name works, `/` and spaces included.
- `put`/`set` with a string stores it as given; with no string, stdin as it comes. `get` prints the value with nothing added; a pasteboard never written prints nothing.
- `general` is the desktop's clipboard, reached through the applet that runs the command: a command-line tool cannot keep the clipboard on Wayland after it exits, so the running applet takes it and serves it. So:
  - It works from the applet's commands only (they have `OMC_APP_PROCESS_ID`); from a terminal it fails with exit status 1.
  - On Wayland the desktop lets only an app with a window in front change or read the clipboard: set it from a command run from the applet's window or menu. Without one, `set` has no effect and `get` prints nothing (both exit 0, as the applet cannot tell).
  - The text stays on the clipboard after the applet quits when the desktop keeps it, as GNOME does; elsewhere that depends on the desktop's clipboard manager.
  - A command that the applet waits for (`WAIT_FOR_TASK_COMPLETION`) can set the clipboard, but `get` there reads only text the applet itself put on the clipboard; another app's clipboard fails with a message (exit status 1).
  - Text only, as on macOS; `set` refuses text that is not UTF-8.
- Linux has no `find` pasteboard: `find` is a named pasteboard there.
- A name that merely starts with `general` (`generalNotes`) is a named pasteboard on Linux; on macOS it is the general pasteboard. Use other names for your own pasteboards.

**Tests.** In an OMC test launch (`appletbuilder itest`), every pasteboard, `general` included, is the run's own, on both systems, and the engine reads the run's `general` as the clipboard. On Linux the run's pasteboards are files in the run's own folder (`OMC_PASTEBOARD_PATH`), so they go with it.
