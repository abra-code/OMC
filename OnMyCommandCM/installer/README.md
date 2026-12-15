# OnMyCommandCM installer

Builds `OnMyCommandCM_<version>.pkg`, which installs the Command Workshop contextual menu plug-in, `OnMyCommandCM.plugin`, into `/Library/Contextual Menu Items` for all users. Built with PackageBuilder.app.

This folder is tracked; only `dist/` is gitignored, so the documents, the generated scripts and the installer resources all reach a clone.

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
| `OnMyCommandCM-local.pkgbld` | off | architecture and version only | `OnMyCommandCM_<v>-localtest.pkg` | local test build on a machine with no Developer ID |

The split is needed because `--unsigned` skips only the installer signature. The payload assertions still run, so the distribution document refuses an ad-hoc signed plug-in.

Keep the two in step: any change to payload, destination or presentation belongs in both.

## The artifacts folder

The plug-in is built by the "OMC Distribution" scheme of `CommandWorkshop.xcworkspace` (`../../build.sh`), which puts it in Xcode's DerivedData. The documents store this Mac's path; on another Mac, or after DerivedData was moved, pass the real one with `--artifacts-dir`:

```sh
ART="$(/usr/bin/xcodebuild -workspace CommandWorkshop.xcworkspace -scheme "OMC Distribution" \
        -configuration Release -showBuildSettings 2>/dev/null \
      | /usr/bin/awk -F' = ' '/ BUILT_PRODUCTS_DIR = /{print $2; exit}')"
```

Every payload entry asserts `VERSION_FLAG`: the plug-in's `CFBundleShortVersionString` must equal the document's `PROJECT.VERSION`. That is the only check that catches a stale artifacts folder. Raise `PROJECT.VERSION` in both documents together with `Common/OmcVersion.xcconfig`.

## Distribution build

The plug-in and the Command.framework inside it must already be signed with a Developer ID Application identity, with the hardened runtime and a secure timestamp. PackageBuilder does not re-sign a plug-in bundle.

The payload VERIFY looks at the plug-in's own signature only. An ad-hoc signed framework inside it would pass and fail later, at notarization, so check the framework too before building:

```sh
/usr/bin/codesign -dvv "$ART/OnMyCommandCM.plugin/Contents/Frameworks/Command.framework" 2>&1 | /usr/bin/grep -e Authority -e Timestamp -e flags
```

The identity is not stored in the document, so every command below needs it, `--dry-run` included; without one the build stops at the preconditions and never reaches the payload verify.

```sh
PB="/Applications/PackageBuilder.app/Contents/Resources/Agents/pkgbuilder"
ID="Developer ID Installer: <name> (<TEAMID>)"

"$PB" build OnMyCommandCM/installer/OnMyCommandCM.pkgbld --dry-run --identity "$ID" --artifacts-dir "$ART"
"$PB" build OnMyCommandCM/installer/OnMyCommandCM.pkgbld --identity "$ID" --artifacts-dir "$ART"
```

### Without PackageBuilder

`makepkg.sh` is generated, and every path it froze at export time can be overridden at run time. It finds `resources/` relative to itself.

```sh
sh OnMyCommandCM/installer/makepkg.sh --identity "$ID" --artifacts-dir "$ART" --output-dir <dist>
```

### Notarize

```sh
xcrun notarytool submit OnMyCommandCM/installer/dist/OnMyCommandCM_6.0.0.pkg --keychain-profile <profile> --wait
xcrun stapler staple OnMyCommandCM/installer/dist/OnMyCommandCM_6.0.0.pkg
```

## Local test build

```sh
sh OnMyCommandCM/installer/makepkg-local.sh
```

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
