# Command Workshop on Linux

Command Workshop (formerly OMC) 6.0 runs applets on Linux as well as on macOS. An applet's commands, scripts and ActionUI JSON windows are the same files on both systems; this guide lists what is different on Linux: the systems it runs on, installation, the applet bundle, the command keys and tools that behave differently, file manager services, AppletBuilder, and testing.

## Supported systems

- **Distributions:** Debian 13, Ubuntu 26.04 and Fedora 45, or newer. Releases are built on Debian 13 (glibc 2.41) and checked on all three.
- **Desktop:** GTK 4.18 and libadwaita 1.7 (GNOME 48) or newer; the packages bring them. Windows are GTK 4 and libadwaita windows. KDE Plasma and Xfce run applets too, and their file managers get Services menus (see below).
- **Architectures:** x86_64 and aarch64.

## Installation

The release has, for each architecture:

| File | What it is |
|---|---|
| `AppletBuilder-<version>-linux-<arch>.tar.gz` | AppletBuilder.app and its `install.sh` |
| `command-engine` (.deb, .rpm) | the system libraries every applet needs |
| `command-engine-swift-<runtime version>` (.deb, .rpm) | the Swift runtime libraries the engine loads |
| `command-engine-files-nautilus`, `-thunar`, `-dolphin` (.deb, .rpm) | Services menus for GNOME Files, Thunar and Dolphin |

Unpack the AppletBuilder archive and run `./install.sh`. It shows on one screen what it will install, each package marked required or optional, and asks once. Then it installs `command-engine` and the Swift runtime package with apt or dnf when they are missing or older, with the libraries the applet uses, in one step (`sudo` asks for an administrator password once), copies AppletBuilder.app to `~/Applications`, and adds it to the desktop's app list. Options: `--to <folder>`, `--no-register`, `--no-plugin`, `--yes` (install without asking), `--packages <folder>`.

An applet's `install.sh` installs the file manager plug-in itself: it gives every applet's folder a "Launch <Name>" item in the file manager's menu, and shows the Services of an applet that has them (below). To install one by hand: `sudo apt install ./command-engine-files-nautilus_<version>-1_<arch>.deb` on Debian and Ubuntu, or `sudo dnf install ./command-engine-files-nautilus-<version>-1.<arch>.rpm` on Fedora (or `-thunar`, `-dolphin`); then restart the file manager (`nautilus -q`, `thunar -q`).

### Installing an applet

Every applet carries `Contents/Linux/install-applet.sh`:

```sh
MyApplet.app/Contents/Linux/install-applet.sh --check              # what is missing
MyApplet.app/Contents/Linux/install-applet.sh --install-packages   # install the system packages it needs
MyApplet.app/Contents/Linux/install-applet.sh --register           # add it to the desktop's app list
MyApplet.app/Contents/Linux/install-applet.sh --unregister
```

`--register` writes a desktop entry (`~/.local/share/applications/<CFBundleIdentifier>.desktop`), installs the applet's icon, lists its file services for the file manager plug-ins, and gives the applet folder its icon. At first launch an applet that is not on the app list asks whether to add it (Add, Not Now, Never); its own menu has Add to Desktop and Remove from Desktop.

### Declaring what an applet needs

An applet declares the libraries and programs it needs from the system, beyond the packages every applet needs, in the Info.plist list `CommandAppletLinuxDependencies`. `install-applet.sh` and the `install.sh` of the applet's archive show what is missing, with its reason, and install its package:

```xml
<key>CommandAppletLinuxDependencies</key>
<array>
    <dict>
        <key>library</key>
        <string>libarchive.so.13</string>
        <key>packages</key>
        <dict>
            <key>debian</key>
            <string>libarchive13t64</string>
            <key>fedora</key>
            <string>libarchive</string>
        </dict>
        <key>reason</key>
        <string>Opens and creates archives</string>
    </dict>
    <dict>
        <key>program</key>
        <string>/usr/bin/file</string>
        <key>packages</key>
        <dict>
            <key>debian</key>
            <string>file</string>
            <key>fedora</key>
            <string>file</string>
        </dict>
        <key>reason</key>
        <string>Names the kind of a file</string>
        <key>optional</key>
        <true/>
    </dict>
</array>
```

| Key | Value |
|---|---|
| `library` or `program` | One of the two: a shared library's soname, or a program's full path |
| `packages` | The package that has it, by system: an `ID` of `/etc/os-release`. `debian` also stands for Ubuntu and other systems that name it in `ID_LIKE`; a system's own key, such as `ubuntu`, comes first |
| `reason` | What the applet uses it for, shown to the user. May be left out |
| `optional` | `true` when the applet works without it: it is offered (`--no-optional` leaves it out), and `--check` does not count it as missing. May be left out |
| `desktops` | A list of the desktops that need it, by their names in `XDG_CURRENT_DESKTOP`, such as `GNOME`, `KDE` or `XFCE`; upper or lower case does not matter. On another desktop it is not offered and not missing. May be left out: then every desktop needs it |

Use `desktops` for what belongs to one desktop, such as a program that only GNOME's file manager starts: its package can bring much of that desktop with it. Where there is no desktop session, such as over ssh, the scripts cannot tell which desktop it is: they do not install such a package, and say so.

A package is one plain package name. Anything else a package manager accepts, such as an option, a path or a version, is refused: **Build** stops with an error.

AppletBuilder adds to the list at each build, and never changes what the author wrote: WebKitGTK for a WebView and libshumate for a Map, WebKitGTK as optional for a QuickLook (it shows PDF and HTML files with it), with their packages, and, when it builds on Linux, the libraries the applet's own programs link, with the package that has each on that system. So an applet with programs of its own, built on Debian or Ubuntu, needs its Fedora packages added by hand or by a build on Fedora. A `CommandEngineLinuxRequires` list from AppletBuilder 6.0 is moved into the new one.

### Distributing an applet

An applet for Linux is published as an archive per architecture, `<Name>-<version>-linux-<arch>.tar.gz` (`x86_64`, `aarch64`), holding the applet and `install.sh`. The user unpacks it and runs `./install.sh`, which installs the `command-engine` and Swift runtime packages when they are missing, downloading them from the Command Workshop release the applet was built with and checking them against checksums recorded in the archive, copies the applet to `~/Applications` and registers it. It also installs the plug-in of the desktop's file manager, for the applet folder's "Launch <Name>" item and any Services the applet has (optional on its screen; `--no-plugin` leaves it out), and quits GNOME Files or Thunar when it is running so that it loads the plug-in. Everything it will do is on one screen, and it asks once.

On a Linux machine with AppletBuilder installed from a release, AppletBuilder makes that archive:

```sh
AB="$HOME/Applications/AppletBuilder.app/Contents/Resources/Linux"
"$AB/make-applet-linux-release.sh" MyApplet.app dist/
```

It builds a copy of the applet (the applet given is not changed), runs its tests (`Tests` beside the applet, or `--tests <folder>`; `--no-tests` skips them), and writes `dist/MyApplet-<version>-linux-<arch>.tar.gz` with its `.sha256`. The version is the applet's `CFBundleShortVersionString`. Run it once on each architecture, or make the other architecture's archive on the same machine with `--engine-from <AppletBuilder.app>`, naming the AppletBuilder of the same release for that architecture, unpacked from its `AppletBuilder-<version>-linux-<arch>.tar.gz`. A build compiles nothing: it copies AppletBuilder's engine into the applet, so the script builds and tests with this machine's engine, then puts in the other one. An applet with programs or libraries of its own, such as an embedded Python or a helper tool, is refused, since those are built for one architecture. The other architecture's programs do not run during this, so try that archive on such a machine before publishing it. The same script in the macOS AppletBuilder makes the Linux archives on a Mac: there `--engine-from` is required and names the Linux AppletBuilder of the archive's architecture; the applet is built and tested on macOS, then given that AppletBuilder's Linux engine. The engine must be a release build: an applet built with a debug engine is refused. `make-applet-archive.sh` in the same folder makes an archive from an applet built already; with `--packages <folder> --include-packages` it puts the packages themselves into the archive, for machines without network access.

## The icon

On Linux an applet's icon is `Contents/Resources/<CFBundleIconFile>.svg`, or a `.png` of at most 512 pixels when there is no SVG. `.icns` and `Assets.car` are for macOS and are not used. Prefer the SVG: it is sharp at every size, and small.

AppletBuilder writes the icon when you create an applet with one, and when you choose one in the General tab, on macOS as well as on Linux. **Build does not make it.** What the Linux applet gets depends on the file you choose:

| Chosen file | Linux icon |
|---|---|
| Icon Composer `.icon` | A flat SVG: the icon's own background and layers on a Linux tile |
| `.svg` | That SVG |
| `.icns` or `.png` | A PNG |

On macOS an `.svg` or a `.png` becomes only the Linux icon; the Mac icon stays as it was.

So one `.icon` gives an applet both its macOS and its Linux icon. AppletBuilder's own icons come with their SVG.

### An applet made before it had a Linux icon

Choose its `.icon` again in the General tab (on macOS this needs Xcode, which compiles the macOS icon), or make only the SVG with the `icedit` tool that is in AppletBuilder. It needs neither Xcode nor macOS:

```sh
AB=/Applications/AppletBuilder.app/Contents    # on Linux: "$HOME/Applications/AppletBuilder.app/Contents"
"$AB/Library/Python/bin/python3" -B "$AB/Library/icedit/icedit" compose_linux MyApplet.icon \
    --output MyApplet.app/Contents/Resources/MyApplet.svg
```

The SVG has to have the name in `CFBundleIconFile`. For one of AppletBuilder's own icons, copy `Contents/Resources/Icons/<Name>.svg` from AppletBuilder. On macOS sign the applet again afterward: **Build** does.

A layer that is an image in the `.icon` stays an image inside the SVG, so the file is larger, and sharp only up to that image's size.

### The tile

Without other settings the icon gets the standard rounded tile in its own background color, with a darker lower edge. [ICEdit](https://github.com/abra-code/ICEditApp) shows this Linux look and can change the tile; so can `icedit` (`linux_templates`, `set_linux_template`, `set_linux_fill`, `set_linux_side`). The settings are kept in the `.icon`, in `linux.json`, and AppletBuilder uses them. Icon Composer removes that file when it saves the icon.

## The applet bundle

The bundle has the macOS layout, with the executable in `Contents/Linux` instead of `Contents/MacOS`:

```
MyApplet.app/
  Contents/
    Info.plist                     XML, never binary
    Linux/MyApplet                 the executable (CFBundleExecutable, the bundle's name)
    Linux/install-applet.sh
    Frameworks/Command.framework/  the engine, with its tools in Support/ and the licenses of its parts in Licenses/
    Resources/                     Command.json, scripts, ActionUI JSON, Credits.md, the icon
    Library/                       embedded Python, Python packages (optional)
```

- **Icon:** `CFBundleIconFile` names an `.svg` or a `.png` in `Resources`; see [The icon](#the-icon).
- **No signing:** a Linux applet is not code signed, notarized or thinned.
- **One system per bundle:** the engine in `Frameworks` is built for one system. To move an applet between macOS and Linux, copy the bundle and build it with AppletBuilder on the other system: the build replaces the other system's executable, engine and embedded Python with its own, and lists any other program in the applet that was built for the other system (the applet's own helpers, compiled Python modules), which the author rebuilds. Commands, scripts and windows need no change unless they use a macOS-only feature listed below.
- **Embedded Python** is a Linux build, in `Contents/Library/Python`, as on macOS.

## Commands and scripts

### Scripts and the shell

- Shell commands and `.sh` files run with `/bin/bash` started as `sh` (POSIX mode); on macOS `/bin/sh` is a different shell. Write portable POSIX shell, or name the shell with the file's extension.
- Script files run by extension: `.sh` (bash), `.bash`, `.zsh`, `.dash`, `.csh`, `.tcsh` (each needs its shell installed), `.pl` (`/usr/bin/perl`), `.rb` (`/usr/bin/ruby`), `.py` (the applet's embedded Python, else `/usr/local/bin/python3`, else `/usr/bin/python3`).
- AppleScript (`.applescript`, `.scpt`, `exe_applescript`) and JavaScript for Automation (`.js`, `.mjs`) are macOS only.

### Keys that behave differently

| Key or value | On Linux |
|---|---|
| `EXECUTION_MODE` `exe_applescript`, `exe_applescript_with_output_window` | not run; the engine logs that the system has no AppleScript |
| `EXECUTION_MODE` `exe_terminal`, `exe_iterm` | the command runs in the first terminal found: `xdg-terminal-exec`, `x-terminal-emulator`, `gnome-terminal`, `ptyxis`, `kgx`, `konsole`, `xfce4-terminal`, `xterm`; the terminal options (new window, bring to front, iTerm's shell) are ignored |
| `ACTIVATION_MODE` `act_finder_window` and the `*_not_finder_window` modes | there is no Finder window context: `act_finder_window` never activates, the others exclude nothing |
| `ACTIVATE_ONLY_IN`, `NEVER_ACTIVATE_IN` | the front application is the applet itself or unknown, so these cannot select other applications |
| `REQUIRED_MAC_OS_MIN_VERSION`, `REQUIRED_MAC_OS_MAX_VERSION` | ignored |
| `PASTE_AFTER_EXECUTION` | nothing is pasted (Wayland lets no app send keystrokes to another); the engine logs it |
| `REFRESH_PATH` | ignored |
| `END_NOTIFICATION` | shown as an alert |
| Window position keys (`WINDOW_POSITION`, `ABSOLUTE_POSITION_*`, `FRACT_POSITION_*`) | the desktop places windows |

### Paths and variables

- `OMC_APP_DATA_PATH` is `$XDG_DATA_HOME/<CFBundleName>`, else `~/.local/share/<CFBundleName>` (on macOS `~/Library/Application Support/<CFBundleName>`). The engine does not create it.
- `OMC_FRONT_PROCESS_ID` and `OMC_FRONT_APPLICATION_NAME` name the applet itself or are empty.
- Use the variables, never a hard-coded `~/Library/...` path, and the engine's tools below instead of macOS commands, and one script serves both systems.

## Windows, menus and dialogs

- **ActionUI JSON windows** look and behave like GNOME windows. The ActionUI JSON Guide marks the elements and properties that differ or are absent on Linux; SF Symbols names are drawn with matching Material Symbols. `QuickLook` shows a file with ActionUI's own elements: pictures, sound, video, PDF, HTML, Markdown, tables and text; another file, such as an Office document, has its icon, name and size, and a button that opens it. `Chat` has all its transports except `acp`, which starts an agent on the same computer and is macOS only; it cannot play voice messages.
- **Menus:** the applet's menu is in each window's header bar: New, Open, Open Recent, the items of the applet's `MainMenu.json`, or of `MainMenu-linux.json` when the applet has one (its Commands menu among them), Add to Desktop or Remove from Desktop, About, Quit. There is no menu bar status item and no Dock menu. Ctrl takes the place of Command in shortcuts.
- **Alerts** are libadwaita dialogs: Enter is the default button, Escape the cancel button.
- **Open and save panels** are the desktop's file chooser. A save panel adds no extension to the name, and a choice of files and folders returns files only.
- **Application events:** `app.will.launch`, `app.did.launch` and `app.will.terminate` arrive as on macOS; `app.did.activate` and `app.did.deactivate` do not.
- **No window, no applet:** an applet quits when its last window closes and no command is running, because its menu is in its windows. When the main command asks for a file at launch and the user cancels, the applet quits too. If its `MainMenu.json` has its own New (a `CommandGroup` replacing `new`), the first command in that group runs instead (since 6.1.1), so an applet that makes documents opens an empty one. An integration test's launch does neither.
- **One instance:** a second launch of an applet whose `CFBundleIdentifier` is a valid reverse-DNS name hands its files to the running one.

## Tools

The engine's tools in `$OMC_OMC_SUPPORT_PATH`:

| Tool | On Linux |
|---|---|
| `omc_dialog_control`, `omc_next_command`, `plister`, `b64`, `filt`, `loco` | as on macOS, except: `omc_dialog_control`'s `omc_invoke` is macOS only, and `omc_move` on a window does nothing |
| `defaults` | an applet's own settings, kept as JSON files in `~/.config` ([defaults--help.md](defaults--help.md)) |
| `open` | opens files, folders and applications with the desktop's defaults ([open--help.md](open--help.md)) |
| `pasteboard` | named pasteboards are files; `general` is the desktop clipboard, reached through the running applet, on Wayland only while it has a window in front; there is no find pasteboard ([pasteboard--help.md](pasteboard--help.md)) |
| `alert` | the same options and exit codes, shown as a libadwaita dialog in a window of its own (a separate program, as on macOS: the applet keeps running); `--level` shows no icon, and a `stop` alert with a cancel button shows its OK button in red |
| `notify` | the same options, sent to the desktop's notification server; it shows the applet's name and icon, `--sound default` plays the desktop's message sound and other sound names play nothing; `--button` and `--user-info` do nothing, as on macOS ([notify--help.md](notify--help.md)) |

## File manager services

An applet's file services (its `NSServices` entries that take files, as AppletBuilder's Services pane writes them) appear in the file manager's context menu, in a **Services** submenu, when the plug-in package for that file manager is installed and the applet is on the desktop's app list:

- GNOME Files (Nautilus 43 or newer), Thunar 4.16 or newer, and Dolphin (KDE Frameworks 6).
- A service shows for the kinds of files its `NSSendFileTypes` name (folders, images, any file, ...); a text service is a macOS Services menu item only.
- A type that Command Workshop does not know on Linux (a Word document, reStructuredText, ...) needs a MIME type: declare it in the applet's `UTImportedTypeDeclarations` (or `UTExportedTypeDeclarations`, for a type of its own) with a `public.mime-type` tag, as on macOS. Files of a type with no known MIME type do not get the service, and a service none of whose types has one is left out of the menu, with a message when the applet is added to the desktop. The same declarations count for the types in `CFBundleDocumentTypes`, which the file manager's Open With offers the applet for.
- A service for any file or folder (`public.item`, or the older `NSFilenamesPboardType`) shows for every selection. That adds a menu item only: the applet is offered to open files just for the types its `CFBundleDocumentTypes` name, and its desktop entry leaves out "any file" types, so it never becomes the default application for every file.
- Selecting one applet bundle adds **Launch <Name>**.
- The file manager runs `<applet> --command-service <command id> <files>`; the applet runs the service only if its Info.plist declares it.

The [services reference](omc_services_reference.md) describes the `NSServices` entries.

## AppletBuilder on Linux

AppletBuilder is the same application, with its embedded Python built for Linux. What differs:

- **Build** skips signing, notarization, quarantine removal and thinning; it writes the Info.plist as XML and `CommandAppletLinuxDependencies`. It warns when the applet has no Linux icon but does not make one (see [The icon](#the-icon)). The Build & Run pane has **Add To Desktop** in place of the signing rows; Min macOS is not shown.
- **Open** uses a folder chooser: choose the `.app` folder.
- **External editor:** the default is the system's default application for the file.
- The `appletbuilder` command-line tool (`Contents/Resources/Agents/appletbuilder`) works the same; `build --thin` is skipped.

## Testing

- `omctest` runs handler tests with bash ([omctest_guide.md](omctest_guide.md)).
- `omcitest` drives a running applet through the engine's test surface, which only a debug build of the engine has; a release engine refuses the test launch ([omcitest_guide.md](omcitest_guide.md)).
