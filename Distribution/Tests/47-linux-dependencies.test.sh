#!/bin/bash
# 47-linux-dependencies.test.sh - what an applet declares in CommandAppletLinuxDependencies, as its
# Linux install scripts read it: the checks on the declaration (a package name goes into a command run
# as root), and what is missing on this machine. Nothing is installed here.
. "${OMCTEST_LIB:?set OMCTEST_LIB, or run via: appletbuilder test}"
. "$OMCTEST_TESTS/lib.test.appletbuilder.sh"

linux_scripts="$OMC_APP_BUNDLE_PATH/Contents/Resources/Linux"
plister="$OMC_OMC_SUPPORT_PATH/plister"
sample="$OMCTEST_WORK/dependencies.json"

# The declaration, as JSON: plister reads it as it reads an Info.plist
declare_list() { printf '{"CommandAppletLinuxDependencies": %s}\n' "$1" > "$sample"; }
dependencies() { /bin/bash "$linux_scripts/install-applet.sh" --dependencies "$plister" "$sample" 2>/dev/null; }
problems() { /bin/bash "$linux_scripts/install-applet.sh" --dependencies "$plister" "$sample" 2>&1 >/dev/null; }
usable() { dependencies > /dev/null; printf '%s' "$?"; }
library_with() { declare_list "[{\"library\": \"libx.so.1\", \"packages\": {\"debian\": \"$1\"}}]"; }

section "1. a good declaration"
declare_list '[{"library": "libarchive.so.13", "packages": {"debian": "libarchive13t64", "fedora": "libarchive"}, "reason": "Opens | makes\narchives"},
 {"program": "/usr/bin/file", "packages": {"debian": "file"}, "optional": true}, {"library": "liby.so.2"}]'
check "is usable" "0" "$(usable)"
check "a library, its packages, and its reason on one line" \
    "library|libarchive.so.13|debian=libarchive13t64 fedora=libarchive|required|Opens   makes archives" "$(dependencies | /usr/bin/sed -n 1p)"
check "an optional program" "program|/usr/bin/file|debian=file|optional|" "$(dependencies | /usr/bin/sed -n 2p)"
check "one with no package" "library|liby.so.2||required|" "$(dependencies | /usr/bin/sed -n 3p)"
declare_list '[{"program": "/usr/bin/x", "desktops": ["GNOME", "X-Cinnamon"], "reason": "Shows"}, {"library": "liby.so.2", "desktops": ["KDE"]}]'
check "one for some desktops has their names at the end" "0|program|/usr/bin/x||required|Shows|GNOME X-Cinnamon" "$(usable)|$(dependencies | /usr/bin/sed -n 1p)"
check "after an empty reason too" "library|liby.so.2||required||KDE" "$(dependencies | /usr/bin/sed -n 2p)"
printf '{"Other": 1}\n' > "$sample"
check "none declared is fine" "0|" "$(usable)|$(dependencies)"

section "2. only a plain package name gets through"
for name in libarchive13t64 g++ python3.13 webkitgtk6.0 NetworkManager; do
    library_with "$name"
    check "$name is one" "0" "$(usable)"
done
for name in "-y" "--allow-downgrades" "gvfs-" "a b" "a;b" "/tmp/x" "./x" "x.deb" "x.rpm" "@core" "x=1" "x/sid" "x:arm64" "x*" "" '$(id)'; do
    library_with "$name"
    check "'$name' is not" "1||1" "$(usable)|$(dependencies)|$(problems | /usr/bin/grep -c 'item 1 has a package for debian')"
done

section "3. what else is wrong with an item"
problem_of() { declare_list "$1"; problems; }
check "neither kind" "1" "$(problem_of '[{"reason": "x"}]' | /usr/bin/grep -c 'neither a library nor a program')"
check "both kinds" "1" "$(problem_of '[{"library": "libx.so.1", "program": "/usr/bin/x"}]' | /usr/bin/grep -c 'both a library and a program')"
check "a library with a path" "1" "$(problem_of '[{"library": "/usr/lib/libx.so"}]' | /usr/bin/grep -c 'not a soname')"
check "a program without one" "1" "$(problem_of '[{"program": "file"}]' | /usr/bin/grep -c 'not a full path')"
check "packages that are not a dictionary" "1" "$(problem_of '[{"library": "libx.so.1", "packages": "x"}]' | /usr/bin/grep -c 'not a dictionary')"
check "a system that is none" "1" "$(problem_of '[{"library": "libx.so.1", "packages": {"My System": "x"}}]' | /usr/bin/grep -c 'not an ID')"
problem_with_desktops() { declare_list '[{"library": "libx.so.1", "desktops": '"$1"'}]'; problems; }
for desktops in '"GNOME"' '[]' '{"GNOME": true}' 'true'; do
    check "desktops that are $desktops" "1" "$(problem_with_desktops "$desktops" | /usr/bin/grep -c 'desktops that are not a list of names')"
done
for desktop in 'GNOME KDE' 'a|b' 'a:b' '' '*'; do
    desktops='["GNOME", "'"$desktop"'"]'
    check "a desktop named '$desktop'" "1" "$(problem_with_desktops "$desktops" | /usr/bin/grep -c 'a desktop that is not a name')"
done
check "not a list" "1" "$(problem_of '"x"' | /usr/bin/grep -c 'not a list')"
declare_list '[{"reason": "x"}, {"library": "libx.so.1"}]'
check "a good item beside a bad one is still read" "1|library|libx.so.1||required|" "$(usable)|$(dependencies)"

section "4. the build's validation"
bad="$(ab_make_project BadList)"
info="$bad/Contents/Info.plist"
"$plister" insert CommandAppletLinuxDependencies array "$info" / > /dev/null
"$plister" append dict "$info" /CommandAppletLinuxDependencies > /dev/null
"$plister" insert library string libx.so.1 "$info" /CommandAppletLinuxDependencies/0 > /dev/null
log="$(ab_call_log lib.build.sh validate_info_content "$bad")"
check "a good list passes" "1" "$(printf '%s\n' "$log" | /usr/bin/grep -c 'CommandAppletLinuxDependencies: OK')"
"$plister" insert program string /usr/bin/x "$info" /CommandAppletLinuxDependencies/0 > /dev/null
log="$(ab_call_log lib.build.sh validate_info_content "$bad")"
check "a bad one does not" "1" "$(printf '%s\n' "$log" | /usr/bin/grep -c 'CommandAppletLinuxDependencies: not usable')"
check "and the reason is given" "1" "$(printf '%s\n' "$log" | /usr/bin/grep -c 'both a library and a program')"

section "5. what is missing here"
# --plan runs from inside an applet bundle, and reads nothing of it
fake="$OMCTEST_WORK/Fake.app"
/bin/mkdir -p "$fake/Contents/Linux"
printf '<plist/>\n' > "$fake/Contents/Info.plist"
/bin/cp "$linux_scripts/install-applet.sh" "$fake/Contents/Linux/"
plan() { /bin/bash "$fake/Contents/Linux/install-applet.sh" --plan "$@" | /usr/bin/sed -n '/^dependency/p'; }
check "a program that is there is not listed" "" "$(plan 'program|/bin/sh|debian=x|required|')"
check "one with no package here is, with none" "dependency|/nonexistent/x|-|optional|Why not" \
    "$(plan 'program|/nonexistent/x|other=x|optional|Why not')"
if [ -f /etc/os-release ]; then
    own_id="$(/usr/bin/sed -n 's/^ID=//p' /etc/os-release | /usr/bin/tr -d '"')"
    check "this system's own package comes first" "dependency|libnone.so.1|own|required|" \
        "$(plan "library|libnone.so.1|aaa=other $own_id=own zzz=other|required|")"
    check "a package name is checked again" "dependency|libnone.so.1|-|required|" \
        "$(plan "library|libnone.so.1|$own_id=--option|required|")"
    check "a library that is there is not listed" "" "$(plan 'library|libc.so.6||required|')"
fi

section "6. what the installers run, with the package manager replaced"
# Copies of the scripts with the system's files and programs replaced: apt-get writes its arguments
# down (and fails when the list has a package named bad* or the plug-in), pkexec runs what it is given, and the
# system is an Ubuntu. Nothing real is installed, on either system.
system="$OMCTEST_WORK/system"
/bin/mkdir -p "$system"
printf 'ID=ubuntu\nID_LIKE=debian\n' > "$system/os-release"
apt_log="$system/apt.log"
cat > "$system/apt-get" <<STUB
#!/bin/bash
printf '%s\n' "\$*" >> "$apt_log"
case " \$* " in *" bad"*|*files-nautilus*) exit 100 ;; esac
exit 0
STUB
printf '#!/bin/bash\nexec "$@"\n' > "$system/pkexec"
printf '#!/bin/bash\nprintf "ii  99.0-1"\n' > "$system/dpkg-query"
printf '#!/bin/bash\nprintf "\\tlibhere.so.1 (libc6) => /lib/libhere.so.1\\n"\n' > "$system/ldconfig"
/bin/chmod 755 "$system"/*
replaced() { # <script> <copy>
    /usr/bin/sed -e "s#/etc/os-release#$system/os-release#g" -e "s#/usr/bin/apt-get#$system/apt-get#g" \
        -e "s#/usr/bin/pkexec#$system/pkexec#g" -e "s#/usr/bin/sudo#$system/no-sudo#g" \
        -e "s#/usr/bin/dpkg-query#$system/dpkg-query#g" -e "s#/usr/sbin/ldconfig#$system/ldconfig#g" -e "s#/usr/lib#$system/lib#g" "$1" > "$2"
    /bin/chmod 755 "$2"
}
archive="$OMCTEST_WORK/archive"
applet="$archive/Sample.app"
/bin/mkdir -p "$applet/Contents/Linux" "$applet/Contents/Frameworks/Command.framework/Support"
/bin/ln -s "$plister" "$applet/Contents/Frameworks/Command.framework/Support/plister"
replaced "$linux_scripts/install-applet.sh" "$applet/Contents/Linux/install-applet.sh"
replaced "$linux_scripts/install.sh" "$archive/install.sh"
"$plister" set dict "$applet/Contents/Info.plist" / > /dev/null
applet_declares() { # <JSON list>
    declare_list "$1"
    "$plister" insert CommandAppletLinuxDependencies copy "$sample" /CommandAppletLinuxDependencies "$applet/Contents/Info.plist" / > /dev/null
    {
        printf 'applet_name=Sample\nengine_version=6.0\nruntime_version=6.4\nswift_version=6.4.4\nlibraries=\n'
        printf 'architecture=%s\n' "$(/usr/bin/uname -m)"
        dependencies | /usr/bin/sed 's/^/dependency=/'
    } > "$archive/install-info"
}
run_applet_script() { : > "$apt_log"; output="$(/bin/bash "$applet/Contents/Linux/install-applet.sh" "$@" 2>&1 < /dev/null)"; ran=$?; }
run_install() { : > "$apt_log"; output="$(/bin/bash "$archive/install.sh" --to "$OMCTEST_WORK/installed" --no-register "$@" 2>&1 < /dev/null)"; ran=$?; }
# Pattern-Only keeps apt-get from taking an unknown name with a "." in it as a regular expression
installs() { /usr/bin/sed -n 's/^install -y -o APT::Cmd::Pattern-Only=true //p' "$apt_log" | /usr/bin/tr '\n' '|'; }
says() { printf '%s\n' "$output" | /usr/bin/grep -c -- "$1"; }

two='{"library": "libneed.so.1", "packages": {"debian": "need-debian", "ubuntu": "need-ubuntu"}, "reason": "Does the work"}, {"library": "libhere.so.1", "packages": {"debian": "here"}}'
applet_declares "[$two, {\"program\": \"/nonexistent/x\", \"packages\": {\"debian\": \"extra\"}, \"optional\": true, \"reason\": \"Adds more\"}]"
run_applet_script --install-packages
check "install-applet.sh without an answer installs nothing" "1|" "$ran|$(installs)"
check "but shows each package and its reason" "1|1" \
    "$(says '^  need-ubuntu  *required  *Does the work$')|$(says '^  extra  *optional  *Adds more$')"
run_applet_script --install-packages --yes
check "with --yes it installs what is missing, of this system" "0|need-ubuntu extra|" "$ran|$(installs)"
check "after one refresh of the lists" "1" "$(/usr/bin/grep -c '^update$' "$apt_log")"
run_applet_script --install-packages --yes --no-optional
check "--no-optional leaves the optional one out" "0|need-ubuntu|" "$ran|$(installs)"
run_applet_script --install-packages --nonsense
check "an unknown option is refused" "2|" "$ran|$(installs)"
run_install
check "install.sh without an answer installs nothing" "1|" "$ran|$(installs)"
check "but shows each package and its reason on its screen" "1|1" \
    "$(says '^  need-ubuntu  *required  *Does the work$')|$(says '^  extra  *optional  *Adds more (leave out: --no-optional)$')"
run_install --yes
check "with --yes it installs the same" "0|need-ubuntu extra|" "$ran|$(installs)"
run_install --yes --no-optional
check "and leaves the optional one out" "0|need-ubuntu|" "$ran|$(installs)"

applet_declares "[$two, {\"program\": \"/nonexistent/x\", \"packages\": {\"debian\": \"bad-extra\"}, \"optional\": true}]"
run_applet_script --install-packages --yes
check "an optional package that fails does not keep the others out" "0|need-ubuntu bad-extra|need-ubuntu|" "$ran|$(installs)"
run_install --yes
check "nor in install.sh" "0|need-ubuntu bad-extra|need-ubuntu|" "$ran|$(installs)"
check "which says so at the end" "1" "$(says '^Optional and not installed (above): bad-extra$')"

# One package for both an optional and a required dependency, the optional one listed first
applet_declares "[{\"program\": \"/nonexistent/y\", \"packages\": {\"debian\": \"need-ubuntu\"}, \"optional\": true}, {\"program\": \"/nonexistent/x\", \"packages\": {\"debian\": \"bad-extra\"}, \"optional\": true}, $two]"
run_install --yes
check "a package that is both required and optional is required" "0|need-ubuntu bad-extra|need-ubuntu|" "$ran|$(installs)"
check "and shown once" "1|1" "$(says '^  need-ubuntu ')|$(says '^  need-ubuntu  *required ')"
run_install --yes --no-optional
check "nor is it said to be left out" "0|need-ubuntu||0" "$ran|$(installs)|$(says 'Left out (--no-optional): need-ubuntu')"

# The file manager plug-in, a package file, is optional too. It is offered only to an applet that is
# registered, and this one has nothing to register with, so the exit status is 1
plugin_folder="$OMCTEST_WORK/plug in"
/bin/mkdir -p "$plugin_folder"
for machine in arm64 amd64; do : > "$plugin_folder/command-engine-files-nautilus_6.0-1_$machine.deb"; done
run_with_plugin() {
    : > "$apt_log"
    output="$(XDG_CURRENT_DESKTOP=GNOME /bin/bash "$archive/install.sh" --to "$OMCTEST_WORK/installed" --packages "$plugin_folder" --yes 2>&1 < /dev/null)"
    installs | /usr/bin/sed -e 's#/[^|]*/command-engine-files-nautilus_[^ |]*\.deb#PLUGIN#g'
}
applet_declares "[$two, {\"program\": \"/nonexistent/x\", \"packages\": {\"debian\": \"extra\"}, \"optional\": true}]"
check "a plug-in that fails is left out with the optional ones, once" "PLUGIN need-ubuntu extra|need-ubuntu|" "$(run_with_plugin)"
applet_declares '[{"program": "/nonexistent/x", "packages": {"debian": "extra"}, "optional": true}]'
check "with nothing required, nothing is tried again" "PLUGIN extra|" "$(run_with_plugin)"

applet_declares '[{"library": "libneed.so.1", "packages": {"debian": "bad-need"}}]'
run_applet_script --install-packages --yes
check "a required one that fails is a failure" "1|bad-need|" "$ran|$(installs)"
run_install --yes
check "and stops install.sh" "1|bad-need|" "$ran|$(installs)"

applet_declares '[{"library": "libneed.so.1", "packages": {"fedora": "need"}}, {"program": "/nonexistent/x", "optional": true}]'
run_applet_script --install-packages --yes
check "with no package for this system it fails and names the library" "1||1" "$ran|$(installs)|$(says 'required library libneed.so.1$')"
run_install --yes
check "install.sh goes on, says so, and ends with 1" "1||1" "$ran|$(installs)|$(says '^Still missing: libneed.so.1')"
applet_declares '[{"program": "/nonexistent/x", "optional": true}]'
run_applet_script --check
check "--check does not count an optional one" "1|0" "$(says '^Optional program /nonexistent/x: not installed')|$(says 'MISSING')"
applet_declares '[{"library": "libhere.so.1"}]'
run_applet_script --install-packages --yes
check "with everything there, nothing runs" "0|" "$ran|$(installs)"

section "7. what only some desktops need"
# XDG_CURRENT_DESKTOP is the first argument; the others are the script's
applet_on() { local desktop="$1"; shift; : > "$apt_log"; output="$(XDG_CURRENT_DESKTOP="$desktop" /bin/bash "$applet/Contents/Linux/install-applet.sh" "$@" 2>&1 < /dev/null)"; ran=$?; }
install_on() {
    local desktop="$1"
    shift
    : > "$apt_log"
    output="$(XDG_CURRENT_DESKTOP="$desktop" /bin/bash "$archive/install.sh" --to "$OMCTEST_WORK/installed" --no-register "$@" 2>&1 < /dev/null)"
    ran=$?
}
applet_declares "[$two, {\"program\": \"/nonexistent/x\", \"packages\": {\"debian\": \"viewer\"}, \"optional\": true, \"reason\": \"Shows it in Files\", \"desktops\": [\"Gnome\", \"X-Cinnamon\"]}]"
for desktop in GNOME ubuntu:GNOME GNOME-Classic:GNOME X-Cinnamon; do
    applet_on "$desktop" --install-packages --yes
    check "it is installed on $desktop" "0|need-ubuntu viewer|" "$ran|$(installs)"
    install_on "$desktop" --yes
    check "by install.sh too" "0|need-ubuntu viewer|" "$ran|$(installs)"
done
for desktop in KDE XFCE GNOME-Flashback; do
    applet_on "$desktop" --install-packages --yes
    check "not on $desktop, and nothing is said of it" "0|need-ubuntu||0" "$ran|$(installs)|$(says 'viewer\|nonexistent')"
    install_on "$desktop" --yes
    check "nor by install.sh" "0|need-ubuntu||0" "$ran|$(installs)|$(says 'viewer\|nonexistent')"
done
applet_on "" --install-packages --yes
check "with no desktop session it is left out, and named" "0|need-ubuntu||1" \
    "$ran|$(installs)|$(says '^Not offered, as this is no desktop session.* optional program /nonexistent/x, only needed on Gnome, X-Cinnamon$')"
install_on "" --yes
check "by install.sh too" "0|need-ubuntu||1" "$ran|$(installs)|$(says 'so viewer (Shows it in Files), needed only on Gnome, X-Cinnamon, is not installed')"
install_on "" --yes --no-optional
check "but not when the optional ones are left out anyway" "0|need-ubuntu||0" "$ran|$(installs)|$(says 'viewer')"

applet_declares '[{"library": "libneed.so.1", "packages": {"debian": "need"}, "desktops": ["KDE"]}, {"program": "/bin/sh", "desktops": ["KDE"]}]'
applet_on KDE --check
check "--check counts a required one on its desktop" "1|1" "$ran|$(says '^Required library libneed.so.1: MISSING')"
applet_on GNOME --check
check "not on another" "0|1" "$(says 'MISSING')|$(says '^Required library libneed.so.1: not needed on this desktop, only on KDE$')"
check "one that is there is found on any" "1" "$(says '^Required program /bin/sh: found$')"
applet_on "" --check
check "nor with no desktop session" "0|1" "$(says 'MISSING')|$(says '^Required library libneed.so.1: not installed; only needed on KDE, and this is no desktop session')"
applet_on GNOME --install-packages --yes
check "where nothing is needed, nothing runs" "0||1" "$ran|$(installs)|$(says '^Everything Sample declares it needs here is installed')"
applet_on "" --install-packages --yes
check "and where that is not known, it is not said" "0||0" "$ran|$(installs)|$(says '^Everything')"

applet_declares '[{"program": "/nonexistent/x", "packages": {"debian": "need"}, "desktops": ["KDE"]}, {"library": "libneed.so.1", "packages": {"debian": "need"}, "optional": true}]'
install_on "" --yes
check "a package that is needed anyway is not named as left out" "0|need||0" "$ran|$(installs)|$(says 'No desktop session here.*need ')"

section "8. the build adds to the list"
# plister replaced by one that fails at the call named by its first two arguments
failing="$OMCTEST_WORK/failing-plister"
cat > "$failing" <<STUB
#!/bin/bash
if [ "\$1 \$2" = "\$FAIL_AT" ]; then exit 255; fi
exec "$plister" "\$@"
STUB
/bin/chmod 755 "$failing"
half="$(ab_make_project HalfList)"
info="$half/Contents/Info.plist"
"$plister" insert CommandEngineLinuxRequires array "$info" / > /dev/null
"$plister" append string libsample.so.7 "$info" /CommandEngineLinuxRequires > /dev/null
update_with() { # <the call that fails>
    FAIL_AT="$1" /bin/bash -c '. "$1" > /dev/null 2>&1; plister_tool="$2"; update_linux_dependencies "$3" > /dev/null 2>&1; printf "%s" "$?"' \
        _ "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/lib.build.sh" "$failing" "$half"
}
for call in "set dict" "insert library" "append copy"; do
    check "when '$call' fails, no half item is left, and the older list stays" "1|0|libsample.so.7" \
        "$(update_with "$call")|$("$plister" get count "$info" /CommandAppletLinuxDependencies)|$("$plister" get value "$info" /CommandEngineLinuxRequires/0)"
done
check "the next build then moves it" "0|1|libsample.so.7|" \
    "$(update_with none)|$("$plister" get count "$info" /CommandAppletLinuxDependencies)|$("$plister" get value "$info" /CommandAppletLinuxDependencies/0/library)|$("$plister" get type "$info" /CommandEngineLinuxRequires 2> /dev/null)"

# A library the build finds too, on an item its author limited to some desktops
limited="$(ab_make_project Limited)"
info="$limited/Contents/Info.plist"
printf '{"type": "WebView"}\n' > "$limited/Contents/Resources/Web.json"
declare_list '[{"library": "libwebkitgtk-6.0.so.4", "packages": {"debian": "x", "fedora": "y"}, "desktops": ["GNOME"]}]'
"$plister" insert CommandAppletLinuxDependencies copy "$sample" /CommandAppletLinuxDependencies "$info" / > /dev/null
log="$(ab_call_log lib.build.sh update_linux_dependencies "$limited")"
check "stays limited, and the log says so" "1|GNOME|1" \
    "$("$plister" get count "$info" /CommandAppletLinuxDependencies)|$("$plister" get value "$info" /CommandAppletLinuxDependencies/0/desktops/0)|$(printf '%s\n' "$log" | /usr/bin/grep -c 'needs libwebkitgtk-6.0.so.4 (a WebView), which .* limits to some desktops')"

# A QuickLook needs WebKitGTK for some files only; a WebView needs it always
preview="$(ab_make_project Preview)"
info="$preview/Contents/Info.plist"
listed() { "$plister" get value "$info" "/CommandAppletLinuxDependencies/$1" 2> /dev/null; }
printf '{"type": "QuickLook"}\n' > "$preview/Contents/Resources/Preview.json"
ab_call_log lib.build.sh update_linux_dependencies "$preview" > /dev/null
check "for a QuickLook, WebKitGTK is optional" "libwebkitgtk-6.0.so.4|true|Shows previews of PDF and HTML files|libwebkitgtk-6.0-4|webkitgtk6.0" \
    "$(listed 0/library)|$(listed 0/optional)|$(listed 0/reason)|$(listed 0/packages/debian)|$(listed 0/packages/fedora)"
check "and the list is valid" "0" "$(/bin/bash "$OMC_APP_BUNDLE_PATH/Contents/Resources/Linux/install-applet.sh" --dependencies "$plister" "$info" > /dev/null 2>&1; printf %s "$?")"
printf '{"type": "WebView"}\n' > "$preview/Contents/Resources/Web.json"
log="$(ab_call_log lib.build.sh update_linux_dependencies "$preview")"
check "when the applet gets a WebView later, the list stays and the log says so" "1|true|1" \
    "$("$plister" get count "$info" /CommandAppletLinuxDependencies)|$(listed 0/optional)|$(printf '%s\n' "$log" | /usr/bin/grep -c 'needs libwebkitgtk-6.0.so.4 (a WebView), which CommandAppletLinuxDependencies has as optional')"
"$plister" remove "$info" /CommandAppletLinuxDependencies > /dev/null
ab_call_log lib.build.sh update_linux_dependencies "$preview" > /dev/null
check "with both, WebKitGTK is needed" "1|Shows web pages|" \
    "$("$plister" get count "$info" /CommandAppletLinuxDependencies)|$(listed 0/reason)|$(listed 0/optional)"
# A QuickLook does not make optional what the build needs for another reason
/bin/rm -f "$preview/Contents/Resources/Web.json"
"$plister" remove "$info" /CommandAppletLinuxDependencies > /dev/null
"$plister" insert CommandEngineLinuxRequires array "$info" / > /dev/null
"$plister" append string libwebkitgtk-6.0.so.4 "$info" /CommandEngineLinuxRequires > /dev/null
ab_call_log lib.build.sh update_linux_dependencies "$preview" > /dev/null
check "a QuickLook and WebKitGTK from CommandEngineLinuxRequires: needed" "1|" \
    "$("$plister" get count "$info" /CommandAppletLinuxDependencies)|$(listed 0/optional)"

# The package of a library, asked of dpkg and rpm: both replaced, on a Fedora that has dpkg too
printf '#!/bin/bash\nexit 1\n' > "$system/dpkg-query"
printf '#!/bin/bash\nprintf "here-fedora\\n"\n' > "$system/rpm"
/bin/chmod 755 "$system/rpm"
{
    printf 'ab_on_macos() { return 1; }\n'
    /usr/bin/sed -n '/^linux_library_packages()/,/^}/p' "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/lib.build.sh" |
        /usr/bin/sed -e "s#/usr/bin/dpkg-query#$system/dpkg-query#g" -e "s#/usr/bin/rpm#$system/rpm#g" -e "s#/usr/sbin/ldconfig#$system/ldconfig#g"
} > "$system/packages.sh"
check "a Fedora with dpkg installed finds the package with rpm" "fedora=here-fedora" \
    "$(/bin/bash -c '. "$1"; linux_library_packages libhere.so.1' _ "$system/packages.sh")"
printf '#!/bin/bash\nprintf "here-debian:arm64: /lib/libhere.so.1\\n"\n' > "$system/dpkg-query"
check "a Debian with rpm installed finds it with dpkg" "debian=here-debian" \
    "$(/bin/bash -c '. "$1"; linux_library_packages libhere.so.1' _ "$system/packages.sh")"

# A program can name a library by its path, which no package check takes: listing it would stop the
# build, and every one after it
linked="$OMCTEST_WORK/Linked.app"
builder="$OMCTEST_WORK/Builder.app"
/bin/mkdir -p "$linked/Contents/Helpers" "$builder/Contents/Resources/Linux"
printf 'x' > "$linked/Contents/Helpers/tool"
/bin/chmod 755 "$linked/Contents/Helpers/tool"
printf 'print("/opt/x/libq.so\\ttool")\nprint("libq.so.1\\ttool")\n' > "$builder/Contents/Resources/Linux/elf-needed.py"
check "a library a program names by its path is not listed" "libq.so.1" \
    "$(/bin/bash -c '. "$1" > /dev/null 2>&1; OMC_APP_BUNDLE_PATH="$2"; linux_program_requires "$3" 2> /dev/null' \
        _ "$OMC_APP_BUNDLE_PATH/Contents/Resources/Scripts/lib.build.sh" "$builder" "$linked" | /usr/bin/cut -f 1)"

if [ -f /etc/os-release ]; then
    # A clone gets the current install-applet.sh, which does not read the older list, before any build
    older="$(ab_make_project OlderSource)"
    "$plister" insert CommandEngineLinuxRequires array "$older/Contents/Info.plist" / > /dev/null
    "$plister" append string libsample.so.7 "$older/Contents/Info.plist" /CommandEngineLinuxRequires > /dev/null
    ab_call lib.create.sh applet_create_from_template "$older" Cloned "$OMCTEST_WORK" com.example.Cloned "" "" 1 > /dev/null 2>&1
    check "a clone of an applet with the older list gets the current one" "libsample.so.7" \
        "$("$plister" get value "$OMCTEST_WORK/Cloned.app/Contents/Info.plist" /CommandAppletLinuxDependencies/0/library)"
fi

section "9. the archive carries the declaration"
check "install-applet.sh has what make-applet-archive.sh looks for" "1|1" \
    "$(/usr/bin/grep -c '^declared_dependencies()' "$linux_scripts/install-applet.sh")|$(/usr/bin/grep -c "'^declared_dependencies()'" "$linux_scripts/make-applet-archive.sh")"

omctest_end
