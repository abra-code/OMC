# Linux packaging: the Swift runtime, its versions, and what a release keeps

This folder makes the Linux files of a Command Workshop release (`make-linux-release.sh`, run by
`.github/workflows/release.yml`) and holds the checks that decide when a new Swift release may be
used. This page records the rules those scripts follow, and why. Each script's header has the
details.

## One shared Swift runtime per runtime version

Swift on Linux promises no binary compatibility between releases, and a distribution's own Swift (or
a developer's toolchain) may be any release. So the engine programs (each applet's executable, the
support tools, ActionUI's helpers in AppletBuilder) do not use whatever Swift is installed. They load
the Swift runtime libraries from `/usr/lib/command-engine/swift-<runtime version>`. The package
`command-engine-swift-<runtime version>` installs that folder (`make-swift-runtime-deb.sh`, and
`make-rpms-from-debs.sh` for Fedora).

The runtime version is usually the minor release (`6.4`): its folder takes each later patch release
that is still compatible, so applets built with an earlier patch release run on the newer libraries
without a rebuild. When a patch release breaks compatibility, the minor release's folder is frozen at
the last compatible release, and programs built with a later patch release use a folder of their own
exact release (`swift-6.4.3`). `swift-runtime-versions` says which minor releases are rolling or
frozen; `build-linux.sh` reads it.

## A program needs a runtime at least as new as the Swift release it was built with

A program built with a patch release may use a symbol that only that patch release (or a later one)
exports. Swift 6.4.4, for example, added one symbol to `libswiftCore.so` that 6.4.2 does not have.
None of the 6.0 engine programs uses it, so they happen to run on 6.4.2, but a later build could, and
would then fail to start on an older runtime. Compatibility is promised in one direction only: newer
runtime, older program. So:

- The `command-engine` package requires `command-engine-swift-<runtime version>` of at least the
  Swift release the engine was built with: `Depends: command-engine-swift-6.4 (>= 6.4.4-1)` in the
  .deb (`make-engine-deb.sh`), the same `Requires` in the .rpm (`make-rpms-from-debs.sh`).
- Each applet carries the release its engine was built with (`swift_version` in
  `Contents/Frameworks/Command.framework/swift-runtime-info`). An applet's `install.sh`
  (AppletBuilder's `Contents/Resources/Linux/install.sh`) installs the runtime package from the
  applet's archive, or from the release, when the runtime is missing or older than that. A newer
  runtime is left as it is.
- The packages are installed from files, not from a package repository, so nothing upgrades them in
  the background: the installed runtime is the newest that any installed applet or AppletBuilder
  brought along. The rolling checks below are what make that one runtime safe for the older applets.

Known gap: `install-applet.sh --check` only tests that the engine starts. On a machine where the
runtime is installed but older than an applet needs, it says the packages are not installed, rather
than naming the version needed.

## Taking a new Swift patch release

Before the build moves to a new patch release of a rolling minor release (the pins are
`ACTIONUI_CI_SWIFT` in `.github/workflows/release.yml`, and ActionUI's own CI pins):

1. `check-swift-runtime-abi.sh <current runtime folder> <candidate folder>`: no library or exported
   symbol of the current runtime may be missing from the candidate. Added symbols are fine.
2. `check-swift-runtime-tests.sh <candidate folder> <tests archives...>`: the tests of the earlier
   engine releases (their tests archives, see below) must pass with the candidate's libraries loaded
   first. This catches what the symbol check cannot, such as a changed type layout.

If both pass, the candidate becomes the minor release's package (`6.4 rolling` stays). If either
fails, freeze the minor release at the current release (`6.4 frozen 6.4.2`); builds with the new
release then get a runtime folder and package of their own.

## The library search path is set when a program is linked

`build-linux.sh` links every program with its whole library search path (DT_RUNPATH): the runtime
package's folder alone in a release build, and the toolchain's folder after it in a debug build. It
leaves out the defaults swiftc and SwiftPM would add (the toolchain's folder first, `$ORIGIN`). A
folder searched before the package's, such as another Swift's `/usr/lib/swift/linux`, could hold
different versions of the same libraries, and the program would then fail to start or crash, with
nothing to tell the user why.

Nothing rewrites a program after it is linked. The scripts that put programs into bundles and
archives (`../make-applet-bundle.sh`, `make-appletbuilder.sh`, `make-tests-archive.sh`) and the CI
install check (`check-release-install.sh`) only check the path, with `../elf-runpath.py check`, and
refuse a program that has any other.

A release program therefore runs from the build folder only with the runtime package installed, or
with `LD_LIBRARY_PATH` naming the toolchain's runtime folder (`runtime_folder` in the products'
`swift-runtime-info`).

## Debug information, tests archives: kept privately for each release

Release programs, and the file manager plug-ins, ship without their debug information.
`build-linux.sh` moves it into `debug-symbols/<program>.debug` beside the products after a release
build (`../split-debug-info.sh`), much as a macOS build keeps a dSYM. Each program keeps its symbol
table, so a crash backtrace still names functions, and a `.gnu_debuglink` to its debug file.
Debuggers find the file by the program's build ID: in lldb,
`settings set target.debug-file-search-paths <debug-symbols folder>`.
`elf-runpath.py check --no-debug-info` refuses a release program that still carries debug
information, and `make-file-manager-deb.sh` such a plug-in.

`make-linux-release.sh --private <folder>` writes the files that are kept for each release but not
published:

- `command-engine-tests-<version>-<release|debug>-<arch>.tar.gz`: the tests a later Swift runtime is
  checked against (step 2 above);
- `command-engine-debug-symbols-<version>-<arch>.tar.gz`: the `.debug` files, the `.build-id` links
  debuggers search, a `build-ids` list, and the build's `swift-runtime-info`.

The release workflow keeps them as the artifact `private-<version>-linux-<arch>`, never attached to
the GitHub release. Workflow artifacts expire after 90 days: download them after each release and
keep them with that release's macOS dSYMs. Without a release's tests archives, a later Swift patch
release cannot be checked against that release's programs.
