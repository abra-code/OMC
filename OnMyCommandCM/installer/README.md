# OnMyCommandCM installer

Builds `OnMyCommandCM_<version>.pkg`, which installs the Command Workshop contextual menu plug-in, `OnMyCommandCM.plugin`, into `/Library/Contextual Menu Items` for all users. Built with PackageBuilder.app.

This folder is tracked; only `build/` (the archive) and `dist/` (the packages) are gitignored, so the documents, the scripts and the installer resources all reach a clone.

The plug-in is loaded by Abracode Shortcuts (https://github.com/abra-code/Shortcuts), not by the Finder. The package installs the plug-in only: it does not create or change the user's command file, `~/Library/Preferences/com.abracode.OnMyCommandCMPrefs.plist`, because a system package runs as root and should not write into a home folder.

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

Both documents store their `ARTIFACTS_DIR` relative to themselves, `build/OnMyCommandCM.xcarchive/Products/Library/Contextual Menu Items`, so they work in any clone with no `--artifacts-dir`. Signing comes from the project's Release settings; on a Mac without the distribution signing settings the archive is ad hoc signed, which only the local document accepts. Further arguments go to `xcodebuild`, for example `CODE_SIGN_IDENTITY=-`.

Every payload entry asserts `VERSION_FLAG`: the plug-in's `CFBundleShortVersionString` must equal the document's `PROJECT.VERSION`. That is the only check that catches a stale artifacts folder. Raise `PROJECT.VERSION` in both documents together with `Common/OmcVersion.xcconfig`.

## Distribution build

The plug-in and the Command.framework inside it must already be signed with a Developer ID Application identity, with the hardened runtime and a secure timestamp. PackageBuilder does not re-sign a plug-in bundle.

The payload VERIFY looks at the plug-in's own signature only. An ad-hoc signed framework inside it would pass and fail later, at notarization, so read the Command.framework line that `archive_plugin.sh` prints before building.

The identity is not stored in the document, so every command below needs it, `--dry-run` included; without one the build stops at the preconditions and never reaches the payload verify.

```sh
PB="/Applications/PackageBuilder.app/Contents/Resources/Agents/pkgbuilder"
ID="Developer ID Installer: <name> (<TEAMID>)"

OnMyCommandCM/installer/archive_plugin.sh
"$PB" build OnMyCommandCM/installer/OnMyCommandCM.pkgbld --dry-run --identity "$ID"
"$PB" build OnMyCommandCM/installer/OnMyCommandCM.pkgbld --identity "$ID"
```

### Without PackageBuilder

`makepkg.sh` is generated. It finds `resources/` relative to itself, but PackageBuilder freezes the artifacts and output folders as the absolute paths they had on the Mac that exported the script. In another clone, pass both:

```sh
D=OnMyCommandCM/installer
sh "$D/makepkg.sh" --identity "$ID" --artifacts-dir "$D/build/OnMyCommandCM.xcarchive/Products/Library/Contextual Menu Items" --output-dir "$D/dist"
```

### Notarize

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
