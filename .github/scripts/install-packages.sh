#!/bin/bash
# Installs packages in a Debian, Ubuntu or Fedora container, as root.
#
# Usage: install-packages.sh <package>...
#   name       on every system
#   apt:name   on Debian and Ubuntu only
#   dnf:name   on Fedora only
#
# The same file in every repository that has it: change it in all of them.

if [ -x /usr/bin/apt-get ]; then
    system=apt
elif [ -x /usr/bin/dnf ]; then
    system=dnf
else
    echo "::error::no apt-get and no dnf on this system"
    exit 1
fi

packages=()
for package in "$@"; do
    case "$package" in
        "$system":*) packages+=("${package#*:}") ;;
        apt:*|dnf:*) ;;
        curl)
            # On Fedora only when the image has none: its curl-minimal would conflict with the curl package
            if [ "$system" = apt ] || [ ! -x /usr/bin/curl ]; then
                packages+=(curl)
            fi
            ;;
        *) packages+=("$package") ;;
    esac
done
if [ "${#packages[@]}" -eq 0 ]; then
    echo "Nothing to install on this system"
    exit 0
fi

if [ "$system" = apt ]; then
    /usr/bin/apt-get -q -y -o Dpkg::Use-Pty=0 update || exit 1
    DEBIAN_FRONTEND=noninteractive /usr/bin/apt-get -q -y -o Dpkg::Use-Pty=0 install --no-install-recommends "${packages[@]}" || exit 1
else
    /usr/bin/dnf -y -q install "${packages[@]}" || exit 1
fi
