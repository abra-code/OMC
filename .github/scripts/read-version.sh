#!/bin/bash
# Reads Command Workshop's version, the commit of its checkout, and the ActionUI and Python-Embedding
# versions to build with, and checks that the ref may be built and attached: a tag must be "v" and the
# version, only a tag's files can be attached to a release, and a trial against another ActionUI cannot.
# Writes version=, commit=, actionui_ref=, trial= and python_embedding_ref= to the step's outputs.
#
# Usage: read-version.sh <OMC checkout>
# Environment: REF, ATTACH and ACTIONUI_INPUT (the workflow's inputs), GITHUB_OUTPUT.

cd "$1" || exit 1

version="$(/usr/bin/sed -n 's/^OMC_BUNDLE_VERSION *= *\([0-9][0-9.]*\) *$/\1/p' Common/OmcVersion.xcconfig | /usr/bin/head -n 1)"
commit="$(/usr/bin/git rev-parse HEAD)"
actionui="$(/usr/bin/sed -n 's/^actionui=\([^ ]*\) *$/\1/p' Common/release-dependencies | /usr/bin/head -n 1)"
python_embedding="$(/usr/bin/sed -n 's/^python_embedding=\([^ ]*\) *$/\1/p' Common/release-dependencies | /usr/bin/head -n 1)"
if [ -z "$version" ] || [ -z "$commit" ]; then
    echo "::error::cannot read the version ('$version') from Common/OmcVersion.xcconfig or the commit ('$commit')"
    exit 1
fi
if [ -z "$actionui" ] || [ -z "$python_embedding" ]; then
    echo "::error::Common/release-dependencies must name the ActionUI tag ('$actionui') and the Python-Embedding tag ('$python_embedding')"
    exit 1
fi

/usr/bin/git show-ref --verify --quiet "refs/tags/$REF"
tagged=$?
if [ "$tagged" -eq 0 ] && [ "$REF" != "v$version" ]; then
    echo "::error::the tag $REF does not match the version $version in Common/OmcVersion.xcconfig (expected v$version)"
    exit 1
fi
if [ "$tagged" -ne 0 ] && [ "$ATTACH" != none ]; then
    echo "::error::$REF is not a tag: only a tag's files can be attached to a release"
    exit 1
fi

# The pinned ActionUI tag, or for a trial the ActionUI ref given, which a release cannot attach
actionui_ref="refs/tags/$actionui"
trial=""
if [ -n "$ACTIONUI_INPUT" ]; then
    if [ "$ATTACH" != none ]; then
        echo "::error::a trial against ActionUI $ACTIONUI_INPUT (not the pinned tag $actionui) cannot be attached"
        exit 1
    fi
    actionui_ref="$ACTIONUI_INPUT"
    trial="--trial"
fi

{
    echo "version=$version"
    echo "commit=$commit"
    echo "actionui_ref=$actionui_ref"
    echo "trial=$trial"
    echo "python_embedding_ref=refs/tags/$python_embedding"
} >> "$GITHUB_OUTPUT" || exit 1
echo "version $version, commit $commit, ActionUI $actionui_ref, Python-Embedding $python_embedding"
