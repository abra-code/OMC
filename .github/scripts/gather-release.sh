#!/bin/bash
# Gathers the files of every architecture in $RUNNER_TEMP/release, checks them against their .sha256
# files, and lists them in one SHA256SUMS.
#
# Usage: gather-release.sh
# Environment: VERSION, RUNNER_TEMP; the parts are in $RUNNER_TEMP/parts/release-<version>-linux-<arch>.

release="$RUNNER_TEMP/release"
/bin/mkdir -p "$release" || exit 1
for part in "$RUNNER_TEMP/parts/release-$VERSION-linux-"*; do
    case "$part" in
        *-logs) continue ;;
    esac
    # Each architecture's SHA256SUMS is replaced by one for all the files
    for file in "$part"/*; do
        case "$file" in
            */SHA256SUMS) continue ;;
        esac
        /bin/cp "$file" "$release/" || exit 1
    done
done
cd "$release" || exit 1
/usr/bin/sha256sum -c ./*.sha256 || exit 1

# Written outside the folder, then moved in: written in place, the file would exist while the list is
# made and list itself
/bin/rm -f "$RUNNER_TEMP/SHA256SUMS" || exit 1
for file in *; do
    case "$file" in
        *.sha256|SHA256SUMS) continue ;;
    esac
    /usr/bin/sha256sum "$file" >> "$RUNNER_TEMP/SHA256SUMS" || exit 1
done
/bin/mv "$RUNNER_TEMP/SHA256SUMS" SHA256SUMS || exit 1
/bin/cat SHA256SUMS
