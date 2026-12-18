#!/bin/bash
# Linux/Packaging/make-file-manager-rpm.sh - makes the Fedora package (.rpm) of one file manager plug-in
# for Command Engine applet services from its Debian package (make-file-manager-deb.sh), with the same
# plug-in file: command-engine-files-nautilus (GNOME Files), command-engine-files-thunar (Xfce) or
# command-engine-files-dolphin (KDE Plasma). A plug-in built on Debian 13 loads on Fedora 45, as the
# engine's programs do (make-rpms-from-debs.sh), so one build feeds both formats, and the .deb script
# stays the one place that decides what goes in. A released .deb can be converted later the same way.
#
# The plug-in goes where the file manager loads plug-ins from on Fedora, under /usr/lib64/ (the folder
# each plug-in's install.sh, and install-applet.sh --check, look in on such a system):
#   nautilus  nautilus/extensions-4/libcommand-services-nautilus.so
#   thunar    thunarx-3/libcommand-services-thunar.so
#   dolphin   qt6/plugins/kf6/kfileitemaction/command-services-dolphin.so
# Its Requires come from rpm's dependency generator on the plug-in (the libraries it links, in rpm's
# form "libnautilus-extension.so.4()(64bit)"), so dnf brings the file manager's libraries; Enhances
# names Fedora's file manager package, and the Dolphin plug-in recommends Qt's SVG plug-in
# (qt6-qtsvg), which draws an applet's own SVG icon, as the .deb does.
#
# Usage: make-file-manager-rpm.sh <plug-in .deb> <output folder>
#   The package is written to <output folder>/command-engine-files-<name>-<version>-<release>.<arch>.rpm,
#   with the .deb's version and release (6.0.0-1 makes 6.0.0-1).
# Needs rpmbuild (Debian's rpm package is enough) and dpkg-deb. Exit status: 0 made, 1 failed,
# 2 bad arguments.

umask 022

deb_given="$1"
output="$2"
if [ -z "$deb_given" ] || [ -z "$output" ] || [ $# -ne 2 ]; then
    printf 'Usage: %s <plug-in .deb> <output folder>\n' "$0" >&2
    exit 2
fi
if [ ! -f "$deb_given" ]; then
    printf 'No %s\n' "$deb_given" >&2
    exit 2
fi
for tool in /usr/bin/rpmbuild /usr/bin/rpm /usr/bin/dpkg-deb; do
    if [ ! -x "$tool" ]; then
        printf 'No %s\n' "$tool" >&2
        exit 1
    fi
done
deb_folder="$(CDPATH= cd -P -- "$(/usr/bin/dirname -- "$deb_given")" && pwd)"
if [ -z "$deb_folder" ]; then
    printf 'Cannot enter the folder of %s\n' "$deb_given" >&2
    exit 1
fi
deb="$deb_folder/$(/usr/bin/basename -- "$deb_given")"

package="$(/usr/bin/dpkg-deb -f "$deb" Package 2>/dev/null)"
deb_version="$(/usr/bin/dpkg-deb -f "$deb" Version 2>/dev/null)"
deb_architecture="$(/usr/bin/dpkg-deb -f "$deb" Architecture 2>/dev/null)"
if [ -z "$package" ] || [ -z "$deb_version" ] || [ -z "$deb_architecture" ]; then
    printf '%s is not a Debian package with a name, version and architecture\n' "$deb" >&2
    exit 2
fi
# Fedora's names: the file manager packages (Enhances) and Qt's SVG plug-in (Recommends)
recommends=""
# A plug-in folder that no package the plug-in requires holds is the package's own too (owned_folder)
owned_folder=""
case "$package" in
    command-engine-files-nautilus)
        plugin_name="libcommand-services-nautilus.so"
        subfolder="nautilus/extensions-4"
        enhances="nautilus"
        title="GNOME Files"
        ;;
    command-engine-files-thunar)
        plugin_name="libcommand-services-thunar.so"
        subfolder="thunarx-3"
        enhances="Thunar"
        title="Thunar (Xfce)"
        ;;
    command-engine-files-dolphin)
        plugin_name="command-services-dolphin.so"
        subfolder="qt6/plugins/kf6/kfileitemaction"
        enhances="dolphin"
        title="Dolphin (KDE Plasma)"
        recommends="qt6-qtsvg"
        # Only optional KDE packages hold this folder (kio-extras, baloo-widgets, kf6-purpose)
        owned_folder="/usr/lib64/$subfolder"
        ;;
    *)
        printf '%s is %s, not a file manager plug-in package (command-engine-files-nautilus, -thunar or -dolphin)\n' "$deb" "$package" >&2
        exit 2
        ;;
esac
# 6.0.0-1: the version before the last "-", the release after it
case "$deb_version" in
    *-*) ;;
    *)
        printf 'The version %s of %s has no Debian revision (such as 6.0.0-1)\n' "$deb_version" "$deb" >&2
        exit 1
        ;;
esac
version="${deb_version%-*}"
release="${deb_version##*-}"
case "$version$release" in
    *[!0-9A-Za-z.+~]*)
        printf 'The version %s of %s has characters an rpm version cannot have\n' "$deb_version" "$deb" >&2
        exit 1
        ;;
esac
case "$deb_architecture" in
    amd64) architecture="x86_64" ;;
    arm64) architecture="aarch64" ;;
    *)
        printf 'The architecture %s of %s has no Fedora release\n' "$deb_architecture" "$deb" >&2
        exit 1
        ;;
esac

/bin/mkdir -p -- "$output"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot make %s\n' "$output" >&2
    exit 1
fi
output_given="$output"
output="$(CDPATH= cd -P -- "$output_given" && pwd)"
if [ -z "$output" ]; then
    printf 'Cannot enter %s\n' "$output_given" >&2
    exit 1
fi
# The work folder goes into the spec file and rpmbuild's own commands unquoted (its rm -rf of the
# build root among them), and rpm expands % in it: a space there would split a path, so refuse
case "$output" in
    *[[:space:]%]*)
        printf 'The output folder %s has a space or %% in its path, which rpmbuild cannot handle: choose another\n' "$output" >&2
        exit 1
        ;;
esac
work="$(/usr/bin/mktemp -d "$output/files-rpm.XXXXXX")"
status=$?
if [ "$status" -ne 0 ] || [ -z "$work" ]; then
    printf 'Cannot make a work folder in %s\n' "$output" >&2
    exit 1
fi
/bin/mkdir -p "$work/root" "$work/rpmdb" "$work/top"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot make the folders in %s\n' "$work" >&2
    exit 1
fi
/usr/bin/dpkg-deb -x "$deb" "$work/root"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot unpack %s\n' "$deb" >&2
    exit 1
fi
# The plug-in is under the .deb's multiarch folder (usr/lib/aarch64-linux-gnu/...): exactly one
plugin=""
for candidate in "$work/root"/usr/lib/*/"$subfolder/$plugin_name"; do
    if [ -f "$candidate" ]; then
        if [ -n "$plugin" ]; then
            printf '%s holds more than one %s\n' "$deb" "$plugin_name" >&2
            exit 1
        fi
        plugin="$candidate"
    fi
done
if [ -z "$plugin" ]; then
    printf 'No usr/lib/<multiarch>/%s/%s in %s\n' "$subfolder" "$plugin_name" "$deb" >&2
    exit 1
fi

recommends_line=""
if [ -n "$recommends" ]; then
    recommends_line="Recommends: $recommends"
fi
folder_line=""
if [ -n "$owned_folder" ]; then
    folder_line="%dir $owned_folder"
fi
/bin/cat > "$work/plugin.spec" <<SPEC
Name: $package
Version: $version
Release: $release
Summary: Command Engine applet services in $title
License: Proprietary
AutoProv: no
Enhances: $enhances
$recommends_line
%global debug_package %{nil}
%global __strip /bin/true
%global __brp_strip /bin/true
%global __os_install_post %{nil}
# A copy installed by hand (the plug-in's install.sh) or another package version holds the same file:
# no /usr/lib/.build-id links, which would clash
%global _build_id_links none

%description
Adds a Services submenu with the Command Engine applets' file services to the right-click menu of
$title, and Launch <Name> for a selected applet bundle.

%install
/bin/mkdir -p %{buildroot}/usr/lib64/$subfolder
/bin/cp $plugin %{buildroot}/usr/lib64/$subfolder/$plugin_name
# Executable, as Fedora installs shared libraries: rpm's dependency generator reads only executable files
/bin/chmod 755 %{buildroot}/usr/lib64/$subfolder/$plugin_name

%files
$folder_line
%attr(0755,root,root) /usr/lib64/$subfolder/$plugin_name
SPEC
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot write %s\n' "$work/plugin.spec" >&2
    exit 1
fi

/usr/bin/rpmbuild --dbpath "$work/rpmdb" --define "_topdir $work/top" --target "$architecture-linux" -bb "$work/plugin.spec" > "$work/rpmbuild.log" 2>&1
status=$?
if [ "$status" -ne 0 ]; then
    printf 'rpmbuild of %s failed (status %s); its log: %s\n' "$package" "$status" "$work/rpmbuild.log" >&2
    /usr/bin/tail -20 "$work/rpmbuild.log" >&2
    exit 1
fi
rpm_name="$package-$version-$release.$architecture.rpm"
built="$work/top/RPMS/$architecture/$rpm_name"
if [ ! -f "$built" ]; then
    printf 'rpmbuild made no %s (see %s)\n' "$rpm_name" "$work/top/RPMS" >&2
    exit 1
fi
# The libraries it links must be among its Requires, or dnf would install it without them
requires="$(/usr/bin/rpm --dbpath "$work/rpmdb" -qp --requires "$built" 2>/dev/null)"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'rpm cannot read the Requires of %s\n' "$built" >&2
    exit 1
fi
case "$requires" in
    *".so."*"(64bit)"*) ;;
    *)
        printf 'rpm found no library the plug-in links among the Requires of %s:\n%s\n' "$built" "$requires" >&2
        exit 1
        ;;
esac
/bin/cp -- "$built" "$output/$rpm_name"
status=$?
if [ "$status" -ne 0 ]; then
    printf 'Cannot copy %s into %s\n' "$rpm_name" "$output" >&2
    exit 1
fi
/bin/rm -rf -- "$work"
printf 'Requires of %s:\n%s\n' "$package" "$requires"
printf 'The package: %s\n' "$output/$rpm_name"
exit 0
