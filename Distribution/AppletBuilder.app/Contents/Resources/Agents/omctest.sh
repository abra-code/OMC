#!/bin/sh
# omctest.sh - the OMC applet test harness library.
#
# A test file is plain POSIX sh. It sources this library, drives an applet's real
# handler scripts inside a simulated OMC environment, and asserts on everything
# those handlers touch: model files, state directories, exit codes, and what they
# wrote toward the window.
#
# Three sourcing modes, decided by the bootstrap block at the very end of this
# file (ordered and exclusive):
#
#   1. OMCTEST_PREPARED=1 in the environment - the runner has already built the
#      mock environment for this test file. Define functions, attach to it.
#   2. OMCTEST_RUNNER=1 - being sourced by "appletbuilder test" (or by
#      applet_build --test) for the runner functions only. Define functions and
#      do nothing else.
#   3. Neither - standalone mode. Locate the .app, build the whole environment
#      for this one file, install the cleanup trap, and carry on. This is what
#      makes "OMCTEST_APP=./My.app OMCTEST_LIB=... sh Tests/10-x.test.sh" work.
#
# A test-file child inherits BOTH variables from the runner, which is why
# OMCTEST_PREPARED is tested first and wins.
#
# Test-author guide: Documentation/omctest_guide.md.
#
# Dialect: everything here, and every stub emitted from here, runs under
# /bin/sh - macOS bash 3.2 in POSIX mode. No arrays, no process substitution,
# no bash 4 parameter expansions. Validate with "/bin/sh -n" (never "bash -n")
# and with scan_bash4_isms from lib.validate.sh.

# 2 added omc_control_defaults. 3 isolates $HOME into the per-file scratch and
# exports OMCTEST_HOME - a GUARANTEE rather than a helper, and the reason it
# gets a version of its own: an applet whose state lives under $HOME can only
# be tested safely on a harness that provides it, and "safely" here means "does
# not silently rewrite the developer's own configuration". A test file that
# depends on that isolation should assert this minimum rather than assume it.
#
# 4 extends that same guarantee to the two places $HOME could not reach, and is
# likewise a GUARANTEE a test file may assert:
#   - NAMED PASTEBOARDS are isolated per file per run. Superseded by 6, which
#     keeps them in the scratch instead of namespacing them in the pasteboard
#     server; a file asserting >= 4 for this reason still gets what it asked for.
#   - ui_reset no longer DROPS the three diagnostic logs. It carries them
#     forward, so ui_unknown_writes / ui_suspect_writes / ui_errors answer for
#     the whole file rather than for whatever happened since the last reset -
#     which, in a file that resets between sections, was frequently nothing at
#     all, and the closing "no undeclared ids" check passed vacuously.
#
# 5 exports OMC_APP_PROCESS_ID, which the engine added to its always-exported set:
# the pid of the applet process itself, as opposed to the frontmost app's
# OMC_FRONT_PROCESS_ID. Handlers use it to ask whether the instance that owns a
# piece of state is still running, so the harness stands its own per-file process
# in for the applet - alive for exactly as long as the file runs.
# 6 makes NAMED PASTEBOARDS files in the scratch rather than boards in the
# pasteboard server, and is a GUARANTEE a test file may assert. 4 namespaced the
# NAME, which stopped the collisions but left the data in a machine-global
# service: it outlived the run, so it needed a release sweep on three traps, a
# guard against emptying a board the harness had not minted, and a sweep that ran
# even when the scratch was deliberately kept. As files they die with the tree, a
# kept scratch keeps them readably inert, and a killed run leaves nothing behind.
#
# It also lifts a restriction that was never about naming: the pasteboard server
# is reachable only through a Mach service, so a SANDBOXED run cannot use it -
# and it fails silently, `put` returning 0 while the matching `get` returns
# empty. An applet holding per-window state in a board saw every handler start
# blank, which reads as dozens of unrelated assertion failures. Suites that had
# to run unsandboxed for that reason no longer do.
#
# OMCTEST_PB_PREFIX is gone with it: there is no shared namespace left to carve.
# 7 stands up the ActionUI remote bridge for an applet with Python handlers. A
# handler that calls omc.window() needs a host on the other end of a socket, and
# under test there is no engine to be one - so the harness runs ActionUI's fake
# host, seeds it with the window uuid it already exports, and publishes the two
# endpoint variables plus the unprefixed ACTIONUI_WINDOW_UUID. Without it such a
# handler does not fail an assertion, it raises at the import-adjacent
# omc.window() call and the whole test file reads as a crash.
#
# A test file may assert 7 before using bridge_called or bridge_value. Note the
# bridge is a SECOND virtual window, deliberately separate from the one ui_value
# reads: writes through omc_dialog_control land in the stub's files, writes
# through the bridge land in the fake host. bridge_value reads the latter.
# 8 exports OMC_DEFAULTS_PATH, the per-file home's Library/Preferences: the
# applets' settings tool ($OMC_OMC_SUPPORT_PATH/defaults, OMC 6) keeps its
# settings there, as JSON, instead of in the user's preferences, which cfprefsd
# keys by uid and not by $HOME. A GUARANTEE a test file may assert. Settings a
# handler writes with /usr/bin/defaults itself still reach the user's.
# 9 exports OMC_APP_DATA_PATH, which the engine added to its always-exported set:
# the applet's per-user data folder, computed as the engine does but inside the
# per-file home (Library/Application Support/<CFBundleName> on macOS,
# $XDG_DATA_HOME/<CFBundleName> on Linux, with XDG_DATA_HOME pointed into that
# home). Not created, as the engine does not create it. A GUARANTEE a test file
# may assert.
# 10 gives a handler the standard input its command declares (STANDARD_INPUT_PIPE), and
# does not give it the values of views its window lists in VALUES_NOT_EXPORTED. Both are
# for texts too long for the environment: without them a handler written for these keys
# finds no text here, and one that still reads the variable passes here and gets nothing
# from the engine.
OMCTEST_API_VERSION=10
export OMCTEST_API_VERSION

# The tools this harness always replaces with recording stubs.
OMCTEST_DEFAULT_STUBS="alert notify omc_dialog_control omc_next_command pasteboard open"

# =============================================================================
# The engine contract, pinned
# =============================================================================
#
# Everything omc_run does below is a deliberate reproduction of engine behavior,
# read out of the source rather than remembered. Recorded here with sources so a
# future reader can re-verify rather than re-guess:
#
#   Interpreter map          CommandFramework/OmcExecutor.cpp:881-896
#                            (sExtensionToShellMap). .sh -> the platform's
#                            shell (/bin/sh on macOS, /bin/bash on Linux), .zsh
#                            -> /bin/zsh, .bash -> /bin/bash, .py -> see below.
#                            An unknown or absent extension gets the platform's
#                            shell too, as do .applescript/.scpt/.js/.mjs on
#                            Linux (omctest_interpreter_for).
#   Python resolution        OmcExecutor.cpp:925-964. The map's /usr/bin/python3
#                            for .py is a placeholder that is always overridden.
#                            GetEmbeddedPythonPath() accepts
#                            <bundle>/Contents/Library/Python/bin/python3 only
#                            when it is an EXECUTABLE FILE (not merely when a
#                            Library/Python directory exists). Failing that,
#                            FindInstalledPython() (:60-83) tries, in order and
#                            with access(X_OK):
#                              /Library/Frameworks/Python.framework/Versions/Current/bin/python3
#                              /opt/homebrew/bin/python3
#                              /usr/local/bin/python3
#                              /opt/local/bin/python3
#                            and falls back to /usr/bin/python3 untested.
#   Python environment       OmcExecutor.cpp:1043-1097. Exported whenever the app
#                            bundles its own Python, whatever the handler's
#                            language (the engine's own comment at :1050-1051).
#                            Embedded: PATH gets the embedded bin/,
#                            PYTHONPYCACHEPREFIX is set, and PYTHONPATH gets
#                            Contents/Library/Packages ONLY when that directory
#                            exists (:1021-1024). No embedded Python and a .py
#                            handler: PATH only (:1082-1089). An extensionless
#                            script gets it too: ACFPathCopyExtension
#                            (Common/ACFPath.cpp) returns an empty string, not
#                            null, so the early return at :1047-1048 is not taken.
#   Shebang                  never honored. omc_popen.c:400-441 puts the
#                            interpreter in shellPath and appends the script as
#                            the last argv element; posix_spawn (:551-552) execs
#                            the interpreter.
#   Working directory        the engine sets none - the child inherits the
#                            applet's cwd. It is therefore not a contract a
#                            handler may rely on, and omc_run runs handlers from
#                            $OMCTEST_WORK instead.
#   Script resolution        OMCScriptsManager.cpp:66-99. Keys are the filename
#                            with the extension stripped, LOWERCASED, inserted
#                            with CFDictionaryAddValue (first wins) in whatever
#                            order CFBundleCopyResourceURLsOfType enumerates.
#                            Case-insensitivity is real; DUPLICATE-STEM
#                            PRECEDENCE IS UNDEFINED in the engine. omc_run
#                            therefore picks a documented deterministic order:
#                            .sh, .py, .zsh, .bash.
#   One-shot variables       omc_runtime_context_reference.md:159-175 scopes the
#                            OMC_ACTIONUI_TRIGGER_* family to a control-action
#                            dispatch. It says nothing at all about the lifetime
#                            of OMC_DLG_*; clearing that family after every
#                            handler is a HARNESS CONVENTION, adopted because a
#                            leftover OMC_DLG_SAVE_AS_PATH silently answering the
#                            next test's save panel is exactly the bug this
#                            harness exists to prevent.
#
# Two deliberate deviations from the engine, both documented in the guide:
#
#   PYTHONPYCACHEPREFIX      the engine uses Pyc inside the per-user temporary
#                            directory (/var/folders/<...>/T, NOT $TMPDIR;
#                            OMCGetPythonPycachePrefix in OMCAppLifecycleObserver.mm)
#                            and sets it only in the embedded branch. The harness
#                            points it into the
#                            scratch in BOTH branches, so a test run can never
#                            write __pycache__ into the bundle under test and
#                            break its signature seal. Invisible to handler
#                            logic.
#   When it is applied       the engine recomputes the Python environment on
#                            every dispatch; the harness computes it once per
#                            test file, in omctest_prepare_env. Identical
#                            result, and it keeps PATH from growing by one entry
#                            per omc_run.

# =============================================================================
# Small internals
# =============================================================================

# Export a variable whose name is computed at runtime. The eval assigns from the
# positional parameter, so the value is never re-parsed, whatever it contains.
omctest_setvar() { # <name> <value>
    case "$1" in
        ''|*[!A-Za-z0-9_]*|[0-9]*)
            printf 'omctest: refusing invalid variable name [%s]\n' "$1" >&2
            return 1
            ;;
    esac
    eval "$1=\$2"
    if omctest_value_is_not_exported "$1"; then
        # Kept in the shell only, for the handler's standard input. A test may set a text
        # above the system's limit this way: in the environment it would stop every tool
        # the test file starts.
        export -n "$1"
        case " $OMCTEST_UNEXPORTED_NAMES " in
            *" $1 "*) ;;
            *) OMCTEST_UNEXPORTED_NAMES="$OMCTEST_UNEXPORTED_NAMES $1" ;;
        esac
        return 0
    fi
    export "$1"
}

# Is this the value of a view that its window lists in VALUES_NOT_EXPORTED?
# OMCTEST_NOT_EXPORTED_IDS holds the ids, with a space on both sides of each.
OMCTEST_UNEXPORTED_NAMES=""
omctest_value_is_not_exported() { # <variable-name>
    [ -n "$OMCTEST_NOT_EXPORTED_IDS" ] || return 1
    local view_id
    case "$1" in
        OMC_ACTIONUI_VIEW_*_VALUE) view_id="${1#OMC_ACTIONUI_VIEW_}" ;;
        OMC_ACTIONUI_TABLE_*_COLUMN_*_VALUE) view_id="${1#OMC_ACTIONUI_TABLE_}" ;;
        *) return 1 ;;
    esac
    case "$OMCTEST_NOT_EXPORTED_IDS" in
        *" ${view_id%%_*} "*) return 0 ;;
    esac
    return 1
}

# Unset every exported variable whose name matches an extended regex.
# NOTE: sed -E, not basic regex - "\|" alternation is a GNU extension that BSD
# sed treats as a literal, which would make this a silent no-op. Known
# limitation: a value containing a newline defeats the env scan; unsetting a
# variable by name always works.
omctest_unset_matching() { # <ere-matching-the-whole-name>
    local pattern="$1"
    local name
    for name in $(env | LC_ALL=C /usr/bin/sed -nE "s/^($pattern)=.*/\\1/p"); do
        unset "$name"
    done
}

# Reduce a string to something safe in a filename or a variable value.
omctest_slug() { # <text>
    printf '%s' "$1" | LC_ALL=C /usr/bin/tr -c 'A-Za-z0-9._-' '_'
}

# The label a test file runs under: its basename with .test.sh (or .sh) removed.
omctest_label_for() { # <testfile>
    local file_path="$1"
    local base=$(/usr/bin/basename "$file_path")
    case "$base" in
        *.test.sh) base=${base%.test.sh} ;;
        *.sh) base=${base%.sh} ;;
    esac
    omctest_slug "$base"
}

# Split a basename into stem and extension the way macOS displays it: a leading
# dot does not start an extension, and a name with no dot has none.
omctest_stem_of() { # <basename>
    local base="$1"
    local stem
    case "$base" in
        *.*) stem=${base%.*} ;;
        *) printf '%s' "$base"; return 0 ;;
    esac
    if [ -z "$stem" ]; then
        printf '%s' "$base"
    else
        printf '%s' "$stem"
    fi
}

omctest_extension_of() { # <basename>
    local base="$1"
    case "$base" in
        *.*) ;;
        *) return 0 ;;
    esac
    if [ -z "${base%.*}" ]; then
        return 0
    fi
    printf '%s' "${base##*.}"
}

# =============================================================================
# The mock environment
# =============================================================================

omctest_cleanup_scratch() {
    # Before the keep-scratch return below: a kept scratch is for reading afterwards,
    # and a fake host still holding its socket is not part of that. Standalone mode has
    # no per-file subshell, so this trap is the only place its bridge gets stopped.
    omctest_stop_bridge

    # Everything this run created is under the tree, pasteboards included since
    # they became files, so removing it is the whole of cleanup. A kept scratch
    # keeps the boards too, which is now safe: they are inert files nothing else
    # reads, where a left-over SERVER board was live data a later run could pick
    # up - which is why this used to have to sweep even in the keep case.
    if [ "$OMCTEST_KEEP_SCRATCH" = "1" ]; then
        printf 'omctest: scratch kept at %s\n' "$OMCTEST_SCRATCH" >&2
        return 0
    fi
    case "$OMCTEST_SCRATCH" in
        /*/*) /bin/rm -rf "$OMCTEST_SCRATCH" ;;
    esac
}


# Two constructs defeat this harness's isolation, and neither can be intercepted
# the way a tool path or an environment variable can - so they are REPORTED
# instead, once per suite, naming every offender.
#
# Why not intercept:
#   /Users/$USER  - an absolute path. Redirecting it would need a mount namespace;
#                   macOS has none to offer an unprivileged test run. Remapping
#                   $USER itself is not an option either: $USER is an identity,
#                   not a path fragment - `pgrep -u "$USER"`, an owner in a log
#                   line - and a value chosen to bend one of those uses breaks
#                   the others. The applet is where this gets fixed: "$HOME" is
#                   the same path in production and the isolated one under test.
#   defaults <domain>
#                 - CFPreferences keys the user domain by UID, not by $HOME, so
#                   cfprefsd answers with the real user's preferences however $HOME
#                   is set. Worse in pairs: a handler that READS with `defaults`
#                   and WRITES with PlistBuddy under "$HOME/Library/Preferences"
#                   can never round-trip under test, and in production writes
#                   behind cfprefsd's back where its write is lost or clobbers.
#                   The path form - `defaults read "$HOME/..."` - is exempt, and
#                   is the mechanical fix when a real macOS preference is meant.
#                   So is the engine's own settings tool (OMC 6), which keeps its
#                   settings in OMC_DEFAULTS_PATH under test (API 8): called as
#                   "$OMC_OMC_SUPPORT_PATH/defaults", or through a variable whose
#                   every assignment in Scripts/ is a "$<variable>/.../defaults" path
#                   (so not /usr/bin/defaults). It is the fix for an applet's own
#                   settings.
#
# A warning channel, never a failure: an applet may have a considered reason, and
# a harness that refuses to run a suite over a style opinion is a harness people
# stop running. OMCTEST_NO_LINT=1 silences it.
# One reported line, with the bundle prefix trimmed. A plain "${line#$prefix}" would treat the
# app path as a GLOB, so an app whose name contains [ ] ? or * fails to trim and prints the
# whole absolute path.
omctest_lint_report() { # <line> <prefix>
    case "$1" in
        "$2"*) printf 'omctest:     %s\n' "$(printf '%s' "$1" | /usr/bin/cut -c $(( ${#2} + 1 ))-)" >&2 ;;
        *)     printf 'omctest:     %s\n' "$1" >&2 ;;
    esac
}

# Drops from the `defaults` hits on stdin (grep -rn lines) the calls of the engine's own defaults
# tool, which OMC_DEFAULTS_PATH isolates under test: spelled "$OMC_OMC_SUPPORT_PATH/defaults", or
# a variable whose every assignment in <scripts dir> is a "$<variable>/.../defaults" path. A
# variable assigned /usr/bin/defaults anywhere, or never assigned there, stays reported.
omctest_lint_drop_support_defaults() { # <scripts dir>
    local line
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        local exempt=""
        case "$line" in
            *'OMC_OMC_SUPPORT_PATH/defaults'*|*'OMC_OMC_SUPPORT_PATH}/defaults'*)
                exempt='"?\$\{?OMC_OMC_SUPPORT_PATH\}?/defaults"?' ;;
        esac
        if [ -z "$exempt" ]; then
            # The variable the line calls `defaults` through, if any: "$name" read, ${name} write
            local variable=$(printf '%s\n' "$line" | /usr/bin/sed -nE 's/^.*(^|[^[:alnum:]_.-])"?\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?"?[[:space:]]+(-[A-Za-z]+[[:space:]]+)*(read|read-type|write|delete|rename|export|import|find|domains)([[:space:]].*)?$/\2/p')
            if [ -n "$variable" ]; then
                # Its values, quotes removed: name="value", name='value', name=value, ${name:=value}
                local assignments=$(/usr/bin/grep -rhoE "(^|[^[:alnum:]_])${variable}:?=(\"[^\"]*\"|'[^']*'|[^[:space:];]+)" "$1" 2>/dev/null \
                              | /usr/bin/sed -E "s/^[^=]*=//; s/^[\"']//; s/[\"']\$//")
                if [ -n "$assignments" ]; then
                    local other=$(printf '%s\n' "$assignments" | /usr/bin/grep -vE '^\$[{]?[A-Za-z_][A-Za-z0-9_]*[}]?/(.*/)?defaults$')
                    if [ -z "$other" ]; then
                        exempt="\"?\\\$\\{?${variable}\\}?\"?([^[:alnum:]_]|\$)"
                    fi
                fi
            fi
        fi
        if [ -n "$exempt" ]; then
            # Dropped only when no other `defaults` call is left on the line once the exempt one is
            # removed: `"$OMC_OMC_SUPPORT_PATH/defaults" read ... || /usr/bin/defaults read ...`
            local rest=$(printf '%s\n' "$line" | /usr/bin/sed -E "s#${exempt}# #g" \
                   | /usr/bin/grep -E '(^|[^[:alnum:]_.-])(defaults|"?\$\{?[A-Za-z_][A-Za-z0-9_]*\}?"?)[[:space:]]+(-[A-Za-z]+[[:space:]]+)*(read|read-type|write|delete|rename|export|import|find|domains)([[:space:]]|$)' \
                   | /usr/bin/grep -E 'defaults')
            if [ -z "$rest" ]; then
                continue
            fi
        fi
        printf '%s\n' "$line"
    done
    return 0
}

omctest_isolation_lint() { # <app>
    local app_path="$1"
    [ "$OMCTEST_NO_LINT" = "1" ] && return 0
    local scripts_dir="$app_path/Contents/Resources/Scripts"
    [ -d "$scripts_dir" ] || return 0
    local prefix="$app_path/Contents/Resources/"

    # -F, because "$USER" is a literal here and every regex dialect disagrees
    # about "$". The second grep drops whole-line comments - this file's own
    # documentation of the hazard should not be reported as the hazard.
    local hits=$(/usr/bin/grep -rnF -e '/Users/$USER' -e '/Users/${USER}' "$scripts_dir" 2>/dev/null \
           | /usr/bin/grep -vE ':[0-9]+:[[:space:]]*#[^#]*$')
    local line
    if [ -n "$hits" ]; then
        printf 'omctest: ISOLATION - these build a path from /Users/$USER, which $HOME isolation cannot reach.\n' >&2
        printf 'omctest:   A test that reaches them reads and writes the REAL home of whoever runs the suite.\n' >&2
        printf '%s\n' "$hits" | while IFS= read -r line; do
            omctest_lint_report "$line" "$prefix"
        done
    fi

    # EXEMPT THE PATH FORM, rather than trying to describe a domain.
    #
    # The first version of this got it backwards - it looked for a domain, spelled
    # as a bare word after the verb - and reported ZERO hazards across every
    # shipped applet while thirteen real ones existed. A domain is almost never a
    # bare word in this codebase: the house style is `"$PREFS_DOMAIN"` or
    # `"$BUNDLE_ID"`, and the tool itself is often `"$defaults_tool"`. Both slipped
    # straight through.
    #
    # A path, by contrast, has five spellings, all of them recognizable at the
    # start: / ~ $HOME ${HOME, and any variable followed by a slash
    # ("$app/Contents/Info.plist" - a domain never contains "/"). So: flag every `defaults <verb>` and
    # then subtract those. Anything the pattern cannot classify is REPORTED, which
    # is the right way round for a warning channel - a false positive costs one
    # line of output, a false negative costs the developer's real preferences.
    #
    # Options between the tool and the verb (-currentHost, -g) are allowed for, and
    # the verb list covers every mutating and reading verb `defaults` has.
    hits=$(/usr/bin/grep -rnE '(^|[^[:alnum:]_.-])(defaults|\$[A-Za-z_][A-Za-z0-9_]*|"\$[A-Za-z_][A-Za-z0-9_]*"|\$\{[A-Za-z_][A-Za-z0-9_]*\})[[:space:]]+(-[A-Za-z]+[[:space:]]+)*(read|read-type|write|delete|rename|export|import|find|domains)([[:space:]]|$)' \
               "$scripts_dir" 2>/dev/null \
           | /usr/bin/grep -vE ':[0-9]+:[[:space:]]*#[^#]*$' \
           | /usr/bin/grep -E 'defaults' \
           | /usr/bin/grep -vE '(read|read-type|write|delete|rename|export|import|find)[[:space:]]+("?(/|~|\$HOME|\$\{HOME|\$\{?[A-Za-z_][A-Za-z0-9_]*\}?/))' \
           | omctest_lint_drop_support_defaults "$scripts_dir")
    if [ -n "$hits" ]; then
        printf 'omctest: ISOLATION - these look like `defaults` on a DOMAIN. cfprefsd keys the user domain by UID,\n' >&2
        printf 'omctest:   not by $HOME, so under test they read and write the real preferences anyway.\n' >&2
        printf 'omctest:   (A path - "$HOME/...", ~/..., /..., "$folder/..." - is exempt and not listed, and so is the engine'"'"'s\n' >&2
        printf 'omctest:   own "$OMC_OMC_SUPPORT_PATH/defaults", which keeps an applet'"'"'s settings apart under test.)\n' >&2
        printf '%s\n' "$hits" | while IFS= read -r line; do
            omctest_lint_report "$line" "$prefix"
        done
    fi
    return 0
}

# The applet's engine framework: Command.framework, or Abracode.framework in an applet built
# before 6.0 and not rebuilt since (AppletBuilder's build replaces it). Prints nothing when there
# is neither.
omctest_engine_framework() { # <app>
    local fw_name
    for fw_name in Command Abracode; do
        if [ -d "$1/Contents/Frameworks/$fw_name.framework" ]; then
            printf '%s' "$1/Contents/Frameworks/$fw_name.framework"
            return 0
        fi
    done
    return 1
}

# Resolve the applet's own embedded Support directory - the tools that ship with
# the app, not AppletBuilder's.
omctest_real_support_dir() { # <app>
    local framework
    framework="$(omctest_engine_framework "$1")" || return 1
    if [ -d "$framework/Versions/A/Support" ]; then
        printf '%s' "$framework/Versions/A/Support"
    elif [ -d "$framework/Support" ]; then
        printf '%s' "$framework/Support"
    else
        return 1
    fi
}

# AppletBuilder's OWN interpreter and helper scripts, for the harness's internal
# work - reading a document's declared control defaults, collecting known ids.
#
# Deliberately NOT OMCTEST_PYTHON. That one mirrors the engine's resolution for
# the APPLET UNDER TEST, so it is whatever that applet's handlers would get -
# possibly a Homebrew python, possibly none at all. The harness's own tooling
# must not depend on the machine's Python layout, so it uses the interpreter
# AppletBuilder ships and fails loudly if that is missing rather than reaching
# for /usr/bin/python3, which is not guaranteed to exist on a user's Mac.
#
# Located relative to omctest.sh itself: OMC_APP_BUNDLE_PATH is the applet being
# tested, not AppletBuilder, so it is no help here.
omctest_helper_python() { # -> prints the interpreter path, or fails
    local agents_dir="$(/usr/bin/dirname "$OMCTEST_LIB")"
    local contents="$agents_dir/../.."
    local python_bin="$contents/Library/Python/bin/python3"
    if [ ! -x "$python_bin" ] || [ ! -f "$python_bin" ]; then
        printf 'omctest: AppletBuilder has no embedded python3 at %s - the harness needs it for its own helpers\n' \
            "$python_bin" >&2
        return 1
    fi
    printf '%s' "$python_bin"
}

# The directory holding AppletBuilder's helper scripts, beside its Python.
omctest_helper_script() { # <name> -> prints the path
    printf '%s/../../Resources/Scripts/%s' "$(/usr/bin/dirname "$OMCTEST_LIB")" "$1"
}

# Could a handler in this applet actually use the remote bridge?
#
# Two conditions, and both matter. A .py under Scripts is how the engine decides to
# run something as Python, the same test AppletBuilder's update_python makes. And
# actionui_remote.py in the applet's own Packages is the client: AppletBuilder puts
# it there for exactly the applets that can import it, so its presence is the
# applet's own statement that it ships the bridge. Standing up a fake host for an
# applet that cannot reach it would be a background process serving nobody - and
# worse, it would let a test pass where production has no client to import.
omctest_applet_uses_bridge() { # <app> -> 0 if it does
    local app_path="$1"
    [ -f "$app_path/Contents/Library/Packages/actionui_remote.py" ] || return 1
    local found=$(/usr/bin/find "$app_path/Contents/Resources/Scripts" -iname '*.py' -print -quit 2>/dev/null)
    [ -n "$found" ]
}

# Start ActionUI's fake remote host for this test file and publish its endpoint.
#
# Only for an applet with Python handlers: nothing else can reach a bridge today,
# and a background process per test file is not free. A failure here is loud but
# not fatal - a Python applet that never calls omc.window() still runs fine, and
# one that does will fail its own assertions with the fake's absence named in the
# log rather than being silently skipped.
omctest_start_bridge() { # <app> <label>
    local app_path="$1" label="$2"
    omctest_applet_uses_bridge "$app_path" || return 0

    local fake="$(/usr/bin/dirname "$OMCTEST_LIB")/../../Library/actionui_remote_testing.py"
    if [ ! -f "$fake" ]; then
        printf 'omctest: no fake ActionUI host at %s - omc.window() will fail in this file\n' \
            "$fake" >&2
        return 1
    fi

    local helper
    helper="$(omctest_helper_python)" || return 1

    # NOT under the scratch. sun_path holds 103 bytes, and the scratch root is already
    # about 64 of them before a label is appended - and it is deeper still whenever a
    # harness runs inside another one, which is exactly what these self-tests do. The
    # per-user temp directory is the same place the engine binds its own socket, it is
    # mode 0700, and it is short. The log and the state stay under the scratch, where
    # they belong; only the socket moves, and it is unlinked on stop.
    local socket_dir=$(/usr/bin/getconf DARWIN_USER_TEMP_DIR 2>/dev/null)
    [ -d "$socket_dir" ] || socket_dir="/tmp"
    local socket_path="${socket_dir%/}/omcb-$$-$label.sock"
    if [ "${#socket_path}" -gt 103 ]; then
        printf 'omctest: bridge socket path is %d bytes, over the 103 a unix socket allows: %s\n' \
            "${#socket_path}" "$socket_path" >&2
        return 1
    fi
    /bin/rm -f "$socket_path"

    OMCTEST_BRIDGE_LOG="$OMCTEST_UI/bridge.jsonl"
    OMCTEST_BRIDGE_ENDPOINT="$socket_path"

    # Seed the window with the applet's own elements. The fake models a real window,
    # and a real window's elements come from its ActionUI JSON - without them every
    # write answers 1002 (unknown view) and no handler can do anything. Same set of
    # documents omctest_extract_known_ids reads, so the two cannot disagree.
    local _elements
    _elements=$("$helper" "$(omctest_helper_script omctest_bridge.py)" elements "$app_path")
    if [ $? -ne 0 ]; then
        printf 'omctest: could not read the elements of %s - every bridge write would answer 1002\n' \
            "$app_path" >&2
        omctest_stop_bridge
        return 1
    fi
    local _windows=$("$helper" "$(omctest_helper_script omctest_bridge.py)" windows "$app_path")

    # The default window, plus one per ActionUI document. omc_window_switch mints
    # "OMCTEST-<slug of name>-$$" and the documented convention is to name the document,
    # so seeding those makes a switched-to window reachable instead of answering 1001.
    # Every window gets the same element set: a test asserts what the applet wrote, and
    # per-document fidelity would only add false unknown-view errors.
    OMCTEST_BRIDGE_ELEMENTS="$OMCTEST_UI/bridge.elements"
    printf '%s\n' $_elements > "$OMCTEST_BRIDGE_ELEMENTS"

    local element_args=""
    local pair
    for pair in $_elements; do
        element_args="$element_args --element $OMC_ACTIONUI_WINDOW_UUID:$pair"
    done
    local window
    for window in $_windows; do
        local uuid="OMCTEST-$(omctest_slug "$window")-$$"
        [ "$uuid" = "$OMC_ACTIONUI_WINDOW_UUID" ] && continue
        for pair in $_elements; do
            element_args="$element_args --element $uuid:$pair"
        done
    done

    # Unquoted on purpose: element_args is a built-up argument list, and every piece of
    # it is an integer, a type name from a JSON document, or the harness's own uuid.
    "$helper" "$fake" \
        --socket "$socket_path" \
        --log "$OMCTEST_BRIDGE_LOG" \
        --window "$OMC_ACTIONUI_WINDOW_UUID" \
        --host-name omctest \
        --host-version "$OMCTEST_API_VERSION" \
        $element_args \
        >> "$OMCTEST_UI/handlers.log" 2>&1 &
    OMCTEST_BRIDGE_PID=$!

    # Wait for the bind rather than guess at it: a handler dispatched immediately
    # after this would otherwise race the fake and get ECONNREFUSED.
    local waited=0
    while [ ! -S "$socket_path" ] && [ "$waited" -lt 50 ]; do
        # Give up the moment the process is gone rather than waiting out the timeout:
        # a fake that died on a bad argument or an unreadable module is the likely
        # failure, and five seconds of silence is a poor way to report it.
        /bin/kill -0 "$OMCTEST_BRIDGE_PID" 2>/dev/null
        if [ $? -ne 0 ]; then
            printf 'omctest: the fake ActionUI host exited before binding %s - see handlers.log\n' \
                "$socket_path" >&2
            wait "$OMCTEST_BRIDGE_PID" 2>/dev/null
            OMCTEST_BRIDGE_PID=""
            # Clear the rest too. Leaving them set makes a FAILED start read exactly like
            # a bridge that was never started, which is the one thing a test must be able
            # to tell apart.
            OMCTEST_BRIDGE_ENDPOINT=""
            OMCTEST_BRIDGE_LOG=""
            OMCTEST_BRIDGE_ELEMENTS=""
            return 1
        fi
        /bin/sleep 0.1
        waited=$((waited + 1))
    done
    if [ ! -S "$socket_path" ]; then
        printf 'omctest: the fake ActionUI host did not bind %s within 5s\n' "$socket_path" >&2
        omctest_stop_bridge
        return 1
    fi

    # Both spellings, exactly as the engine publishes them, plus the unprefixed
    # window uuid the protocol names - so a handler using omc.window() or
    # actionui_remote.Window.from_environment() needs no test-only special case.
    ACTIONUI_REMOTE_ENDPOINT="$socket_path"
    OMC_ACTIONUI_REMOTE_ENDPOINT="$socket_path"
    ACTIONUI_WINDOW_UUID="$OMC_ACTIONUI_WINDOW_UUID"
    export ACTIONUI_REMOTE_ENDPOINT OMC_ACTIONUI_REMOTE_ENDPOINT ACTIONUI_WINDOW_UUID
    export OMCTEST_BRIDGE_LOG OMCTEST_BRIDGE_ENDPOINT OMCTEST_BRIDGE_PID OMCTEST_BRIDGE_ELEMENTS
}

# Stop the fake host. Safe when none was started.
omctest_stop_bridge() {
    [ -n "$OMCTEST_BRIDGE_PID" ] || return 0
    # SIGTERM: the fake closes its socket and unlinks it on the way out.
    /bin/kill "$OMCTEST_BRIDGE_PID" 2>/dev/null
    wait "$OMCTEST_BRIDGE_PID" 2>/dev/null
    OMCTEST_BRIDGE_PID=""
    # The socket lives outside the scratch, so removing the tree does not take it.
    [ -n "$OMCTEST_BRIDGE_ENDPOINT" ] && /bin/rm -f "$OMCTEST_BRIDGE_ENDPOINT"
    OMCTEST_BRIDGE_ENDPOINT=""
    return 0
}

# Mirror the engine's Python resolution (see the contract block above) and apply
# the resulting environment once for this test file.
omctest_setup_python() { # <app>
    local app_path="$1"
    local embedded="$app_path/Contents/Library/Python/bin/python3"
    OMCTEST_PYTHON=""
    OMCTEST_PYTHON_EMBEDDED=0
    if [ -x "$embedded" ] && [ -f "$embedded" ]; then
        OMCTEST_PYTHON="$embedded"
        OMCTEST_PYTHON_EMBEDDED=1
    else
        local candidate
        for candidate in \
            /Library/Frameworks/Python.framework/Versions/Current/bin/python3 \
            /opt/homebrew/bin/python3 \
            /usr/local/bin/python3 \
            /opt/local/bin/python3
        do
            if [ -x "$candidate" ]; then
                OMCTEST_PYTHON="$candidate"
                break
            fi
        done
        # The engine's own last resort, taken without a test.
        [ -n "$OMCTEST_PYTHON" ] || OMCTEST_PYTHON="/usr/bin/python3"
    fi

    OMCTEST_PYTHON_BIN="$(/usr/bin/dirname "$OMCTEST_PYTHON")"

    # Only the EMBEDDED branch prepends PATH for every handler language. With no
    # embedded Python the engine prepends it only for a .py handler
    # (OmcExecutor.cpp:1082-1089), so doing it here would put the developer's
    # framework Python in front of a plain .sh handler's PATH - which live would
    # see the stock one. A shell handler calling bare "python3" would then be
    # tested against an interpreter it will never get, and the machine's Python
    # layout would quietly become part of the test result. omc_run applies it per
    # dispatch instead, inside the subshell, so PATH still does not grow.
    if [ "$OMCTEST_PYTHON_EMBEDDED" = "1" ]; then
        PATH="$OMCTEST_PYTHON_BIN:$PATH"
        export PATH
    fi

    if [ "$OMCTEST_PYTHON_EMBEDDED" = "1" ] && [ -d "$app_path/Contents/Library/Packages" ]; then
        if [ -n "$PYTHONPATH" ]; then
            PYTHONPATH="$app_path/Contents/Library/Packages:$PYTHONPATH"
        else
            PYTHONPATH="$app_path/Contents/Library/Packages"
        fi
        export PYTHONPATH
    fi

    # Deviation from the engine, on purpose: never write __pycache__ into the
    # bundle under test (it would break the code-signature seal), and never into
    # a shared /tmp/Pyc either.
    PYTHONPYCACHEPREFIX="$OMCTEST_SCRATCH/pyc"
    export PYTHONPYCACHEPREFIX
    export OMCTEST_PYTHON OMCTEST_PYTHON_EMBEDDED OMCTEST_PYTHON_BIN
}

# Build the whole mock environment for one test file. In runner mode
# $OMCTEST_SCRATCH already exists and is owned by the runner: reuse it and add
# only this file's subtree. Only standalone mode creates a scratch, and only
# standalone mode installs the cleanup trap.
omctest_prepare_env() { # <app> <label>
    local app_path="$1" label="$2"

    local resolved=$(cd "$app_path" >/dev/null 2>&1 && pwd)
    if [ -z "$resolved" ] || [ ! -d "$resolved/Contents" ]; then
        printf 'omctest: not an app bundle: %s\n' "$app_path" >&2
        return 1
    fi
    OMCTEST_APP="$resolved"

    local own_scratch=0
    if [ -z "$OMCTEST_SCRATCH" ] || [ ! -d "$OMCTEST_SCRATCH" ]; then
        OMCTEST_SCRATCH=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/omctest.XXXXXX") || return 1
        own_scratch=1
    fi

    OMCTEST_WORK="$OMCTEST_SCRATCH/$label/work"
    OMCTEST_UI="$OMCTEST_SCRATCH/$label/ui"
    OMCTEST_SUPPORT="$OMCTEST_SCRATCH/$label/support"
    # Removed, not just re-created: the label is slugged, so two files whose
    # names differ only in a folded character share one directory AND one window
    # uuid. Leaving win-* behind let a file that dispatched no handler at all
    # read another file's virtual window and pass.
    /bin/rm -rf "$OMCTEST_UI"
    /bin/mkdir -p "$OMCTEST_SCRATCH/tmp" "$OMCTEST_WORK" "$OMCTEST_UI" "$OMCTEST_SUPPORT" || return 1

    # Only the owner of the scratch removes it. Everything this file creates now
    # lives inside that tree, boards included, so a run that was handed someone
    # else's scratch has nothing of its own to clean up and correctly does
    # nothing - where before, boards lived in the pasteboard server and that same
    # "not mine, clean nothing" rule left every one of them behind.
    if [ "$own_scratch" = "1" ]; then
        trap 'omctest_cleanup_scratch' EXIT
        trap 'omctest_cleanup_scratch; exit 130' INT
        trap 'omctest_cleanup_scratch; exit 143' TERM
    fi

    # Where the tests live. The runner passes it down; standalone mode guesses
    # the conventional layout of an app with a Tests/ directory beside it.
    if [ -z "$OMCTEST_TESTS" ]; then
        OMCTEST_TESTS="$(/usr/bin/dirname "$OMCTEST_APP")/Tests"
    fi
    OMCTEST_FIXTURES="$OMCTEST_TESTS/fixtures"

    # --- the OMC surface -----------------------------------------------------
    # None of it is inherited. Run from AppletBuilder's Test button, the suite is
    # itself an OMC handler and arrives carrying AppletBuilder's control values,
    # table cells, trigger id, object and dialog answers - which a test's handler
    # would then read wherever the test set nothing of its own, so the same suite
    # could pass in a terminal and fail in the GUI. Cleared here, set below.
    omctest_unset_matching 'OMC_[A-Za-z0-9_]*'
    OMC_APP_BUNDLE_PATH="$OMCTEST_APP"
    OMC_OMC_SUPPORT_PATH="$OMCTEST_SUPPORT"
    omctest_fw_dir="$(omctest_engine_framework "$OMCTEST_APP")"
    [ -n "$omctest_fw_dir" ] || omctest_fw_dir="$OMCTEST_APP/Contents/Frameworks/Command.framework"
    OMC_OMC_RESOURCES_PATH="$omctest_fw_dir/Versions/A/Resources"
    [ -d "$OMC_OMC_RESOURCES_PATH" ] || \
        OMC_OMC_RESOURCES_PATH="$omctest_fw_dir/Resources"
    # The engine always exports the host application's own pid. Nothing here is an app,
    # so the harness stands in for it. Be precise about what $$ is: POSIX expands it to
    # the pid of the ORIGINAL shell, never of a subshell, and omctest_run_file wraps each
    # file in one - so in runner mode this is the SUITE runner, one value shared by every
    # file and alive for the whole run, not a per-file process. Standalone mode runs a
    # single file in the main shell, so there it is that file's process. Either way kill -0
    # on it succeeds while a handler runs, which is the question a handler is asking.
    #
    # What the harness therefore CANNOT stage is the case the variable exists for: an owner
    # that has DIED. Nothing here exits mid-run, so a test for cleanup-after-death has to
    # mint and kill a process of its own and record THAT pid, rather than expect this value
    # to ever go stale.
    OMC_APP_PROCESS_ID=$$
    # Unique per file AND per run: handlers key their state directory and their
    # pasteboard keys off this.
    OMC_ACTIONUI_WINDOW_UUID="OMCTEST-$label-$$"
    OMC_PARENT_DIALOG_GUID=""
    OMC_CURRENT_COMMAND_GUID="OMCTEST-CMD"
    # In the engine's always-exported set (nib dialogs are gone since 6.0),
    # so handlers see it present and empty rather than absent.
    OMC_NIB_DLG_GUID=""
    OMC_OBJ_PATH=""
    OMC_OBJ_TEXT=""
    export OMC_APP_BUNDLE_PATH OMC_OMC_SUPPORT_PATH OMC_OMC_RESOURCES_PATH
    export OMC_ACTIONUI_WINDOW_UUID OMC_PARENT_DIALOG_GUID OMC_CURRENT_COMMAND_GUID
    export OMC_NIB_DLG_GUID OMC_OBJ_PATH OMC_OBJ_TEXT OMC_APP_PROCESS_ID

    # Applets derive their scratch and state paths from TMPDIR (ICEdit's
    # SCRATCH_DIR, PackageBuilder's state dir), so redirecting it isolates all
    # of that and makes cleanup total. The TRAILING SLASH is not cosmetic:
    # macOS always sets TMPDIR with one (getconf DARWIN_USER_TEMP_DIR), so
    # "${TMPDIR}name" is a legitimate spelling in a handler and must keep
    # working under test.
    TMPDIR="$OMCTEST_SCRATCH/tmp/"
    export TMPDIR

    # HOME, for the same reason as TMPDIR and with more at stake. An applet's
    # USER state lives under it - "$HOME/Library/Application Support/<App>" is
    # the house convention, and Interpreter, Notarize, PackageBuilder and
    # Cadabra all build a prefs path exactly that way - while plister is
    # deliberately NOT stubbed, because handlers depend on its real read/write
    # semantics. Leave HOME alone and a test that saves a setting writes the
    # configuration of whoever is running the suite, and a test that starts
    # from a clean profile deletes it. Nothing would warn: the suite passes,
    # having quietly edited the developer's own machine.
    #
    # Two applets had already worked around this privately, with
    # INTERP_APP_SUPPORT and NOTARIZE_PREFS_DIR escape hatches in their libs.
    # That is a fix each applet has to remember, in an applet-specific variable
    # name, for a hazard none of them created - so it belongs here instead.
    #
    # Per FILE rather than per run, matching OMCTEST_WORK: a file that leaves an
    # applet configured must not be able to answer the next file's question
    # about what a fresh profile does.
    #
    # ~/Library and its two usual children are pre-created because every real
    # home has them, and an applet is not wrong to expect them. The applet's OWN
    # directory is deliberately NOT created - "did opening the window create a
    # settings file" is a real assertion, and pre-creating its parent keeps that
    # honest while pre-creating the directory itself would defeat it.
    OMCTEST_HOME="$OMCTEST_SCRATCH/$label/home"
    /bin/mkdir -p "$OMCTEST_HOME/Library/Application Support" \
                  "$OMCTEST_HOME/Library/Preferences" || return 1
    HOME="$OMCTEST_HOME"
    export HOME OMCTEST_HOME
    # The applets' settings tool ($OMC_OMC_SUPPORT_PATH/defaults) keeps them here
    # (API 8): on macOS it otherwise goes to cfprefsd, which ignores HOME
    OMC_DEFAULTS_PATH="$OMCTEST_HOME/Library/Preferences"
    export OMC_DEFAULTS_PATH

    # --- harness variables ---------------------------------------------------
    # Deliberately NOT 0. "check_status \"it worked\" 0" would otherwise pass
    # before anything had been dispatched, which is a check that cannot fail.
    OMCTEST_STATUS="-"
    [ -n "$OMCTEST_ALERT_RC" ] || OMCTEST_ALERT_RC=0
    export OMCTEST_APP OMCTEST_LIB OMCTEST_TESTS OMCTEST_FIXTURES
    export OMCTEST_SCRATCH OMCTEST_WORK OMCTEST_UI OMCTEST_SUPPORT OMCTEST_HOME
    export OMCTEST_STATUS OMCTEST_ALERT_RC

    omctest_setup_python "$OMCTEST_APP"
    omctest_build_support "$OMCTEST_APP" "$OMCTEST_SUPPORT" || return 1

    # OMC_APP_DATA_PATH, the applet's per-user data folder, as the engine computes it
    # (OnMyCommand.cpp, CreateAppDataPath): the application support folder and the
    # applet's CFBundleName (else the bundle's name without .app), a "/" in it made "-".
    # Inside the per-file home, so a test that saves settings never writes the real
    # one's: ~/Library/Application Support on macOS, $XDG_DATA_HOME (pointed into the
    # per-file home here) on Linux. Not created, as the engine does not create it.
    local data_name
    data_name="$("$OMCTEST_SUPPORT/plister" get value "$OMCTEST_APP/Contents/Info.plist" /CFBundleName 2>/dev/null)"
    local data_status=$?
    if [ "$data_status" -ne 0 ] || [ -z "$data_name" ]; then
        data_name="$(/usr/bin/basename "$OMCTEST_APP")"
        data_name="${data_name%.*}"
    fi
    data_name="$(printf '%s' "$data_name" | /usr/bin/tr '/' '-')"
    case "${OSTYPE:-}" in
        darwin*) OMC_APP_DATA_PATH="$OMCTEST_HOME/Library/Application Support/$data_name" ;;
        *)
            XDG_DATA_HOME="$OMCTEST_HOME/.local/share"
            /bin/mkdir -p "$XDG_DATA_HOME" || return 1
            export XDG_DATA_HOME
            OMC_APP_DATA_PATH="$XDG_DATA_HOME/$data_name"
            ;;
    esac
    export OMC_APP_DATA_PATH

    # What the command file says about standard input and values not exported.
    OMCTEST_NOT_EXPORTED_IDS=""
    local helper_python
    local input_status=1
    helper_python="$(omctest_helper_python)"
    if [ -n "$helper_python" ]; then
        "$helper_python" "$(omctest_helper_script omctest_command_input.py)" \
            "$OMCTEST_APP" "$OMCTEST_UI/command_input"
        input_status=$?
    fi
    if [ "$input_status" -ne 0 ]; then
        printf 'omctest: the command file of %s could not be read - handlers get no standard input\n' \
            "$OMCTEST_APP" >&2
    fi
    if [ -s "$OMCTEST_UI/command_input/not_exported" ]; then
        OMCTEST_NOT_EXPORTED_IDS=" $(/usr/bin/tr '\n' ' ' < "$OMCTEST_UI/command_input/not_exported")"
    fi
    export OMCTEST_NOT_EXPORTED_IDS

    # Pre-created so the count helpers report 0 rather than empty on a clean run.
    : > "$OMCTEST_UI/journal.tsv"
    : > "$OMCTEST_UI/alerts.log"
    : > "$OMCTEST_UI/notifications.log"
    : > "$OMCTEST_UI/opened.log"
    : > "$OMCTEST_UI/alert_answers"
    : > "$OMCTEST_UI/chain.queue"
    : > "$OMCTEST_UI/chain.log"

    # The bridge variables belong to whichever host launched the suite, not to this one.
    # Run from AppletBuilder's Test button, the suite is itself an OMC handler of a live
    # ActionUI window, so it inherits that window's endpoint, uuid and token - and
    # ACTIONUI_REMOTE_TOKEN_FD names a descriptor that is AppletBuilder's, already read
    # and not open in a test's handlers, which then fail before sending anything
    # ("nothing could be read from descriptor 3"). The fake host requires no token.
    # Cleared before the start rather than overwritten after it, so a fake that fails
    # to start leaves no endpoint pointing a handler at the real window either.
    omctest_unset_matching 'ACTIONUI_REMOTE_[A-Za-z0-9_]*|OMC_ACTIONUI_REMOTE_[A-Za-z0-9_]*'
    unset ACTIONUI_WINDOW_UUID

    # After the environment above: the fake host is seeded with OMC_ACTIONUI_WINDOW_UUID,
    # so a handler's omc.window() addresses the same window the rest of the harness does.
    omctest_start_bridge "$app_path" "$label"

    omctest_reset_counts
}

# The interposition directory: symlink the applet's own tools, then replace the
# ones that must not run for real. Interception at the filesystem path is what
# makes this language-neutral - a Python handler building its tool paths from
# $OMC_OMC_SUPPORT_PATH hits the same stubs as a shell handler.
omctest_build_support() { # <app> <dest>
    local app_path="$1" dest_dir="$2"
    local real_dir=$(omctest_real_support_dir "$app_path")
    if [ -z "$real_dir" ]; then
        printf 'omctest: no Command.framework (or, before 6.0, Abracode.framework) Support directory in %s\n' "$app_path" >&2
        return 1
    fi
    OMCTEST_REAL_SUPPORT="$real_dir"
    export OMCTEST_REAL_SUPPORT

    /bin/mkdir -p "$dest_dir" || return 1
    local tool
    for tool in "$real_dir"/*; do
        [ -e "$tool" ] || continue
        /bin/ln -sf "$tool" "$dest_dir/$(/usr/bin/basename "$tool")" 2>/dev/null
    done

    local stub_name
    for stub_name in $OMCTEST_DEFAULT_STUBS; do
        omctest_install_default_stub "$stub_name" "$dest_dir" || return 1
    done
}

omctest_install_default_stub() { # <tool> <support-dir>
    local tool_name="$1" dest_dir="$2"
    /bin/rm -f "$dest_dir/$tool_name"
    case "$tool_name" in
        alert) omctest_emit_stub_alert > "$dest_dir/$tool_name" ;;
        notify) omctest_emit_stub_notify > "$dest_dir/$tool_name" ;;
        omc_dialog_control) omctest_emit_stub_omc_dialog_control > "$dest_dir/$tool_name" ;;
        omc_next_command) omctest_emit_stub_omc_next_command > "$dest_dir/$tool_name" ;;
        pasteboard) omctest_emit_stub_pasteboard > "$dest_dir/$tool_name" ;;
        open) omctest_emit_stub_open > "$dest_dir/$tool_name" ;;
        *) printf 'omctest: no default stub for %s\n' "$tool_name" >&2; return 1 ;;
    esac
    /bin/chmod +x "$dest_dir/$tool_name"
}

# =============================================================================
# The stubs
# =============================================================================
#
# Every here-doc delimiter is single-quoted: a stub is a real file run in its
# own process later, and must expand $OMCTEST_UI from its own environment, not
# from this one.

omctest_emit_stub_alert() {
    /bin/cat <<'STUB'
#!/bin/sh
# alert (omctest stub). The real alert is app-modal: with no user to click it,
# any confirmation path would hang the run forever. Record, then answer.
# One alert, one line. A multi-line body ("Could not save." plus the reason) is
# the norm, and counting raw lines made alerts_count report 2 for a single
# correct alert. Newlines are flattened to spaces, which also keeps
# alerts_mention able to match a phrase that spans a line break.
printf '%s\n' "$(printf '%s' "$*" | /usr/bin/tr '\n' ' ')" >> "$OMCTEST_UI/alerts.log"
q="$OMCTEST_UI/alert_answers"
if [ -s "$q" ]; then
    rc=$(/usr/bin/head -n 1 "$q")
    /usr/bin/tail -n +2 "$q" > "$q.tmp" && /bin/mv "$q.tmp" "$q"
else
    rc="${OMCTEST_ALERT_RC:-0}"
fi
case "$rc" in
    -1) rc=255 ;;
    ''|*[!0-9]*) rc=0 ;;
esac
exit "$rc"
STUB
}

omctest_emit_stub_pasteboard() {
    /bin/cat <<'STUB'
#!/bin/sh
# pasteboard (omctest stub, file-backed).
#
# The real tool talks to the pasteboard SERVER, which is global to the machine:
# a board named "myapp_handoff" under test IS the board the developer's running
# copy of the applet reads, and two concurrent runs of one file write the same
# board. Both were observed - a suite left a well-formed, in-TTL handoff entry
# behind that a live app would have acted on, and two runs of one file crossed
# each other's writes about one time in six.
#
# Namespacing the NAME fixed the collisions but not the location. The data still
# lived in the server and outlived the run, so it needed an explicit release
# sweep on three traps, a guard against emptying a board the harness had not
# minted, and a sweep that ran even when the scratch was deliberately kept.
# Keeping boards as FILES in the scratch removes all of that: they die with the
# tree, a kept scratch keeps them readably inert, and a killed run leaves
# nothing behind anywhere.
#
# It also lifts a restriction that had nothing to do with naming. The server is
# reachable only through a Mach service, which a sandboxed run cannot open -
# and it fails SILENTLY: `put` exits 0 and the matching `get` returns empty, so
# an applet keeping per-window state in a board sees every handler start blank.
#
# "general" and "find" are boards here too, not exemptions. They are the real
# clipboard: a handler with a Copy path would otherwise take the clipboard of
# whoever runs the suite, and a test asserting what was copied reads it back
# through this same stub, so nothing is lost by keeping them local.
#
# Semantics match the real tool, pinned by probing it rather than assumed:
#   put|set <string>  store the argument, with no trailing newline added; exit 0
#   put|set           store stdin verbatim, trailing newline and all; exit 0
#   get               print the value raw; an unwritten board prints nothing,
#                     and still exits 0 - "empty" is not an error there
#   anything else     the tool's own message on stderr, exit 255. That covers an
#                     unknown operation, a name with no operation, and no
#                     arguments at all; the usage text goes to stderr with them.
# Arguments past the value are ignored.
if [ -z "${OMCTEST_UI:-}" ]; then
    printf 'pasteboard: omctest stub reached with no OMCTEST_UI - refusing\n' >&2
    exit 70
fi
omctest_pb_usage() {
    printf 'USAGE\n\tpasteboard "Pasteboard Name" put[set]|get "String To Set"\n' >&2
}
if [ $# -lt 1 ]; then
    omctest_pb_usage
    exit 255
fi
omctest_pb_dir="$OMCTEST_UI/pb"
[ -d "$omctest_pb_dir" ] || /bin/mkdir -p "$omctest_pb_dir" || exit 70
# A board name is a token to the real tool and an arbitrary string here, so it is
# MAPPED rather than trusted as a filename: everything outside [A-Za-z0-9._-]
# becomes "_", which keeps the name readable in a kept scratch, and a checksum of
# the ORIGINAL name is appended so two names that flatten alike still get two
# files. This is also what makes a name containing "/" or a newline harmless,
# where the old wrapper had to refuse one outright.
#
# A name that is already all [A-Za-z0-9._-], and 96 characters or fewer, is its
# own file name with ".plain" appended, with no tr, cut, cksum or awk: an applet
# keeps per-window state in boards and reads them dozens of times a handler, and
# those four processes made every call about 9 ms instead of 3.6. The two forms
# cannot meet: a mapped name always ends in "." and digits, a plain one in ".plain".
# The characters are listed, not given as ranges: a range follows the locale's
# collation, and in a UTF-8 locale A-Z can take in accented letters, whose two
# Unicode spellings APFS treats as one file name.
case "$1" in
    ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*) omctest_pb_plain=0 ;;
    *) if [ "${#1}" -le 96 ]; then omctest_pb_plain=1; else omctest_pb_plain=0; fi ;;
esac
if [ "$omctest_pb_plain" = "1" ]; then
    # APFS folds case and the real tool does not: "Foo" and "foo" are two boards
    # there. Each capital letter gets a "^" before it, a character no plain name
    # holds, so names that differ only in case still get two files.
    case "$1" in
        *[ABCDEFGHIJKLMNOPQRSTUVWXYZ]*)
            omctest_pb_rest=$1
            omctest_pb_name=''
            while [ -n "$omctest_pb_rest" ]; do
                omctest_pb_char=${omctest_pb_rest%"${omctest_pb_rest#?}"}
                omctest_pb_rest=${omctest_pb_rest#?}
                case "$omctest_pb_char" in
                    [ABCDEFGHIJKLMNOPQRSTUVWXYZ]) omctest_pb_name="$omctest_pb_name^$omctest_pb_char" ;;
                    *) omctest_pb_name="$omctest_pb_name$omctest_pb_char" ;;
                esac
            done
            ;;
        *) omctest_pb_name=$1 ;;
    esac
    omctest_pb_file="$omctest_pb_dir/$omctest_pb_name.plain"
else
    omctest_pb_safe=$(printf '%s' "$1" | LC_ALL=C /usr/bin/tr -c 'A-Za-z0-9._-' '_' | /usr/bin/cut -c1-96)
    omctest_pb_sum=$(printf '%s' "$1" | /usr/bin/cksum | /usr/bin/awk '{print $1}')
    omctest_pb_file="$omctest_pb_dir/$omctest_pb_safe.$omctest_pb_sum"
fi
shift
case "${1:-}" in
    put|set)
        if [ $# -ge 2 ]; then
            printf '%s' "$2" > "$omctest_pb_file"
        else
            /bin/cat > "$omctest_pb_file"
        fi
        ;;
    get)
        [ -f "$omctest_pb_file" ] && /bin/cat "$omctest_pb_file"
        ;;
    '')
        omctest_pb_usage
        exit 255
        ;;
    *)
        printf "Unknown pasteboard operation. Allowed operations are 'put' and 'get'\n" >&2
        exit 255
        ;;
esac
exit 0
STUB
}

omctest_emit_stub_open() {
    /bin/cat <<'STUB'
#!/bin/sh
# open (omctest stub). The real tool opens files and applications, shows files in the
# Finder or file manager, and launches applets: under test none of that may happen.
# Record the arguments, one call per line, and succeed.
printf '%s\n' "$(printf '%s' "$*" | /usr/bin/tr '\n' ' ')" >> "$OMCTEST_UI/opened.log"
exit 0
STUB
}

omctest_emit_stub_notify() {
    /bin/cat <<'STUB'
#!/bin/sh
# notify (omctest stub). The real tool posts a Notification Center item: it
# needs permission, pollutes the session, and asserts nothing. Record only.
printf '%s\n' "$(printf '%s' "$*" | /usr/bin/tr '\n' ' ')" >> "$OMCTEST_UI/notifications.log"
exit 0
STUB
}

omctest_emit_stub_omc_next_command() {
    /bin/cat <<'STUB'
#!/bin/sh
# omc_next_command (omctest stub). The real tool asks the app to dispatch
# another command after the current handler exits; queue it instead, so a test
# can assert the request was made and drain it synchronously.
# The real tool writes ONE file named for the GUID with fopen(...,"w"), so two
# calls inside one handler leave only the LAST id for the engine to dispatch.
# Appending here made the harness run both and report a request the engine had
# already discarded. The full history is kept separately, for a test that wants
# to assert the handler asked twice.
if [ $# -ne 2 ] || [ -z "$2" ]; then
    printf 'omc_next_command usage [%s]\n' "$*" >> "$OMCTEST_UI/errors.log"
    exit 255
fi
printf '%s\n' "$2" >> "$OMCTEST_UI/chain.log"
printf '%s\n' "$2" > "$OMCTEST_UI/chain.queue"
exit 0
STUB
}

omctest_emit_stub_omc_dialog_control() {
    /bin/cat <<'STUB'
#!/bin/sh
# omc_dialog_control (omctest recording stub).
# The real tool is a harmless no-op with no window - which is why handlers can
# run headless at all - but a no-op discards the largest observable output most
# handlers have. This one remembers, in two artifacts: a journal of every call
# in order, and a last-write-wins virtual window.
uuid="$1"; target="$2"
# A window uuid is an opaque token, never a path. Unvalidated it was interpolated
# straight into "$OMCTEST_UI/win-$uuid", so a handler passing a path in that slot
# - exactly the kind of bug this harness exists to catch - made the stub write
# outside the scratch and survive the cleanup trap.
case "$uuid" in
    ''|*/*|*..*)
        printf 'bad window uuid [%s]\n' "$uuid" >> "$OMCTEST_UI/errors.log"
        exit 0
        ;;
esac
# The real tool rejects argc < 4 with a usage dump and exit -1 (255), writing
# nothing. "shift 2" alone does not cover this: with exactly two arguments the
# shift SUCCEEDS, the verb becomes the empty string, and the bare-value arm below
# would wipe a table's rows for a call the engine refused outright. Reachable
# from an ordinary handler bug - "$d" "$u" 100 $rows with rows empty.
if [ $# -lt 3 ]; then
    printf 'usage (argc<4) [%s] [%s]\n' "$uuid" "$target" >> "$OMCTEST_UI/errors.log"
    exit 255
fi
# The two words removed in 6.0 with nib dialogs: the real tool refuses them with
# exit -1 (255) and writes nothing (IsRemovedInstructionWord in main.c). Without
# this they would fall through to the bare-value arm below and be written into
# the control as its value, which the real tool no longer does.
case "$3" in
    omc_set_command_id|omc_scroll)
        printf 'removed verb [%s] [%s]\n' "$3" "$target" >> "$OMCTEST_UI/errors.log"
        exit 255 ;;
esac
shift 2
win="$OMCTEST_UI/win-$uuid"
# The test, then mkdir only for a window's first write: this stub runs for every
# write a handler makes, and each process it starts costs about 2 ms.
[ -d "$win" ] || /bin/mkdir -p "$win"

# 1. Journal every call. A single printf >> is one O_APPEND write, so concurrent
#    handlers interleave whole lines and order IS line order - no counter to
#    race on. Tabs and newlines inside arguments are flattened here; the row
#    files below keep them intact. Each argument is followed by a space, and only
#    one holding a tab or a newline goes through tr - in the C locale, where a
#    byte that is not UTF-8 does not stop it ("Illegal byte sequence") and cut
#    the line short, as the old tr over the whole line did.
tab=$(printf '\t')
nl='
'
journaled=''
for arg; do
    case "$arg" in
        *"$tab"*|*"$nl"*) arg=$(printf '%s' "$arg" | LC_ALL=C /usr/bin/tr '\t\n' '  ') ;;
    esac
    journaled="$journaled$arg "
done
printf '%s\t%s\t%s\n' "$uuid" "$target" "$journaled" >> "$OMCTEST_UI/journal.tsv"

# 2. Resolve the target to a file prefix; flag writes to undeclared view ids.
case "$target" in
    omc_window|omc_application|omc_workspace) v="$win/$target" ;;
    *[!0-9]*|'') printf 'bad target [%s]\n' "$target" >> "$OMCTEST_UI/errors.log"; exit 0 ;;
    *)  v="$win/v$target"
        # -s, not -f: a file that exists but is empty means "no ids were
        # extracted", and treating that as "no id is known" flagged every
        # legitimate write. Either way the runner has already said out loud that
        # the check is off, so the stub simply does not run it.
        if [ -s "$OMCTEST_UI/known_ids.txt" ] \
           && ! /usr/bin/grep -q -x -- "$target" "$OMCTEST_UI/known_ids.txt"; then
            printf '%s %s\n' "$target" "$*" >> "$OMCTEST_UI/unknown_ids.log"
        fi ;;
esac

# 3. Scripted failure, for exercising handler error paths (ui_fail).
if [ -f "$win/fail_ids" ] && /usr/bin/grep -q -x -- "$target" "$win/fail_ids"; then
    exit 1
fi

# Prints 0, never empty: "[ "$2" -lt "" ]" is a shell error, and it was landing
# in the handler log for any selection on a view with no rows yet.
row_count() {
    if [ -f "$v.rows" ]; then /usr/bin/awk 'END { print NR }' "$v.rows"; else printf '0'; fi
}

# 4. Replay the verb onto the virtual window.
verb="$1"
case "$verb" in
    omc_enable)  printf '1' > "$v.enabled" ;;
    omc_disable) printf '0' > "$v.enabled" ;;
    omc_show)    printf '1' > "$v.visible" ;;
    omc_hide)    printf '0' > "$v.visible" ;;
    omc_set_value_from_stdin)
        /bin/cat > "$v.value"
        # Its optional contentType is gated on argc == 5 too (main.c:404-406).
        [ $# -eq 2 ] && printf '%s' "$2" > "$v.content_type" ;;
    omc_table_set_columns)
        shift; : > "$v.columns"
        for col; do printf '%s\n' "$col" >> "$v.columns"; done ;;
    omc_table_remove_all_rows|omc_table_prepare_empty|omc_list_remove_all) : > "$v.rows" ;;
    # The tool's fgets loop drops empty lines ("if there is an empty line, we eat
    # it and not add to the list"), so a trailing newline or a blank line in the
    # middle does NOT become a row. Feeding rows from a find or grep pipeline
    # with a trailing blank is ordinary, and ui_row_count is a headline
    # assertion, so keeping them would over-report on the most common shape.
    # The argv forms below deliberately do NOT filter: the tool keeps an empty
    # ARGUMENT as an empty row.
    omc_table_set_rows_from_stdin|omc_list_set_items_from_stdin)
        /usr/bin/grep -v '^$' > "$v.rows" ;;
    omc_table_add_rows_from_stdin|omc_list_append_items_from_stdin)
        /usr/bin/grep -v '^$' >> "$v.rows" ;;
    # -r, not -f: a file that exists but cannot be opened leaves the rows alone
    # in the tool, because its fopen returns NULL - truncating here would be a
    # divergence in the direction that hides a handler bug.
    omc_table_set_rows_from_file|omc_list_set_items_from_file)
        [ -r "$2" ] && /usr/bin/grep -v '^$' "$2" > "$v.rows" ;;
    omc_table_add_rows_from_file|omc_list_append_items_from_file)
        [ -r "$2" ] && /usr/bin/grep -v '^$' "$2" >> "$v.rows" ;;
    omc_table_set_rows|omc_list_set_items)
        shift; : > "$v.rows"
        for row; do printf '%s\n' "$row" >> "$v.rows"; done ;;
    omc_table_add_rows|omc_list_append_items)
        shift
        for row; do printf '%s\n' "$row" >> "$v.rows"; done ;;
    omc_select_row)
        # No index, or a non-numeric one, is a SILENT NO-OP: the tool's
        # one-argument branch is gated on itemCount == 5, so with anything else
        # nothing is stored and the previous selection survives. Clearing here
        # instead would test the classic handler bug - omc_select_row "$idx"
        # with $idx empty - as "the selection was cleared" while the live app
        # keeps the old row selected. Phase 0 records this no-op as worth
        # reproducing exactly rather than papering over.
        case "$2" in
            ''|*[!0-9]*) : ;;
            *) if [ "$2" -lt "$(row_count)" ]; then printf '%s' "$2" > "$v.selection"
               else : > "$v.selection"; fi ;;   # out of range clears, like the real tool
        esac ;;
    omc_select_row_with_content)
        /usr/bin/awk -F '\t' -v text="$2" -v col="${3:-0}" '
            { hit = 0
              if (col > 0) { if ($col == text) hit = 1 }
              else { for (i = 1; i <= NF; i++) if ($i == text) { hit = 1; break } }
              if (hit) { printf "%d", NR - 1; exit } }' \
            "$v.rows" > "$v.selection" 2>/dev/null ;;
    omc_deselect) : > "$v.selection" ;;
    omc_set_property)
        key=$(printf '%s' "$2" | /usr/bin/tr -c 'A-Za-z0-9_.-' '_')
        printf '%s' "$3" > "$v.prop.$key" ;;
    omc_set_state)
        key=$(printf '%s' "$2" | /usr/bin/tr -c 'A-Za-z0-9_.-' '_')
        printf '%s' "$3" > "$v.state.$key" ;;
    omc_present_alert|omc_present_confirmation_dialog)
        { printf 'title\t%s\nmessage\t%s\n' "$2" "$3"
          if [ $# -gt 3 ]; then
              shift 3
              for b; do printf 'button\t%s\n' "$b"; done
          fi; } > "$win/pending_alert"                                 # latest, for ui_alert_action
        /bin/cat "$win/pending_alert" >> "$win/present_alerts.log" ;;  # full history
    # Journal-only: real verbs whose effect the virtual window does not model.
    # This is an EXPLICIT list, not an "omc_*" glob, and the difference matters.
    # The real tool's GetInstructionID (omc_dialog_control/main.c:138-165) falls
    # back to omc_set_control_value for ANY word it does not match exactly - so a
    # typo'd verb is not ignored by the engine, it is written into the control as
    # a value, destroying a table's rows on the way. A glob here would swallow
    # that and let the test pass while the app misbehaves. Anything not named in
    # this list or replayed above therefore falls through to the bare-value arm,
    # exactly as the real tool does. The roster is the full 44 of main.c's
    # sInstructionWordList (28 replayed above, the 15 below, and one empty entry
    # that can never match); the two removed words are refused near the top.
    omc_table_set_column_widths|omc_resize|omc_move|\
    omc_select|omc_terminate_ok|omc_terminate_cancel|omc_invoke|omc_present_modal|\
    omc_dismiss_modal|omc_present_toast|omc_dismiss_toast|omc_dismiss_dialog|\
    omc_insert_element|omc_insert_element_row|omc_remove_element) : ;;
    *)  # Not an instruction word, so GetInstructionID falls back to
        # omc_set_control_value. The contentType is decided by ARGUMENT COUNT,
        # not by a word list: main.c:320-327 takes argv[3] as the content type
        # for ANY unrecognized word whenever argc is exactly 5. The five names in
        # the usage text are documentation, not a parser table - "mytype" works
        # just as well, and "json a b" (argc 6) is NOT a content-type call.
        if [ $# -eq 2 ]; then
            printf '%s' "$verb" > "$v.content_type"
            val="$2"
        else
            val="$verb"
        fi
        # On a row-bearing view the real engine REPLACES the rows with this
        # single string - reproduce the destruction, and flag it, because it is
        # almost always a bug. This applies to the content-type form too, which
        # is why it is no longer a separate arm that skipped the rows entirely.
        if [ -f "$v.rows" ]; then
            printf '%s\n' "$val" > "$v.rows"
            printf '%s bare value onto rows: %s\n' "$target" "$val" >> "$OMCTEST_UI/suspect_writes.log"
        fi
        printf '%s' "$val" > "$v.value" ;;
esac
exit 0
STUB
}

# =============================================================================
# Per-file tool overrides
# =============================================================================

# Replace a support tool for this test file. The body is read from stdin:
#
#   omc_stub plister <<'SH'
#   #!/bin/sh
#   exit 1
#   SH
#
# Whole-tool failure is what this is for. Finer-grained failure - one write
# failing while every read still succeeds - still wants state surgery on the
# model, not a stub.
omc_stub() { # <tool>   (body on stdin)
    local tool_name="$1"
    if [ -z "$tool_name" ]; then
        printf 'omctest: omc_stub needs a tool name\n' >&2
        return 1
    fi
    /bin/rm -f "$OMC_OMC_SUPPORT_PATH/$tool_name"
    /bin/cat > "$OMC_OMC_SUPPORT_PATH/$tool_name" || return 1
    /bin/chmod +x "$OMC_OMC_SUPPORT_PATH/$tool_name"
}

# Undo omc_stub. For one of the tools the harness always stubs, "restore"
# means the default recording stub, not the real tool - running the real alert
# would hang the suite.
omc_unstub() { # <tool>
    local tool_name="$1"
    if [ -z "$tool_name" ]; then
        printf 'omctest: omc_unstub needs a tool name\n' >&2
        return 1
    fi
    local stub_name
    for stub_name in $OMCTEST_DEFAULT_STUBS; do
        if [ "$stub_name" = "$tool_name" ]; then
            omctest_install_default_stub "$tool_name" "$OMC_OMC_SUPPORT_PATH"
            return $?
        fi
    done
    /bin/rm -f "$OMC_OMC_SUPPORT_PATH/$tool_name"
    /bin/ln -sf "$OMCTEST_REAL_SUPPORT/$tool_name" "$OMC_OMC_SUPPORT_PATH/$tool_name"
}

# =============================================================================
# Simulating the OMC input surface
# =============================================================================
#
# Lifetime, mirroring the engine: OMC_ACTIONUI_VIEW_* / OMC_ACTIONUI_TABLE_* and
# the OMC_OBJ_* family PERSIST, like a real window's controls and its document,
# until overwritten or explicitly reset. OMC_ACTIONUI_TRIGGER_* and OMC_DLG_* are
# ONE-SHOT: omc_run clears them after every handler.

omc_control() { # <view-id> <value>
    omctest_setvar "OMC_ACTIONUI_VIEW_$1_VALUE" "$2"
}

omc_table_cell() { # <table-id> <column> <value>   (columns 1-based; 0 = whole row, tab-joined)
    omctest_setvar "OMC_ACTIONUI_TABLE_$1_COLUMN_$2_VALUE" "$3"
}

omc_trigger() { # <view-id> [part-id] [context]
    local view_id="$1" part_id="$2" context="$3"
    omctest_setvar "OMC_ACTIONUI_TRIGGER_VIEW_ID" "$view_id" || return 1
    # An empty argument leaves the variable unset, matching the engine's rule
    # that an absent value omits the variable rather than exporting it empty.
    if [ -n "$part_id" ]; then
        omctest_setvar "OMC_ACTIONUI_TRIGGER_VIEW_PART_ID" "$part_id"
    else
        unset OMC_ACTIONUI_TRIGGER_VIEW_PART_ID
    fi
    if [ -n "$context" ]; then
        omctest_setvar "OMC_ACTIONUI_TRIGGER_CONTEXT" "$context"
    else
        unset OMC_ACTIONUI_TRIGGER_CONTEXT
    fi
}

# Build the drop context ActionUI's DropHelper produces:
# {"items":[String],"location":{"x":Double,"y":Double}}. python3 is used only to
# quote the paths correctly.
omc_drop() { # <path> [path ...]
    local helper_python
    helper_python="$(omctest_helper_python)" || return 1
    local context
    context=$("$helper_python" -c 'import json,sys; print(json.dumps({"items": sys.argv[1:], "location": {"x": 0.0, "y": 0.0}}))' "$@") || return 1
    omctest_setvar "OMC_ACTIONUI_TRIGGER_CONTEXT" "$context" || return 1
    # A drop without a preceding omc_trigger still needs a view id.
    [ -n "$OMC_ACTIONUI_TRIGGER_VIEW_ID" ] || OMC_ACTIONUI_TRIGGER_VIEW_ID=""
    export OMC_ACTIONUI_TRIGGER_VIEW_ID
}

# Answer a file/save/input dialog. The engine exports the whole derived family,
# not just the path, so a handler reading OMC_DLG_SAVE_AS_NAME must see it. An
# empty value simulates Cancel: the family is unset, which is what the engine
# leaves behind.
omc_dialog_answer() { # <save_as|choose_file|choose_folder|choose_object|input_text> <value>
    local channel="$1" value="$2"

    if [ "$channel" = "input_text" ]; then
        if [ -n "$value" ]; then
            omctest_setvar "OMC_DLG_INPUT_TEXT" "$value"
        else
            unset OMC_DLG_INPUT_TEXT
        fi
        return 0
    fi

    local prefix
    case "$channel" in
        save_as) prefix="OMC_DLG_SAVE_AS" ;;
        choose_file) prefix="OMC_DLG_CHOOSE_FILE" ;;
        choose_folder) prefix="OMC_DLG_CHOOSE_FOLDER" ;;
        choose_object) prefix="OMC_DLG_CHOOSE_OBJECT" ;;
        *)
            printf 'omctest: unknown dialog channel [%s]\n' "$channel" >&2
            return 1
            ;;
    esac

    if [ -z "$value" ]; then
        unset "${prefix}_PATH" "${prefix}_PARENT_PATH" "${prefix}_NAME" \
              "${prefix}_NAME_NO_EXTENSION" "${prefix}_EXTENSION_ONLY"
        return 0
    fi

    local base=$(/usr/bin/basename "$value")
    omctest_setvar "${prefix}_PATH" "$value"
    omctest_setvar "${prefix}_PARENT_PATH" "$(/usr/bin/dirname "$value")"
    omctest_setvar "${prefix}_NAME" "$base"
    omctest_setvar "${prefix}_NAME_NO_EXTENSION" "$(omctest_stem_of "$base")"
    omctest_setvar "${prefix}_EXTENSION_ONLY" "$(omctest_extension_of "$base")"
}

# The current object - the file or folder the command is acting on. Part of the
# engine's always-exported set, so it persists across handlers until changed;
# omc_object "" clears the family.
omc_object() { # <path>
    local object_path="$1"
    if [ -z "$object_path" ]; then
        unset OMC_OBJ_PATH OMC_OBJ_PARENT_PATH OMC_OBJ_NAME OMC_OBJ_NAME_NO_EXTENSION \
              OMC_OBJ_EXTENSION_ONLY OMC_OBJ_PATH_NO_EXTENSION OMC_OBJ_DISPLAY_NAME
        OMC_OBJ_PATH=""
        export OMC_OBJ_PATH
        return 0
    fi
    local base=$(/usr/bin/basename "$object_path")
    local parent=$(/usr/bin/dirname "$object_path")
    omctest_setvar "OMC_OBJ_PATH" "$object_path"
    omctest_setvar "OMC_OBJ_PARENT_PATH" "$parent"
    omctest_setvar "OMC_OBJ_NAME" "$base"
    omctest_setvar "OMC_OBJ_NAME_NO_EXTENSION" "$(omctest_stem_of "$base")"
    omctest_setvar "OMC_OBJ_EXTENSION_ONLY" "$(omctest_extension_of "$base")"
    omctest_setvar "OMC_OBJ_PATH_NO_EXTENSION" "$parent/$(omctest_stem_of "$base")"
    # Approximated by the basename: the engine asks the file system for the
    # localized display name, which the harness does not reproduce.
    omctest_setvar "OMC_OBJ_DISPLAY_NAME" "$base"
}

omc_clear_event() {
    omctest_unset_matching 'OMC_ACTIONUI_TRIGGER_[A-Za-z0-9_]*|OMC_DLG_[A-Za-z0-9_]*'
}

omc_reset_controls() {
    omctest_unset_matching 'OMC_ACTIONUI_(VIEW|TABLE)_[A-Za-z0-9_]*'
    # The values kept out of the environment, which the line above cannot see.
    local name
    for name in $OMCTEST_UNEXPORTED_NAMES; do
        unset "$name"
    done
    OMCTEST_UNEXPORTED_NAMES=""
}

# Put every control back to the value its ActionUI document DECLARES, which is
# what the user sees before touching anything.
#
# omc_reset_controls alone is not that state. It unsets everything, and a window
# where every toggle is off and every picker is empty is a window that cannot
# exist: QuickPDF ships eleven toggles isOn, so a blanked Optimize run emits
# different qpdf flags than a real one. Tests written against the blank state
# pass while describing something no user ever sees - which is the failure mode
# this whole harness exists to prevent.
#
# Takes ONE document NAME, not a path: "QuickPDF" means Base.lproj/QuickPDF.json.
# Exactly one, and never a list, because ids are only unique WITHIN a document -
# QuickPDF's main window and its Quick Look window both declare an id 200, so
# applying two documents in one call would silently let one window's default
# answer for the other window's control. A test that drives two windows calls
# this once per window, which is what switching windows means anyway.
#
# Resets first, so one call is the whole "freshly opened window" state.
#
# Sets OMCTEST_DEFAULTS_APPLIED to the number of controls it wrote, so a test can
# assert the extraction did something rather than trusting a mechanism that is
# silently inert when it matches nothing. It is 0 whenever this returns nonzero,
# so the count is only ever trustworthy after a zero return.
omc_control_defaults() { # <actionui-document-name>
    local document_name="$1"

    # Zeroed before anything can fail, including the argument check, so the
    # documented invariant - the count is 0 whenever this returns nonzero -
    # holds on every path rather than most of them.
    OMCTEST_DEFAULTS_APPLIED=0
    export OMCTEST_DEFAULTS_APPLIED

    if [ "$#" -ne 1 ]; then
        printf 'omctest: omc_control_defaults takes exactly one document name (got %s)\n' "$#" >&2
        return 1
    fi

    omc_reset_controls

    local doc_path
    doc_path=$(omctest_find_actionui_document "$document_name") || {
        printf 'omctest: no ActionUI document named [%s] in %s\n' \
            "$document_name" "$OMC_APP_BUNDLE_PATH/Contents/Resources" >&2
        return 1
    }

    # The extractor prints ready-to-eval assignments. It cannot merely print
    # "id value" pairs: a declared default may contain a space, a quote or a
    # newline, and this is the code path whose whole job is fidelity to what
    # the document says.
    local assignments
    assignments=$(omctest_extract_control_defaults "$doc_path") || {
        printf 'omctest: reading control defaults from %s failed\n' "$doc_path" >&2
        return 1
    }

    # Checked like every other step, though it catches less than it looks:
    # eval reports the status of the LAST statement, and the extractor always
    # ends with the counter assignment, which always succeeds. So this arm fires
    # only for a genuine PARSE error, which aborts the whole string. Individual
    # bad assignments are prevented at the source instead - see the negative-id
    # guard in the extractor - because they would otherwise pass through here in
    # silence.
    if [ -n "$assignments" ]; then
        eval "$assignments" || {
            printf 'omctest: applying control defaults from %s failed\n' "$doc_path" >&2
            OMCTEST_DEFAULTS_APPLIED=0
            return 1
        }
    fi
    # The assignments export every value; set again, one of a view listed in
    # VALUES_NOT_EXPORTED is not.
    local view_id
    for view_id in $OMCTEST_NOT_EXPORTED_IDS; do
        local value
        eval "value=\${OMC_ACTIONUI_VIEW_${view_id}_VALUE-}"
        [ -n "$value" ] || continue
        omctest_setvar "OMC_ACTIONUI_VIEW_${view_id}_VALUE" "$value"
    done
    export OMCTEST_DEFAULTS_APPLIED
    return 0
}

# Base.lproj, then any other .lproj, then the Resources root.
#
# The root arm is not a nicety: the engine resolves JSON_NAME through
# -[NSBundle pathForResource:ofType:] (OMCActionUIWindowController.mm), which
# finds a document sitting directly in Resources with no .lproj at all. An
# applet that ships its windows unlocalized loads fine in the engine, and
# without this arm the harness would report it missing.
#
# The ORDER is this harness's own choice and deliberately not the engine's.
# NSBundle prefers the user's current localization over Base.lproj; a test that
# resolved that way would assert against a different document depending on who
# ran it. Base.lproj first is deterministic, which is what a test needs. For a
# single-localization applet - both PDF applets today - the two agree anyway.
omctest_find_actionui_document() { # <name> -> prints the path
    local document_name="$1"
    local resources="$OMC_APP_BUNDLE_PATH/Contents/Resources"
    local candidate="$resources/Base.lproj/$document_name.json"
    if [ -f "$candidate" ]; then
        printf '%s' "$candidate"
        return 0
    fi
    local lproj
    for lproj in "$resources"/*.lproj; do
        candidate="$lproj/$document_name.json"
        if [ -f "$candidate" ]; then
            printf '%s' "$candidate"
            return 0
        fi
    done
    candidate="$resources/$document_name.json"
    if [ -f "$candidate" ]; then
        printf '%s' "$candidate"
        return 0
    fi
    return 1
}

# Which element types carry a value, and which of their properties declares its
# initial state, are both read from the ActionUI element schemas that ship beside
# this harness rather than restated here - the same reason a test lib imports an
# applet's view ids instead of retyping them. A new value-bearing element type
# starts working the day its schema lands.
#
# The dispatch is by PROPERTY name, not by element type: a schema says an element
# is observable as a value, and the property it holds that value in is one of a
# small stable set whose conversion rules are the only thing hardcoded below.
omctest_extract_control_defaults() { # <document-path> -> prints shell assignments
    local doc_path="$1"
    local schemas_dir="$(/usr/bin/dirname "$OMCTEST_LIB")/../../Library/actionui_verifier/schemas"
    if [ ! -d "$schemas_dir" ]; then
        printf 'omctest: no ActionUI element schemas at %s - omc_control_defaults needs them to know which elements carry a value\n' \
            "$schemas_dir" >&2
        return 1
    fi
    local helper_python
    helper_python="$(omctest_helper_python)" || return 1
    "$helper_python" "$(omctest_helper_script omctest_control_defaults.py)" \
        "$doc_path" "$schemas_dir"
}

# =============================================================================
# omc_run - dispatching a handler the way the engine would
# =============================================================================

# The applet's handler scripts, one line each, "<stem><TAB><path>", in glob order:
# what omctest_resolve_script searches. Scanning the folder for every dispatch cost
# three processes per file it passed (basename, the stem, tr), about 0.4 s a
# dispatch for an applet of 185 handlers and 2 s for a command with none; the
# index is built with shell built-ins only and searched with one awk.
#
# Built in the CALLING shell: omc_run reads the resolver through a command
# substitution, a subshell, where an index it built would be lost. It is built
# again whenever the folder's modification time moves, which every add, remove and
# rename of a file in it does (to the nanosecond), so a test that adds a handler
# sees it. A name with a tab or a newline cannot be one line of the index; such a
# file is left out and noted, and while one is there every lookup scans the folder
# instead (omctest_resolve_script_scan).
omctest_index_tab=$(printf '\t')
omctest_index_newline='
'
omctest_script_index() {
    local scripts_dir="$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts"
    # Its status is not checked: a folder stat cannot read (none yet) gets an empty
    # stamp, which is a key like any other and moves once the folder appears. BSD stat
    # on macOS, GNU stat on Linux (both to the nanosecond). GNU stat reads -f as "file
    # system status" and printed the file system's free counts, a stamp that moved with
    # any write anywhere and not with this folder. darwin* is tested first on purpose:
    # under dash (Linux's /bin/sh) OSTYPE is empty, which must mean GNU stat.
    local stamp
    case "${OSTYPE:-}" in
        darwin*) stamp="$(/usr/bin/stat -f '%Fm' "$scripts_dir" 2>/dev/null)" ;;
        *) stamp="$(/usr/bin/stat -c '%y' "$scripts_dir" 2>/dev/null)" ;;
    esac
    if [ "${OMCTEST_SCRIPT_INDEX_KEY:-}" = "$scripts_dir|$stamp" ]; then
        return 0
    fi
    local listing=''
    local odd=0
    local candidate
    for candidate in "$scripts_dir"/*; do
        [ -f "$candidate" ] || continue
        local base=${candidate##*/}
        case "$base" in
            *"$omctest_index_tab"*|*"$omctest_index_newline"*) odd=1; continue ;;
        esac
        local stem
        # The rule of omctest_stem_of, inline so the loop starts no subshell: a
        # leading dot does not start an extension, so ".zshrc" is its own stem.
        case "$base" in
            *.*) stem=${base%.*}; [ -n "$stem" ] || stem=$base ;;
            *) stem=$base ;;
        esac
        listing="$listing$stem$omctest_index_tab$candidate$omctest_index_newline"
    done
    OMCTEST_SCRIPT_INDEX=$listing
    OMCTEST_SCRIPT_INDEX_ODD=$odd
    OMCTEST_SCRIPT_INDEX_KEY="$scripts_dir|$stamp"
}

# Resolve Scripts/<command-id>.<ext> case-insensitively, as the engine does.
# When several extensions share a stem the engine's answer is undefined (see the
# contract block); the harness commits to .sh, .py, .zsh, .bash, then any other
# extension, each in glob order - the order omctest_resolve_script_scan tries them.
omctest_resolve_script() { # <command-id>
    [ -n "${OMCTEST_SCRIPT_INDEX_KEY:-}" ] || omctest_script_index
    # A file the index left out can match an ordinary id (the tab or newline may
    # sit in its extension) and can come first in glob order, so while one is
    # present only the scan gives the scan's answer.
    if [ "${OMCTEST_SCRIPT_INDEX_ODD:-0}" = "1" ]; then
        omctest_resolve_script_scan "$1"
        return
    fi
    # The id through the environment, not awk -v, which would read its backslashes
    # as escapes. tolower in the C locale is tr 'A-Z' 'a-z': ASCII letters only.
    local matches="$(printf '%s' "$OMCTEST_SCRIPT_INDEX" \
        | OMCTEST_WANTED_ID="$1" LC_ALL=C /usr/bin/awk -F '\t' 'tolower($1) == tolower(ENVIRON["OMCTEST_WANTED_ID"]) { print substr($0, length($1) + 2) }')"
    local found_sh='' found_py='' found_zsh='' found_bash='' found_other=''
    local path
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        local base=${path##*/}
        case "$base" in
            *.sh) [ -n "$found_sh" ] || found_sh=$path ;;
            *.py) [ -n "$found_py" ] || found_py=$path ;;
            *.zsh) [ -n "$found_zsh" ] || found_zsh=$path ;;
            *.bash) [ -n "$found_bash" ] || found_bash=$path ;;
            *) [ -n "$found_other" ] || found_other=$path ;;
        esac
    done <<MATCHES
$matches
MATCHES
    for path in "$found_sh" "$found_py" "$found_zsh" "$found_bash" "$found_other"; do
        if [ -n "$path" ]; then
            printf '%s' "$path"
            return 0
        fi
    done
    return 1
}

# The same answer by scanning the folder: three processes per file it passes. Kept
# for the names the index cannot hold.
omctest_resolve_script_scan() { # <command-id>
    local command_id="$1"
    local scripts_dir="$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts"
    local wanted=$(printf '%s' "$command_id" | LC_ALL=C /usr/bin/tr 'A-Z' 'a-z')
    # The documented precedence first, then everything else. The engine keys on
    # the lowercased stem with ANY extension stripped and leaves duplicate-stem
    # precedence undefined, so the four below are this harness's deterministic
    # choice - but a .pl, .rb, .applescript or extensionless handler must still
    # resolve, and used to read as "no script for command id".
    local ext
    for ext in sh py zsh bash ''; do
        local candidate
        for candidate in "$scripts_dir"/*; do
            [ -f "$candidate" ] || continue
            local base=$(/usr/bin/basename "$candidate")
            case "$ext" in
                '')
                    # The catch-all pass: skip the four already tried.
                    case "$base" in *.sh|*.py|*.zsh|*.bash) continue ;; esac
                    ;;
                *)
                    case "$base" in *."$ext") ;; *) continue ;; esac
                    ;;
            esac
            # omctest_stem_of, not basename -s: it implements the macOS dotfile
            # rule, so ".zshrc" keeps its whole name as the stem.
            local stem=$(omctest_stem_of "$base" | LC_ALL=C /usr/bin/tr 'A-Z' 'a-z')
            if [ "$stem" = "$wanted" ]; then
                printf '%s' "$candidate"
                return 0
            fi
        done
    done
    return 1
}

# The engine's shell for .sh and for an extension it has no interpreter for, which also runs
# each test file: /bin/sh on macOS (bash 3.2 in POSIX mode), bash on Linux
# (Common/Linux/OMCPlatformInterpreters.h, OMC_PLATFORM_SHELL_PATH), where /bin/sh is dash, which
# has no "source", no [[ ]] and no $'\t'. Tests are written against macOS's /bin/sh, so on Linux
# they get bash too. Tested by OSTYPE as omctest_script_index does: under dash it is empty, which
# means Linux.
omctest_platform_shell() {
    case "${OSTYPE:-}" in
        darwin*) printf '/bin/sh' ;;
        *) printf '/bin/bash' ;;
    esac
}

# The engine's whole table (sExtensionToShellMap, OmcExecutor.cpp:881-896),
# matched case-insensitively as GetShellFromScriptExtension does, so "X.PY" runs
# under Python there and must here. Every extension the table lists is mapped:
# omctest_resolve_script finds a handler of any extension, so a missing arm ran
# a .js or .csh handler under /bin/sh and reported its syntax errors as the
# applet's.
omctest_interpreter_for() { # <script-path>
    local script_path="$1"
    local base=$(/usr/bin/basename "$script_path")
    local ext=$(omctest_extension_of "$base" | LC_ALL=C /usr/bin/tr 'A-Z' 'a-z')
    local shell_path=$(omctest_platform_shell)
    # Linux has no osascript and no jsc, so its engine table does not list these four and
    # runs them with the platform's shell (Common/Linux/OMCPlatformInterpreters.h).
    case "${OSTYPE:-}" in
        darwin*) ;;
        *) case "$ext" in applescript|scpt|js|mjs) ext='' ;; esac ;;
    esac
    case "$ext" in
        sh) printf '%s' "$shell_path" ;;
        py) printf '%s' "$OMCTEST_PYTHON" ;;
        pl) printf '/usr/bin/perl' ;;
        applescript|scpt) printf '/usr/bin/osascript' ;;
        zsh) printf '/bin/zsh' ;;
        bash) printf '/bin/bash' ;;
        csh) printf '/bin/csh' ;;
        tcsh) printf '/bin/tcsh' ;;
        dash) printf '/bin/dash' ;;
        rb) printf '/usr/bin/ruby' ;;
        js|mjs) printf '/System/Library/Frameworks/JavaScriptCore.framework/Versions/Current/Helpers/jsc' ;;
        # kDefaultShell: an unknown or absent extension runs under the platform's shell.
        *) printf '%s' "$shell_path" ;;
    esac
}

# Emits the handler's own output on stdout/stderr and its exit code into a file,
# so the caller can capture the output either way without a pipeline eating the
# status.
omctest_dispatch() { # <command-id> <interpreter> <script> <status-file>
    printf -- '-- %s --\n' "$1"
    local pipe_file="$(omctest_pipe_file "$1")"
    if [ -n "$pipe_file" ]; then
        # The pipeline's status is the handler's. A handler may exit without reading.
        omctest_write_input "$pipe_file" 2>/dev/null | omctest_exec_handler "$2" "$3"
        printf '%s\n' "$?" > "$4"
        return
    fi
    # stdin from /dev/null: a command without STANDARD_INPUT_PIPE has no meaningful
    # stdin, and without this a handler that reads stdin inherits the runner's
    # terminal and hangs the whole suite with no diagnostic and no timeout.
    omctest_exec_handler "$2" "$3" </dev/null
    printf '%s\n' "$?" > "$4"
}

# The pieces of the command's standard input (omctest_command_input.py), or nothing when
# it declares none. The id is matched without case, as the script is.
omctest_pipe_file() { # <command-id>
    [ -d "$OMCTEST_UI/command_input/pipes" ] || return 0
    local wanted="$(printf '%s' "$1" | LC_ALL=C /usr/bin/tr 'A-Z' 'a-z')"
    local candidate="$OMCTEST_UI/command_input/pipes/$wanted"
    if [ -f "$candidate" ]; then
        printf '%s' "$candidate"
    fi
}

# Values are written by the shell's own printf, never by a tool: as a tool's argument a
# long text would meet the limit this input exists to avoid.
omctest_write_input() { # <pipe-file>
    local kind source value
    while IFS="$omctest_index_tab" read -r kind source; do
        case "$kind" in
            value)
                eval "value=\${$source-}"
                printf '%s' "$value"
                ;;
            text) /bin/cat "$source" ;;
        esac
    done < "$1"
}

omctest_exec_handler() { # <interpreter> <script>, standard input given by the caller
    ( cd "$OMCTEST_WORK" 2>/dev/null || exit 127
      # The non-embedded PATH prepend is a .py-only thing in the engine, and it
      # lives here so it applies to one dispatch and never leaks.
      # Keyed on the interpreter omctest_interpreter_for chose, as the engine
      # keys it on its kScriptExtPy match, so "X.PY" gets it too.
      if [ "$OMCTEST_PYTHON_EMBEDDED" != "1" ] && [ "$1" = "$OMCTEST_PYTHON" ]; then
          PATH="$OMCTEST_PYTHON_BIN:$PATH"; export PATH
      fi
      # Also when a test file exported the variable itself instead of using omc_control.
      for view_id in $OMCTEST_NOT_EXPORTED_IDS; do
          export -n "OMC_ACTIONUI_VIEW_${view_id}_VALUE"
      done
      "$1" "$2" )
}

omc_run() { # <command-id>
    local command_id="$1"
    if [ -z "$command_id" ]; then
        printf 'omctest: omc_run needs a command id\n' >&2
        return 127
    fi

    # Here, not in the resolver: it runs in the command substitution below.
    omctest_script_index
    local script_path=$(omctest_resolve_script "$command_id")
    if [ -z "$script_path" ]; then
        printf 'omctest: no script for command id [%s] in %s\n' \
            "$command_id" "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts" >&2
        OMCTEST_STATUS=127
        export OMCTEST_STATUS
        # Recorded in the same file every other dispatch writes: check_status
        # reads that file, so skipping it here left the PREVIOUS run's status in
        # place and "check_status ... 127" compared against a stale 0.
        printf '127\n' > "$OMCTEST_UI/.last_status"
        # Cleared here too. A typo'd or renamed COMMAND_ID is exactly how a test
        # file reaches this branch, and leaving the one-shot variables armed
        # would hand them to the NEXT dispatch - "a leftover
        # OMC_DLG_SAVE_AS_PATH silently answering the next test's save panel" is
        # the thing this clearing exists to prevent.
        omc_clear_event
        return 127
    fi
    local interpreter=$(omctest_interpreter_for "$script_path")
    local status_file="$OMCTEST_UI/.last_status"

    if [ "$OMCTEST_VERBOSE" = "1" ]; then
        omctest_dispatch "$command_id" "$interpreter" "$script_path" "$status_file" 2>&1 \
            | /usr/bin/tee -a "$OMCTEST_UI/handlers.log" >&2
    else
        omctest_dispatch "$command_id" "$interpreter" "$script_path" "$status_file" \
            >> "$OMCTEST_UI/handlers.log" 2>&1
    fi

    OMCTEST_STATUS=$(/bin/cat "$status_file" 2>/dev/null)
    case "$OMCTEST_STATUS" in
        ''|*[!0-9]*) OMCTEST_STATUS=127 ;;
    esac
    export OMCTEST_STATUS

    # One-shot clearing is unconditional: it happens even when the handler
    # failed, because the engine's next dispatch would not carry these either.
    omc_clear_event

    return "$OMCTEST_STATUS"
}

# The common three-liner: set a value, say which control fired, dispatch.
omc_fire() { # <command-id> <view-id> [value]
    local command_id="$1" view_id="$2"
    if [ $# -ge 3 ]; then
        omc_control "$view_id" "$3" || return 1
    fi
    omc_trigger "$view_id" || return 1
    omc_run "$command_id"
}

# =============================================================================
# Alerts, notifications, chains
# =============================================================================

# Script a SEQUENCE of alert answers for the handler runs that follow. When the
# queue is empty the stub falls back to $OMCTEST_ALERT_RC (default 0 = OK).
# Codes follow the tool: 0 OK, 1 Cancel, 2 Other, 3 timed out, 255 error.
# The queue pop is a read-modify-write with no lock, so tests that raise alerts
# from CONCURRENT handlers must use OMCTEST_ALERT_RC instead.
alert_answer() { # <rc> [rc ...]
    local rc
    for rc; do
        printf '%s\n' "$rc" >> "$OMCTEST_UI/alert_answers"
    done
}

alerts_reset() { : > "$OMCTEST_UI/alerts.log"; }

# Discard answers nobody consumed. alerts_reset truncates the LOG, which is what
# a section that counts alerts needs; this truncates the QUEUE, which is what a
# section that scripted an answer the handler never reached needs. Without it a
# leftover answer silently answers the next section's alert - reported from the
# first port to a second applet, where it made a mutation run cascade into
# failures several sections away from the mutation.
alert_answers_reset() { : > "$OMCTEST_UI/alert_answers"; }
# Counts LINES, not non-empty lines: one alert is one line, and an alert raised
# with empty text is still an alert the user was shown.
alerts_count() { /usr/bin/awk 'END { print NR }' "$OMCTEST_UI/alerts.log" 2>/dev/null; }
alerts_mention() { /usr/bin/grep -c -- "$1" "$OMCTEST_UI/alerts.log" 2>/dev/null | /usr/bin/tr -d ' '; }

# Counted the same way as alerts_count, and for the same reason: a notification
# posted with empty text is still a notification the user was shown, and
# "grep -c ." would drop it. The two are the same helper for two tools and had
# drifted apart - alerts_count was fixed in review and this was missed.
notify_count() { /usr/bin/awk 'END { print NR }' "$OMCTEST_UI/notifications.log" 2>/dev/null; }
notify_mention() { /usr/bin/grep -c -- "$1" "$OMCTEST_UI/notifications.log" 2>/dev/null | /usr/bin/tr -d ' '; }
opened_count() { /usr/bin/awk 'END { print NR }' "$OMCTEST_UI/opened.log" 2>/dev/null; }
opened_mention() { /usr/bin/grep -c -- "$1" "$OMCTEST_UI/opened.log" 2>/dev/null | /usr/bin/tr -d ' '; }

# Was a chained command requested? Asserts on the queue without draining it.
# -F, because a command id is a literal, not a pattern: every OMC command id
# contains dots, and as a regex "MyApp.close" also matches "MyAppXclose".
# check_grep and ui_calls are documented pattern helpers and stay regexes.
# What the engine would dispatch NEXT - the one pending slot, not a history.
chain_requested() { # <command-id>
    /usr/bin/grep -c -F -x -- "$1" "$OMCTEST_UI/chain.queue" 2>/dev/null | /usr/bin/tr -d ' '
}

# How many times a chain to this id was ASKED for, across the whole file. Two
# requests in one handler leave one pending slot but two history lines, which is
# the only way to tell that a handler overwrote its own request.
chain_asked() { # <command-id>
    /usr/bin/grep -c -F -x -- "$1" "$OMCTEST_UI/chain.log" 2>/dev/null | /usr/bin/tr -d ' '
}

# Forget every chain request so far, pending and historical.
#
# The counterpart of alerts_reset, and needed for the same reason. "The run did
# not start" is the commonest negative assertion in a router test and it is
# written as chain_asked <runner> being 0 - which, because the history is
# cumulative across the whole file, silently becomes untrue the moment an
# earlier section legitimately started a run. Call this at the top of any
# section that asserts a chain did NOT happen.
chains_reset() {
    : > "$OMCTEST_UI/chain.queue"
    : > "$OMCTEST_UI/chain.log"
}

# Run what omc_next_command queued, in order. Queue-then-drain reproduces the
# engine's actual semantics - the chained command runs after the current script
# exits - rather than the tempting-but-wrong recursive dispatch. The depth limit
# turns a circular chain into a named failure instead of a hung run.
omc_drain_chain() { # [max-depth, default 25]
    local max_depth="${1:-25}" depth=0 worst_rc=0
    while [ -s "$OMCTEST_UI/chain.queue" ]; do
        if [ "$depth" -ge "$max_depth" ]; then
            printf 'omctest: chain depth %s exceeded (circular chain?)\n' "$max_depth" >&2
            return 1
        fi
        local next_id=$(/usr/bin/head -n 1 "$OMCTEST_UI/chain.queue")
        /usr/bin/tail -n +2 "$OMCTEST_UI/chain.queue" > "$OMCTEST_UI/chain.tmp"
        /bin/mv "$OMCTEST_UI/chain.tmp" "$OMCTEST_UI/chain.queue"
        omc_run "$next_id"
        local chain_rc=$?
        # The worst status across the whole chain, not just the last link's: a
        # handler that failed in the middle was invisible, because only the final
        # omc_run's status survived in OMCTEST_STATUS.
        [ "$chain_rc" -eq 0 ] || worst_rc="$chain_rc"
        depth=$((depth + 1))
    done
    return "$worst_rc"
}

# =============================================================================
# Windows and sheets
# =============================================================================

omc_window_switch() { # <name>
    OMC_ACTIONUI_WINDOW_UUID="OMCTEST-$(omctest_slug "$1")-$$"
    # The unprefixed alias moves with it. The engine copies one from the other on every
    # dispatch (OnMyCommand.cpp, CreateEnvironmentVariablesDict) precisely so the two
    # cannot disagree, and the bridge client prefers the unprefixed name - so leaving it
    # behind pointed omc.window() at the window the test had just switched away from.
    ACTIONUI_WINDOW_UUID="$OMC_ACTIONUI_WINDOW_UUID"
    export OMC_ACTIONUI_WINDOW_UUID ACTIONUI_WINDOW_UUID
}

# The child-sheet convention both Notarize and ICEdit implement:
# document_uuid="${parent_uuid:-$window_uuid}". One level deep, which is all any
# applet uses.
omc_child_sheet() { # <name>
    OMCTEST_SAVED_WINDOW_UUID="$OMC_ACTIONUI_WINDOW_UUID"
    OMCTEST_SAVED_PARENT_GUID="$OMC_PARENT_DIALOG_GUID"
    OMC_PARENT_DIALOG_GUID="$OMC_ACTIONUI_WINDOW_UUID"
    OMC_ACTIONUI_WINDOW_UUID="OMCTEST-$(omctest_slug "$1")-$$"
    ACTIONUI_WINDOW_UUID="$OMC_ACTIONUI_WINDOW_UUID"   # see omc_window_switch
    export OMC_ACTIONUI_WINDOW_UUID OMC_PARENT_DIALOG_GUID ACTIONUI_WINDOW_UUID
}

omc_leave_sheet() {
    [ -n "$OMCTEST_SAVED_WINDOW_UUID" ] || return 1
    OMC_ACTIONUI_WINDOW_UUID="$OMCTEST_SAVED_WINDOW_UUID"
    OMC_PARENT_DIALOG_GUID="$OMCTEST_SAVED_PARENT_GUID"
    ACTIONUI_WINDOW_UUID="$OMC_ACTIONUI_WINDOW_UUID"   # see omc_window_switch
    export OMC_ACTIONUI_WINDOW_UUID OMC_PARENT_DIALOG_GUID ACTIONUI_WINDOW_UUID
    OMCTEST_SAVED_WINDOW_UUID=""
    OMCTEST_SAVED_PARENT_GUID=""
}

# Poll a predicate at 10 Hz - for handlers that background a pipeline or
# debounce. Returns 0 as soon as the predicate succeeds, 1 on timeout.
omc_wait_for() { # '<predicate command>' [timeout-seconds, default 5]
    local predicate="$1" timeout_s="${2:-5}"
    local limit=$(/usr/bin/awk -v t="$timeout_s" 'BEGIN { printf "%d", (t * 10) + 0.5 }')
    local ticks=0
    # The predicate is test code, so it runs with the shell the test file runs with.
    local shell_path=$(omctest_platform_shell)
    while [ "$ticks" -le "$limit" ]; do
        if "$shell_path" -c "$predicate" >/dev/null 2>&1; then
            return 0
        fi
        /bin/sleep 0.1
        ticks=$((ticks + 1))
    done
    return 1
}

# =============================================================================
# The check vocabulary
# =============================================================================
#
# Deliberately tiny. Anything else is plain shell against the file system, which
# is the point of choosing shell-native test files.

# The counters are FILES, not shell variables, and that is the whole point.
#
# A shell variable incremented inside a pipeline, a command substitution or a
# "( )" group is incremented in a subshell and the value is lost when it exits.
# So with variable counters, this:
#
#     ui_rows 100 | while read -r row; do check "row $row" ... ; done
#
# - the natural way to assert over rows - printed its FAIL lines to stderr and
# then reported "1 passed, 0 failed" and exited 0. A harness that prints a
# failure and calls the run green is worse than no harness at all, and this was
# the one shape that could do it. Only a file survives a subshell.
#
# One byte appended per check, counted with "wc -c": no read-modify-write, so
# concurrent handlers cannot lose each other's counts either.
check() { # <description> <expected> <actual>
    if [ "$2" = "$3" ]; then
        printf 'p' >> "$OMCTEST_UI/counts.pass"
        printf 'ok   %s\n' "$1" >&2
    else
        printf 'f' >> "$OMCTEST_UI/counts.fail"
        printf 'FAIL %s\n       expected [%s]\n       actual   [%s]\n' "$1" "$2" "$3" >&2
    fi
}

# How many checks of one kind have been counted. Prints 0 rather than nothing
# when none have, so a caller can do arithmetic on it.
omctest_count() { # <pass|fail>
    local kind="$1"
    if [ ! -f "$OMCTEST_UI/counts.$kind" ]; then
        printf '0'
        return 0
    fi
    local counted=$(/usr/bin/wc -c < "$OMCTEST_UI/counts.$kind" | /usr/bin/tr -d ' ')
    printf '%s' "${counted:-0}"
}

# Reset the counters for one test file's run.
omctest_reset_counts() {
    : > "$OMCTEST_UI/counts.pass"
    : > "$OMCTEST_UI/counts.fail"
    # No dispatch has happened yet in this file, so there must be no status for
    # check_status to find.
    /bin/rm -f "$OMCTEST_UI/.last_status"
}

section() { # <header>
    printf '\n== %s ==\n' "$1" >&2
}

check_exists() { # <description> <path>
    check "$1" "yes" "$([ -e "$2" ] && printf 'yes' || printf 'no')"
}

check_absent() { # <description> <path>
    check "$1" "no" "$([ -e "$2" ] && printf 'yes' || printf 'no')"
}

check_grep() { # <description> <pattern> <file>
    check "$1" "yes" "$(/usr/bin/grep -q -- "$2" "$3" 2>/dev/null && printf 'yes' || printf 'no')"
}

# Reads the status FILE rather than the variable, so this is still correct when
# omc_run was called inside a subshell (where the variable assignment is lost).
# Before any dispatch the file does not exist and the variable is "-", so
# check_status can never pass without a handler having run.
check_status() { # <description> <expected-rc>
    local recorded
    if [ -f "$OMCTEST_UI/.last_status" ]; then
        recorded=$(/bin/cat "$OMCTEST_UI/.last_status" 2>/dev/null)
    else
        recorded="$OMCTEST_STATUS"
    fi
    check "$1" "$2" "$recorded"
}

# Summary, machine-readable counts for the runner, and the file's exit status.
#
# This is also the completion marker, and the only writer of the counts file.
# That is deliberate and it is what makes a truncated run impossible to miss: a
# file that stops on line 5 of 50 - an "exit" in a helper, a handler that takes
# the shell with it, a syntax error past the point the parser reached - never
# gets here, so no counts file appears and omctest_run_file fails the file. The
# runner then names it rather than reporting the checks that did run.
#
# So a test file does not declare how many checks it intends to run. It used to
# be able to, and the number bought nothing: it was a hand-maintained constant
# that had to be edited on every added assertion, it was wrong for any file with
# a legitimately conditional section (a signing test that skips without a
# keychain identity), and the truncation it claimed to catch was already caught
# by the marker. Measured, not assumed - an "exit 0" planted partway through a
# 159-line file is reported identically with and without a declared count.
omctest_end() {
    local passed=$(omctest_count pass)
    local failed=$(omctest_count fail)
    # A file that reached the end having asserted nothing is a broken file, not
    # a passing one - a mis-set filter, a fixture that vanished, a whole suite
    # commented out. Left alone it reports "0 passed, 0 failed" and is green.
    if [ "$passed" -eq 0 ] && [ "$failed" -eq 0 ]; then
        printf 'FAIL this file ran no checks at all\n' >&2
        printf 'f' >> "$OMCTEST_UI/counts.fail"
        failed=1
    fi
    printf -- '\n-- %s passed, %s failed --\n' "$passed" "$failed" >&2
    if [ -n "$OMCTEST_COUNTS" ]; then
        printf '%s\t%s\n' "$passed" "$failed" > "$OMCTEST_COUNTS"
    fi
    if [ "$failed" -gt 0 ]; then
        exit 1
    fi
    exit 0
}

# =============================================================================
# Reading the virtual window back
# =============================================================================
#
# Every helper takes an optional trailing window UUID and defaults to the
# current one. That argument is not a corner case: inside a child sheet real
# applets address omc_dialog_control with BOTH uuids, so a sheet test asserts
# sheet controls with "ui_value 71" and parent-window effects with
# "ui_value 62 \"$OMC_PARENT_DIALOG_GUID\"".

omctest_win_dir() { # [window-uuid]
    printf '%s/win-%s' "$OMCTEST_UI" "${1:-$OMC_ACTIONUI_WINDOW_UUID}"
}

omctest_read_file() { # <path>
    [ -f "$1" ] || return 0
    /bin/cat "$1" 2>/dev/null
}

ui_value() { # <view-id> [window-uuid]
    omctest_read_file "$(omctest_win_dir "$2")/v$1.value"
}

ui_content_type() { # <view-id> [window-uuid]
    omctest_read_file "$(omctest_win_dir "$2")/v$1.content_type"
}

# Empty means the control was never touched - which is itself assertable.
ui_enabled() { # <view-id> [window-uuid]
    omctest_read_file "$(omctest_win_dir "$2")/v$1.enabled"
}

ui_visible() { # <view-id> [window-uuid]
    omctest_read_file "$(omctest_win_dir "$2")/v$1.visible"
}

ui_rows() { # <view-id> [window-uuid]
    omctest_read_file "$(omctest_win_dir "$2")/v$1.rows"
}

ui_row_count() { # <view-id> [window-uuid]
    local rows_file="$(omctest_win_dir "$2")/v$1.rows"
    if [ -f "$rows_file" ]; then
        /usr/bin/awk 'END { print NR }' "$rows_file"
    else
        printf '0\n'
    fi
}

ui_columns() { # <view-id> [window-uuid]
    omctest_read_file "$(omctest_win_dir "$2")/v$1.columns"
}

# 0-based index; empty means no selection.
ui_selection() { # <view-id> [window-uuid]
    omctest_read_file "$(omctest_win_dir "$2")/v$1.selection"
}

ui_prop() { # <view-id> <key> [window-uuid]
    omctest_read_file "$(omctest_win_dir "$3")/v$1.prop.$(printf '%s' "$2" | /usr/bin/tr -c 'A-Za-z0-9_.-' '_')"
}

ui_state() { # <view-id> <key> [window-uuid]
    omctest_read_file "$(omctest_win_dir "$3")/v$1.state.$(printf '%s' "$2" | /usr/bin/tr -c 'A-Za-z0-9_.-' '_')"
}

ui_title() { # [window-uuid]
    omctest_read_file "$(omctest_win_dir "$1")/omc_window.value"
}

ui_calls() { # <grep-pattern>
    /usr/bin/grep -c -- "$1" "$OMCTEST_UI/journal.tsv" 2>/dev/null | /usr/bin/tr -d ' '
}

# Empty output means clean. A warning channel rather than a hard failure,
# because omc_insert_element legitimately mints ids at run time; a test that
# wants it strict asserts check "no unknown writes" "" "$(ui_unknown_writes)".
# Honesty note for v1: known_ids.txt is a UNION across every ActionUI document
# in the bundle, so a typo'd write of id 1 to the main window is masked by a
# legitimate id 1 in an unrelated sheet's JSON.
#
# All three answer for the WHOLE FILE: what ui_reset carried forward, then what
# has happened since. See ui_reset.
ui_unknown_writes() {
    omctest_read_diagnostic unknown_ids
}

ui_suspect_writes() {
    omctest_read_diagnostic suspect_writes
}

ui_errors() {
    omctest_read_diagnostic errors
}

omctest_read_diagnostic() { # <log-stem>
    omctest_read_file "$OMCTEST_UI/$1.carried"
    omctest_read_file "$OMCTEST_UI/$1.log"
}

# Declare ids the applet mints at RUN TIME, so writing to them is not "undeclared".
#
# known_ids.txt is extracted STATICALLY from the bundle's ActionUI documents, so an applet that
# builds its window with omc_insert_element - one card per row, ids computed from the row index
# - writes to ids no document could have declared. Every such write lands in unknown_ids.log
# and the standing "no undeclared ids" check reads as a wall of failures for correct code.
#
# That is not new; what is new (API 4) is that it is VISIBLE, because ui_reset no longer throws
# the log away before the check runs. The honest fix is for the test to say which ids the applet
# mints, which keeps the check meaningful for every id it did not name - a typo is still caught.
#
# Ranges are spelled out rather than given as bounds on purpose: an applet that mints
# 2000,2010,2020 should say so, and a test that declares 2000-2999 wholesale has turned the
# check off for a thousand ids.
# REFUSES on an empty known_ids.txt, and that guard is the whole reason this is not a one-line
# append. The stub gates the check on `-s`, not `-f`: an empty file means "nothing was
# extracted", which switches the check OFF rather than declaring that no id is known. Appending
# to it would make it non-empty with a known set of exactly the ids named here - so on a bundle
# whose extraction failed, declaring one runtime id reports EVERY real id in the applet as
# undeclared. The check would not just stay broken, it would invert.
#
# The whole argument list is validated before anything is written, so a bad id in the middle
# cannot leave the earlier ones declared and the later ones not.
# -----------------------------------------------------------------------------
# The remote bridge: a SECOND virtual window, and deliberately not merged with the
# one above.
#
# A Python handler using the omc module writes through two channels. ActionUI verbs
# - values, rows, properties, elements - go over the socket to the fake host, because
# that is the only channel that can READ. OMC's own window verbs - terminate, select,
# resize, set command id - shell out to omc_dialog_control and land in the stub's
# files, which is what ui_value reads.
#
# Merging them was considered and rejected: ui_value would have to make a socket
# round trip on every call, and "empty means never touched" - the property that makes
# ui_enabled honest - would stop being true. Two vocabularies, named for their
# channel, is the smaller surprise. Reach for bridge_value after a handler's
# win.set_value(), and ui_value after its win.set_title().
# -----------------------------------------------------------------------------

# How many times the applet called a bridge method, optionally narrowed to calls whose
# params contain the given pairs.
#
#   check "the table was filled" 1 "$(bridge_called actionui.setRows)"
#   check "view 101 was written" 1 "$(bridge_called actionui.setValue '{"viewID":101}')"
#
# Prints 0 rather than failing when no bridge ran, so an assertion of 0 is meaningful
# in an applet that does not ship the bridge at all.
bridge_called() { # <method> [json-params-subset]
    local method="$1" subset="$2"
    if [ -z "$method" ]; then
        printf 'omctest: bridge_called needs a method name\n' >&2
        return 1
    fi
    if [ -z "$OMCTEST_BRIDGE_LOG" ]; then
        printf '0\n'
        return 0
    fi
    local helper
    helper="$(omctest_helper_python)" || return 1
    "$helper" "$(omctest_helper_script omctest_bridge.py)" \
        called "$OMCTEST_BRIDGE_LOG" "$method" ${subset:+"$subset"}
}

# The value the applet last wrote to an element over the bridge.
#
# Empty when it never wrote one, matching ui_value's "a missing file reads as empty"
# rule. Read from the request log, not asked of the running host: a query would itself
# be a request, and then bridge_called actionui.getValue would count the harness's own
# reads alongside the applet's. It also means this keeps working after the host stops.
bridge_value() { # <view-id> [window-uuid]
    local view_id="$1" window="${2:-$OMC_ACTIONUI_WINDOW_UUID}"
    case "$view_id" in
        ''|*[!0-9]*)
            printf 'omctest: bridge_value: not a view id: [%s]\n' "$view_id" >&2
            return 1 ;;
    esac
    if [ -z "$OMCTEST_BRIDGE_LOG" ]; then
        printf 'omctest: bridge_value: no bridge ran - this applet has no Python handlers, or no actionui_remote.py in Contents/Library/Packages\n' >&2
        return 1
    fi
    local helper
    helper="$(omctest_helper_python)" || return 1
    "$helper" "$(omctest_helper_script omctest_bridge.py)" \
        value "$OMCTEST_BRIDGE_LOG" "$window" "$view_id" "$OMCTEST_BRIDGE_ELEMENTS"
}

ui_declare_ids() { # <view-id> [view-id ...]
    if [ ! -s "$OMCTEST_UI/known_ids.txt" ]; then
        printf 'omctest: ui_declare_ids ignored - no ids were extracted, so the check is already off\n' >&2
        return 1
    fi
    local view_id
    for view_id; do
        case "$view_id" in
            ''|*[!0-9]*)
                printf 'omctest: ui_declare_ids: not a view id: [%s]\n' "$view_id" >&2
                return 1 ;;
        esac
    done
    for view_id; do
        /usr/bin/grep -q -x -- "$view_id" "$OMCTEST_UI/known_ids.txt" 2>/dev/null && continue
        printf '%s\n' "$view_id" >> "$OMCTEST_UI/known_ids.txt"
    done
}

# Make subsequent writes to these ids fail, so a handler's error path runs.
ui_fail() { # <view-id> [view-id ...]
    local win_dir=$(omctest_win_dir)
    /bin/mkdir -p "$win_dir"
    local view_id
    for view_id; do
        printf '%s\n' "$view_id" >> "$win_dir/fail_ids"
    done
}

# The actionID of a button in the most recent omc_present_alert. Button specs
# are "title:role:actionID"; a title containing a colon misparses, which is
# documented rather than worked around. The test then fires that command itself
# with omc_run, which is the same dispatch the engine would perform.
ui_alert_action() { # <button-title> [window-uuid]
    /usr/bin/awk -F '\t' -v want="$1" '
        $1 == "button" {
            n = split($2, parts, ":")
            if (parts[1] == want) { print (n >= 3 ? parts[3] : ""); exit }
        }' "$(omctest_win_dir "$2")/pending_alert" 2>/dev/null
}

ui_alert_title() { # [window-uuid]
    /usr/bin/awk -F '\t' '$1 == "title" { print $2; exit }' \
        "$(omctest_win_dir "$1")/pending_alert" 2>/dev/null
}

ui_alert_message() { # [window-uuid]
    /usr/bin/awk -F '\t' '$1 == "message" { print $2; exit }' \
        "$(omctest_win_dir "$1")/pending_alert" 2>/dev/null
}

# Wipe every virtual window and the journal - a mid-file reset.
#
# The three DIAGNOSTIC logs are carried forward rather than dropped, which is a
# change of meaning in API 4 and the point of the version bump. They used to be
# deleted here, and the cost was invisible: the closing
# `check "no undeclared ids" "" "$(ui_unknown_writes)"` that every guide
# recommends answers only for what happened since the last reset, so in a file
# that resets between sections it covered the last section, and in a file that
# resets at the END of each section it covered NOTHING AT ALL - a check that
# could not fail, in the one place a suite most wants one that can.
#
# A test that has just PROVOKED an error on purpose and wants a clean slate says
# so with ui_reset_diagnostics.
ui_reset() {
    local win_dir
    for win_dir in "$OMCTEST_UI"/win-*; do
        [ -d "$win_dir" ] || continue
        /bin/rm -rf "$win_dir"
    done
    : > "$OMCTEST_UI/journal.tsv"
    local log
    for log in unknown_ids suspect_writes errors; do
        if [ -s "$OMCTEST_UI/$log.log" ]; then
            /bin/cat "$OMCTEST_UI/$log.log" >> "$OMCTEST_UI/$log.carried" 2>/dev/null
        fi
        /bin/rm -f "$OMCTEST_UI/$log.log"
    done
}

# Forget the diagnostics too, carried ones included: for a test that provoked a
# failure deliberately and does not want it counted against the rest of the file.
ui_reset_diagnostics() {
    /bin/rm -f "$OMCTEST_UI/unknown_ids.log" "$OMCTEST_UI/suspect_writes.log" \
               "$OMCTEST_UI/errors.log" \
               "$OMCTEST_UI/unknown_ids.carried" "$OMCTEST_UI/suspect_writes.carried" \
               "$OMCTEST_UI/errors.carried"
}

# =============================================================================
# Fixtures
# =============================================================================
#
# Fixtures are read-only, always. Anything a handler might write to gets copied
# into the test file's own writable area first. Prefer synthesizing a fixture in
# the test file over committing one; reserve committed fixtures for documents
# whose byte-exactness is the point.

fixture() { # <name>
    local name="$1"
    if [ ! -e "$OMCTEST_FIXTURES/$name" ]; then
        printf 'omctest: no such fixture: %s\n' "$OMCTEST_FIXTURES/$name" >&2
        return 1
    fi
    printf '%s' "$OMCTEST_FIXTURES/$name"
}

fixture_copy() { # <name> [dest-dir, default $OMCTEST_WORK]
    local name="$1" dest_dir="${2:-$OMCTEST_WORK}"
    local source_path
    source_path=$(fixture "$name") || return 1
    /bin/mkdir -p "$dest_dir" || return 1
    /bin/cp -R "$source_path" "$dest_dir/" || return 1
    local base=$(/usr/bin/basename "$name")
    /bin/chmod -R u+w "$dest_dir/$base" 2>/dev/null
    printf '%s' "$dest_dir/$base"
}

# =============================================================================
# Runner functions
# =============================================================================
#
# Used by "appletbuilder test" and by applet_build --test. A test file never
# calls these.

# Every "id" in every ActionUI document in the bundle, deduped, one per line.
# The union is v1's admitted masking limitation (see ui_unknown_writes).
omctest_extract_known_ids() { # <app> <out-file>
    local app_path="$1" out_file="$2"
    local helper_python
    helper_python="$(omctest_helper_python)" || return 1
    "$helper_python" "$(omctest_helper_script omctest_known_ids.py)" \
        "$app_path" "$out_file"
}

# Run one test file in its own subshell with its own mock environment. Returns 0
# when the file wrote its counts and 1 when it crashed before doing so; the
# counts and the exit code are both read from files under the file's own scratch
# subtree.
#
# NOTHING travels on stdout. It used to: the suite read this function through a
# command substitution, so a test file's own "printf" prepended itself to the
# counts line and was parsed as part of the number - silently inflating the
# totals, or, with a newline in it, producing an arithmetic syntax error that
# killed the whole runner mid-loop and skipped every remaining file. Debug
# output from a test file is the normal case, not an exotic one, and a harness
# that miscounts because of it is worse than no harness. The test file's stdout
# now goes to the handler log; its ok/FAIL lines were always on stderr.
omctest_run_file() { # <app> <testfile>
    local app_path="$1" test_file="$2"
    local label=$(omctest_label_for "$test_file")
    /bin/mkdir -p "$OMCTEST_SCRATCH/$label" || return 1
    local counts_file="$OMCTEST_SCRATCH/$label/counts"
    local rc_file="$OMCTEST_SCRATCH/$label/rc"
    /bin/rm -f "$counts_file" "$rc_file"

    (
        OMCTEST_COUNTS="$counts_file"
        export OMCTEST_COUNTS
        # Every exit from this subshell, not just the tidy one at the bottom: a
        # prepare_env failure after the host started, or anything else that leaves
        # early, would otherwise orphan a process holding a socket for the rest of
        # the run. The suite-level scratch trap cannot help - it runs in the parent,
        # where OMCTEST_BRIDGE_PID was never set.
        trap omctest_stop_bridge EXIT
        omctest_prepare_env "$app_path" "$label" || exit 70
        # Loud on failure. The stub skips the undeclared-id check entirely when
        # known_ids.txt is absent, so a silent failure here turns the
        # recommended "no unknown writes" assertion into a vacuous pass.
        if ! omctest_extract_known_ids "$app_path" "$OMCTEST_UI/known_ids.txt" \
           || [ ! -s "$OMCTEST_UI/known_ids.txt" ]; then
            printf 'omctest: no view ids extracted - the undeclared-id check is OFF for this file\n' >&2
        fi
        OMCTEST_PREPARED=1
        export OMCTEST_PREPARED
        # stdout only - stderr carries the ok/FAIL lines and must keep streaming. The platform's
        # shell, as the engine runs a .sh handler (omctest_platform_shell).
        "$(omctest_platform_shell)" "$test_file" >> "$OMCTEST_UI/handlers.log"
        file_rc=$?
        exit "$file_rc"   # the EXIT trap above stops the bridge, on this path and every other
    )
    local rc=$?
    # The caller reads this function through a command substitution, which is
    # itself a subshell - so a variable set here would never reach it. The exit
    # code of a crashed file travels by file instead.
    printf '%s\n' "$rc" > "$rc_file"

    [ -f "$counts_file" ]
}

# Run every *.test.sh in a directory, in lexical order, and aggregate. Detail to
# stderr, one machine-readable line on stdout. Exit 0 all passed, 1 any failure
# or crash, 2 no tests found.
omctest_run_suite() { # <app> <tests-dir> [filter-glob]
    local app_path="$1" tests_dir="$2" filter="$3"
    local own_scratch=0 total_pass=0 total_fail=0 file_count=0

    if [ ! -d "$tests_dir" ]; then
        printf 'omctest: no tests directory at %s\n' "$tests_dir" >&2
        return 2
    fi

    # Set here as well as in prepare_env: prepare_env runs inside a per-file
    # subshell, so the suite-level cleanup would otherwise have no idea where the
    # real pasteboard tool is and would sweep nothing after a crashed file.
    OMCTEST_REAL_SUPPORT=$(omctest_real_support_dir "$app_path")
    export OMCTEST_REAL_SUPPORT

    omctest_isolation_lint "$app_path"

    if [ -z "$OMCTEST_SCRATCH" ] || [ ! -d "$OMCTEST_SCRATCH" ]; then
        OMCTEST_SCRATCH=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/omctest.XXXXXX") || return 1
        export OMCTEST_SCRATCH
        own_scratch=1
        trap 'omctest_cleanup_scratch' EXIT
        trap 'omctest_cleanup_scratch; exit 130' INT
        trap 'omctest_cleanup_scratch; exit 143' TERM
    fi

    OMCTEST_TESTS="$tests_dir"
    export OMCTEST_TESTS

    local test_file
    for test_file in "$tests_dir"/*.test.sh; do
        [ -f "$test_file" ] || continue
        local base=$(/usr/bin/basename "$test_file")
        if [ -n "$filter" ]; then
            case "$base" in
                $filter) ;;
                *) continue ;;
            esac
        fi
        local label=$(omctest_label_for "$test_file")
        if [ -d "$OMCTEST_SCRATCH/$label" ]; then
            # Two matched files slug to one label, so they would share a scratch
            # subtree and a window uuid. Refused rather than run: the second one
            # would read the first one's virtual window and could pass having
            # dispatched nothing.
            printf 'omctest: two test files use the label "%s" - rename one (%s)\n' \
                "$label" "$base" >&2
            total_fail=$((total_fail + 1))
            continue
        fi
        file_count=$((file_count + 1))
        printf '\n### %s\n' "$base" >&2

        if ! omctest_run_file "$app_path" "$test_file"; then
            # No counts file means the file never reached omctest_end. Never
            # silently dropped: it counts as a failure and is named. The two
            # cases are named apart because they are diagnosed differently, and
            # because "CRASH (exit 0)" reads like a contradiction - a file that
            # stopped early with a success status is the quiet one, and the one
            # worth spelling out.
            local crash_rc=$(/bin/cat "$OMCTEST_SCRATCH/$label/rc" 2>/dev/null)
            if [ "${crash_rc:-1}" = "0" ]; then
                printf 'INCOMPLETE %s (exited 0 before reaching omctest_end - whatever ran after that point did not run)\n' "$base" >&2
            else
                printf 'CRASH %s (exit %s)\n' "$base" "${crash_rc:-?}" >&2
            fi
            total_fail=$((total_fail + 1))
            continue
        fi
        local counts=$(/bin/cat "$OMCTEST_SCRATCH/$label/counts" 2>/dev/null)
        local pass_n=$(printf '%s' "$counts" | /usr/bin/cut -f 1)
        local fail_n=$(printf '%s' "$counts" | /usr/bin/cut -f 2)
        # Guarded before the arithmetic: a non-numeric field would be a shell
        # syntax error, which is fatal in a non-interactive shell and would take
        # the rest of the suite with it.
        case "$pass_n" in ''|*[!0-9]*) pass_n=0 ;; esac
        case "$fail_n" in ''|*[!0-9]*) fail_n=1 ;; esac
        total_pass=$((total_pass + pass_n))
        total_fail=$((total_fail + fail_n))
    done

    if [ "$file_count" -eq 0 ]; then
        printf 'omctest: no test files matched in %s\n' "$tests_dir" >&2
        return 2
    fi

    printf 'omctest: %s passed, %s failed, %s files\n' "$total_pass" "$total_fail" "$file_count"
    if [ "$own_scratch" = "1" ] && [ "$OMCTEST_KEEP_SCRATCH" = "1" ]; then
        printf 'omctest: scratch kept at %s\n' "$OMCTEST_SCRATCH" >&2
    fi
    [ "$total_fail" -eq 0 ] || return 1
    return 0
}

# =============================================================================
# Bootstrap
# =============================================================================
#
# Ordered and exclusive. The runner exports OMCTEST_RUNNER=1 in its own process,
# so a test-file child inherits BOTH variables - OMCTEST_PREPARED must therefore
# be tested first and win.

# Standalone mode: no runner built anything, so build it here. The .app comes
# from $OMCTEST_APP, or from the single *.app beside the test file's Tests/
# directory.
omctest_standalone_init() {
    local test_file="$0"
    local test_dir=$(cd "$(/usr/bin/dirname "$test_file")" >/dev/null 2>&1 && pwd)
    [ -n "$test_dir" ] || test_dir=$(pwd)

    local app_path
    if [ -n "$OMCTEST_APP" ]; then
        app_path="$OMCTEST_APP"
    else
        local project_dir=$(/usr/bin/dirname "$test_dir")
        app_path=""
        local count=0
        local candidate
        for candidate in "$project_dir"/*.app; do
            [ -d "$candidate" ] || continue
            app_path="$candidate"
            count=$((count + 1))
        done
        if [ "$count" -ne 1 ]; then
            printf 'omctest: expected exactly one .app beside %s (found %s) - set OMCTEST_APP\n' \
                "$test_dir" "$count" >&2
            return 1
        fi
    fi

    OMCTEST_TESTS="$test_dir"
    export OMCTEST_TESTS
    omctest_prepare_env "$app_path" "$(omctest_label_for "$test_file")" || return 1
    # Same loud failure the runner path has: silence here would leave the
    # undeclared-id check off and the recommended assertion passing vacuously.
    if ! omctest_extract_known_ids "$OMCTEST_APP" "$OMCTEST_UI/known_ids.txt" \
       || [ ! -s "$OMCTEST_UI/known_ids.txt" ]; then
        printf 'omctest: no view ids extracted - the undeclared-id check is OFF\n' >&2
    fi
}

if [ -n "$OMCTEST_PREPARED" ]; then
    # The runner already built everything. Attach: reset this file's counters.
    omctest_reset_counts
elif [ -n "$OMCTEST_RUNNER" ]; then
    # Sourced for the runner functions. Define and do nothing.
    :
else
    omctest_standalone_init || return 1
fi
