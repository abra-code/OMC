# OnMyCommandCM installer

Builds `OnMyCommandCM_<version>.pkg`, which installs the Command Workshop contextual menu plug-in, `OnMyCommandCM.plugin`, into `/Library/Contextual Menu Items` for all users. Built with PackageBuilder.app.

This folder is tracked; only `build/` (the archive) and `dist/` (the packages) are gitignored, so the documents, the scripts and the installer resources all reach a clone.

The plug-in is loaded by Abracode Shortcuts (https://github.com/abra-code/Shortcuts), not by the Finder. Without a command file, `~/Library/Preferences/com.abracode.OnMyCommandCMPrefs.plist`, the plug-in loads but offers no commands, so the package's postinstall script gives the installing user the example commands when they have none (below).

## The example commands

The example command file, `OnMyCommandCM/Resources/com.abracode.OnMyCommandCMPrefs.plist`, is a resource of the plug-in target, so it ships inside the signed bundle: `OnMyCommandCM.plugin/Contents/Resources/com.abracode.OnMyCommandCMPrefs.plist`.

`scripts/postinstall.sh`, the postinstall of both documents, imports it for the user logged in at the screen, and only when that user has no `com.abracode.OnMyCommandCMPrefs` preferences:

- Installer runs it as root, but it never writes into a home folder as root. The check and the import run as the user (`launchctl asuser` with `sudo -u`, then `defaults import`), so a symbolic link the user placed in `~/Library/Preferences` cannot redirect a write made with root's rights.
- Any existing file at that path is left alone, even one that does not parse: a hand-edited command file with a typo is still the user's.
- The commands go to the user logged in at the screen. That is the person running Installer, but for `installer` run over ssh or an install by device management it is whoever is at the screen then. Nothing is added when nobody is logged in at the screen (the login window, Setup Assistant), or when the target is not the startup volume.
- Other accounts on the Mac get nothing; the file is per user.
- It always exits 0 and logs what it did to `/var/log/install.log` (lines starting `OnMyCommandCM postinstall:`): the plug-in is installed either way.

Run by hand as the logged-in user, `bash OnMyCommandCM/installer/scripts/postinstall.sh` does the same for that user, once the plug-in is installed.

## What the package guarantees

- The plug-in lands owned by `root:wheel` (`pkgbuild --ownership recommended`). Only an administrator can replace it, which is what a host that admits only root-owned plug-ins needs.
- Modes are not rewritten: the bundle folder gets the document's `0755`, and every file and folder inside keeps the mode it has in the build output. An Xcode build writes none with group or other write permission, and nothing in the build checks it, so look at a new package before shipping it: `pkgutil --expand <pkg> <dir>`, then `lsbom -p Mf <dir>/OnMyCommandCM.pkg/Bom`.
- `OVERWRITE_PERMISSIONS` is `false`, so the existing `/Library/Contextual Menu Items` folder keeps its owner and mode.
- `RELOCATABLE` is `false`, so Installer never follows Spotlight to another copy of the bundle and installs there.
- The plug-in is listed under `upgrade-bundle`: an install over an older copy replaces the whole bundle, so no stale file is left inside the signed bundle.
- The package also records the plug-in's version, so Installer skips it, without a message, when a newer copy is already installed. To go back to an older build, remove `/Library/Contextual Menu Items/OnMyCommandCM.plugin` first.

## Two documents, on purpose

| File | Signing | Payload VERIFY | Package name | Use |
|---|---|---|---|---|
| `OnMyCommandCM.pkgbld` | on, identity supplied at build time | Developer ID, hardened runtime, secure timestamp, arch, version | `OnMyCommandCM_<v>.pkg` | the real distribution build, on the signing machine |
| `OnMyCommandCM-local.pkgbld` | off | architecture and version only | `OnMyCommandCM_<v>-localtest-unsigned.pkg` | local test build on a machine with no Developer ID |

The split is needed because `--unsigned` skips only the installer signature. The payload assertions still run, so the distribution document refuses an ad-hoc signed plug-in.

Keep the two in step: any change to payload, destination or presentation belongs in both.

## The artifacts folder: archive first

The package is made from an archive, not from a regular build. `archive_plugin.sh` runs `xcodebuild archive` of the `OnMyCommandCM` scheme of `CommandWorkshop.xcworkspace` (Release, universal) into `build/OnMyCommandCM.xcarchive` beside it, checks the plug-in's signature, and prints its version, architectures and signing (authority, hardened runtime, timestamp) for the plug-in and its Command.framework:

```sh
OnMyCommandCM/installer/archive_plugin.sh
```

Both documents store their `ARTIFACTS_DIR` relative to themselves, `build/OnMyCommandCM.xcarchive/Products/Library/Contextual Menu Items`, so they work in any clone with no `--artifacts-dir`. Signing comes from the project's Release settings; on a Mac without the distribution signing settings the archive is ad hoc signed. The distribution build then signs the packaged copy itself (below); the archive is left as it is. Further arguments go to `xcodebuild`, for example `CODE_SIGN_IDENTITY=-`.

Every payload entry asserts `VERSION_FLAG`: the plug-in's `CFBundleShortVersionString` must equal the document's `PROJECT.VERSION`. That is the only check that catches a stale artifacts folder. Raise `PROJECT.VERSION` in both documents together with `Common/OmcVersion.xcconfig`.

## Distribution build

The packaged plug-in must be signed with a Developer ID Application identity, with the hardened runtime and a secure timestamp. Pass that identity as `--application-identity` and PackageBuilder 1.1 or later signs the copy it packages when the archive is ad hoc: the plug-in, its Command.framework and the framework's tools, inside out. An archive already signed with a Developer ID is packaged as it is.

In that second case the payload VERIFY looks at the plug-in's own signature only. An ad-hoc signed framework inside it would pass and fail later, at notarization, so read the Command.framework line that `archive_plugin.sh` prints before building.

Neither identity is stored in the document, so every command below needs them, `--dry-run` included; without the installer identity the build stops at the preconditions and never reaches the payload verify.

```sh
PB="/Applications/PackageBuilder.app/Contents/Resources/Agents/pkgbuilder"
ID="Developer ID Installer: <name> (<TEAMID>)"
APP_ID="Developer ID Application: <name> (<TEAMID>)"

OnMyCommandCM/installer/archive_plugin.sh
"$PB" build OnMyCommandCM/installer/OnMyCommandCM.pkgbld --dry-run --application-identity "$APP_ID" --identity "$ID"
"$PB" build OnMyCommandCM/installer/OnMyCommandCM.pkgbld --application-identity "$APP_ID" --identity "$ID"
```

### Without PackageBuilder

`makepkg.sh` is generated. It was exported from a document with no application identity, so it carries no signer for a bundle: give it an archive that is already signed with a Developer ID. It finds `resources/` relative to itself, but PackageBuilder freezes the artifacts and output folders as the absolute paths they had on the Mac that exported the script. In another clone, pass both:

```sh
D=OnMyCommandCM/installer
sh "$D/makepkg.sh" --identity "$ID" --artifacts-dir "$D/build/OnMyCommandCM.xcarchive/Products/Library/Contextual Menu Items" --output-dir "$D/dist"
```

### Notarize

Required, not optional: Abracode Shortcuts 2.3 and later, signed with a Developer ID, loads only a plug-in that is signed with a Developer ID and notarized. Installed from a package that was not notarized, the plug-in is refused, with a "signed with a Developer ID but not notarized" line in the system log. Notarize and staple the package before it is installed anywhere:

```sh
xcrun notarytool submit OnMyCommandCM/installer/dist/OnMyCommandCM_6.0.0.pkg --keychain-profile <profile> --wait
xcrun stapler staple OnMyCommandCM/installer/dist/OnMyCommandCM_6.0.0.pkg
```

## Local test build

```sh
OnMyCommandCM/installer/archive_plugin.sh
sh OnMyCommandCM/installer/makepkg-local.sh
```

In another clone, `makepkg-local.sh` needs the same `--artifacts-dir` and `--output-dir` as `makepkg.sh` above.

Lands `dist/OnMyCommandCM_<version>-localtest-unsigned.pkg`. Test only: macOS will not install it on another Mac. Do not pass `--identity` to this script; it would sign a package whose payload assertions do not check signing.

The plug-in inside is the local, ad hoc signed build. Abracode Shortcuts 2.3 and later signed with a Developer ID loads only Developer ID signed plug-ins and refuses this one, with a "not signed with a Developer ID" line in the system log. Test it with a Shortcuts built and signed locally, which accepts any valid signature.

Install it from Terminal (an administrator password is needed):

```sh
sudo /usr/sbin/installer -pkg OnMyCommandCM/installer/dist/OnMyCommandCM_6.0.0-localtest-unsigned.pkg -target /
```

Then stop ShortcutObserver and start it again from Abracode Shortcuts, or log out and back in: the Observer reads the plug-in folder once, when it starts, and keeps an already loaded plug-in until it quits.

## Regenerating the export scripts

`makepkg.sh` and `makepkg-local.sh` are generated. After editing a document:

```sh
"$PB" export-script OnMyCommandCM/installer/OnMyCommandCM.pkgbld       OnMyCommandCM/installer/makepkg.sh
"$PB" export-script OnMyCommandCM/installer/OnMyCommandCM-local.pkgbld OnMyCommandCM/installer/makepkg-local.sh
```
