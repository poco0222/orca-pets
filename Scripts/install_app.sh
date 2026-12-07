#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: Scripts/install_app.sh [--release | --debug] [--dest DIR|NAME.app]
                             [--no-launch] [--allow-adhoc] [--allow-identity-change]

Build, verify, and install MikoPet, then open the installed copy.
  --release                Build a release bundle (default).
  --debug                  Build a debug bundle.
  --dest PATH              Install under PATH, or use an explicit .app path.
                           Defaults to INSTALL_DIR, then /Applications.
  --no-launch              Stop the installed copy only; leave it closed.
  --allow-adhoc            Permit ad-hoc signing, which can reset L1/L2 grants.
  --allow-identity-change  Permit replacing a stable signing requirement.
  -h, --help               Show this help.

SIGN_IDENTITY overrides the default "MikoPet Local Dev" signing identity.
EOF
}

fail() { echo "Error: $*" >&2; exit 1; }

config=--release
dest=${INSTALL_DIR-/Applications}
launch=true
allow_adhoc=false
allow_identity_change=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --release|--debug) config=$1 ;;
        --dest)
            [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || fail "--dest requires a path."
            dest=$2
            shift ;;
        --no-launch) launch=false ;;
        --allow-adhoc) allow_adhoc=true ;;
        --allow-identity-change) allow_identity_change=true ;;
        -h|--help) usage; exit 0 ;;
        *) fail "Unknown argument '$1'. See --help." ;;
    esac
    shift
done

while [[ "$dest" == */ ]]; do dest=${dest%/}; done
[[ -n "$dest" && "${dest##*/}" != .app ]] || fail "Invalid installation destination."
[[ "$dest" == /* ]] || dest="$PWD/$dest"
if [[ "$dest" != *.app ]]; then dest="$dest/MikoPet.app"; fi
parent=$(dirname "$dest")
name=${dest##*/}
[[ "$parent" != / && "$parent/" != *.app/* ]] || fail "Invalid installation destination: $dest"

script_dir=$(realpath "$(dirname "${BASH_SOURCE[0]}")")
dist_app="${script_dir%/*}/dist/MikoPet.app"
bundle_id=com.poco.miko-pet
local_identity="MikoPet Local Dev"
identity=${SIGN_IDENTITY:-}
if [[ "$identity" != - ]]; then
    identities=$(security find-identity -v -p codesigning) || fail "Cannot read code signing identities."
    if [[ -z "$identity" ]]; then
        identity=-
        if [[ "$identities" == *"\"$local_identity\""* ]]; then identity=$local_identity; fi
    elif ! awk -v requested="$identity" '/^[[:space:]]*[0-9]+\)/ {
        hash = $2; sub(/^[^"]*"/, ""); sub(/"$/, "")
        if (toupper(hash) == toupper(requested) || index($0, requested)) found = 1
    } END { exit !found }' <<< "$identities"; then
        fail "Signing identity '$identity' is unavailable. Check SIGN_IDENTITY or run 'bash Scripts/setup_local_signing.sh --create'."
    fi
fi
if [[ "$identity" == - && "$allow_adhoc" == false ]]; then
    fail "A stable signing identity is required. Run 'bash Scripts/setup_local_signing.sh --create', or pass --allow-adhoc to accept possible L1/L2 permission resets."
fi

# Reject the build output before the build can replace a running target.
[[ "$dest" != "$dist_app" && ! "$dest" -ef "$dist_app" ]] || fail "The install target is the build output: $dest"

stage=''
target_lock=''
cleanup() {
    if [[ -n "$stage" ]]; then rm -rf "$stage"; fi
    if [[ -n "$target_lock" ]]; then rm -f "$target_lock"; fi
    rm -f "$build_lock"
}

mkdir -p "${dist_app%/*}"
build_lock="${dist_app%/*}/.MikoPet.install.lock"
shlock -p "$$" -f "$build_lock" || fail "Another install is using this build directory."
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

SIGN_IDENTITY="$identity" bash "$script_dir/build_app.sh" "$config"
plutil -lint "$dist_app/Contents/Info.plist"
"$dist_app/Contents/MacOS/MikoPet" --verify-video-pack "$dist_app/Contents/Resources/VideoPack"
codesign --verify --deep --strict "$dist_app"

designated_requirement() {
    local dr
    # codesign prefixes implicit requirements (including cdhash) with "# ".
    dr=$(codesign -dr - "$1" 2>&1 | sed -En 's/^(# )?designated => (.+)$/\2/p') && [[ -n "$dr" ]] ||
        fail "Cannot read the designated requirement for $1."
    printf '%s\n' "$dr"
}

is_adhoc() {
    [[ "$2" == cdhash\ * ]] || grep -qx 'Signature=adhoc' <<< "$1"
}

signature=$(codesign -dvv "$dist_app" 2>&1)
new_dr=$(designated_requirement "$dist_app")
if is_adhoc "$signature" "$new_dr" && [[ "$allow_adhoc" == false ]]; then
    fail "The built app is ad-hoc signed ($new_dr). Pass --allow-adhoc to install it."
fi

mkdir -p "$parent" || fail "Cannot create installation directory: $parent"
parent=$(realpath "$parent")
target="$parent/$name"
[[ -w "$parent" ]] || fail "Installation directory is not writable: $parent"
[[ "$parent" != / && "$parent/" != *.app/* && ! -L "$target" && ! "$target" -ef "$dist_app" ]] ||
    fail "Unsafe installation destination: $target"
if [[ -e "$target" ]]; then target=$(realpath "$target"); fi
lock="$parent/.${name}.install.lock"
shlock -p "$$" -f "$lock" || fail "Another install is using $target, or the directory is not writable."
target_lock=$lock
if [[ -e "$target" || -L "$target" ]]; then
    [[ ! -L "$target" && "$(plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist" 2>/dev/null)" == "$bundle_id" ]] ||
        fail "Refusing to replace an unrelated bundle or file: $target"
    if old_signature=$(codesign -dvv "$target" 2>&1); then
        old_dr=$(designated_requirement "$target")
        if is_adhoc "$old_signature" "$old_dr"; then
            if ! is_adhoc "$signature" "$new_dr"; then
                echo "Moving from ad-hoc to stable signing. Reauthorize L1/L2 once after opening MikoPet."
                echo "If a grant is stuck, reset it once: tccutil reset Accessibility $bundle_id or tccutil reset ListenEvent $bundle_id"
            fi
        elif [[ "$old_dr" != "$new_dr" && "$allow_identity_change" == false ]]; then
            fail "Signing identity changed. Installed: $old_dr. New: $new_dr. Use --allow-identity-change to replace it."
        fi
    fi
fi

stage=$(mktemp -d "$parent/.MikoPet.install.XXXXXX")
ditto "$dist_app" "$stage/new.app"
codesign --verify --deep --strict "$stage/new.app"
[[ "$(designated_requirement "$stage/new.app")" == "$new_dr" ]] || fail "Signing identity changed during staging."

# ps command and comm both use argv[0], which a launcher can override.
# An unlinked dist executable still has its original exec path in KERN_PROCARGS2.
helper="$stage/install-helper"
clang -Wall -Werror -x c -o "$helper" - <<'C'
#include <fcntl.h>
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
int main(int argc, char **argv) {
    if (argc == 4 && strcmp(argv[1], "swap") == 0) {
        if (renameatx_np(AT_FDCWD, argv[2], AT_FDCWD, argv[3], RENAME_SWAP) == 0) return 0;
        perror("renameatx_np(RENAME_SWAP)");
        return 1;
    }
    if (argc != 3 || strcmp(argv[1], "path") != 0) return 1;
    int pid = atoi(argv[2]);
    char path[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(pid, path, sizeof(path)) > 0) return puts(path) < 0;
    int mib[] = {CTL_KERN, KERN_PROCARGS2, pid};
    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) != 0) return 1;
    char *args = malloc(size);
    if (!args || sysctl(mib, 3, args, &size, NULL, 0) != 0 || size <= sizeof(int)) return 1;
    char *exec_path = args + sizeof(int);
    if (*exec_path != '/' || !memchr(exec_path, 0, size - sizeof(int))) return 1;
    return puts(exec_path) < 0;
}
C

process_path() {
    local executable
    executable=$("$helper" path "$1") || return 1
    [[ "$executable" == */Contents/MacOS/MikoPet ]] || return 1
    realpath -q "$executable" || printf '%s\n' "$executable"
}

pet_pids() {
    ps -ax -o pid=,ucomm= | awk '$2 == "MikoPet" {print $1}'
}

stop_process() {
    local pid=$1 expected=$2 i signal limit
    for signal in TERM KILL; do
        [[ "$(process_path "$pid")" == "$expected" ]] || return 0
        echo "Sending SIG$signal to $pid ($expected)"
        if ! kill "-$signal" "$pid" && [[ "$(process_path "$pid")" == "$expected" ]]; then
            fail "Cannot signal PID $pid; installation stopped."
        fi
        limit=50
        if [[ "$signal" == KILL ]]; then limit=10; fi
        for ((i=0; i<limit; i++)); do
            kill -0 "$pid" 2>/dev/null || return 0
            sleep 0.1
        done
    done
    [[ "$(process_path "$pid")" != "$expected" ]] || fail "PID $pid is still running; installation stopped."
}

target_exe="$target/Contents/MacOS/MikoPet"
dist_exe="$dist_app/Contents/MacOS/MikoPet"
pids=$(pet_pids)
for pid in $pids; do
    path=$(process_path "$pid") || continue
    if [[ "$path" == "$target_exe" || ( "$path" == "$dist_exe" && "$launch" == true ) ]]; then
        stop_process "$pid" "$path"
    elif [[ "$path" != "$dist_exe" ]]; then
        echo "Leaving other MikoPet instance running: PID $pid ($path)"
    fi
done

if [[ -d "$target" ]]; then
    "$helper" swap "$stage/new.app" "$target" || fail "Could not atomically update $target."
else
    mv "$stage/new.app" "$target" || fail "Could not install the staged bundle at $target."
fi
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$target" >/dev/null 2>&1 || true
echo "Installed: $target"
echo "Designated requirement: $new_dr"
if [[ "$launch" == true ]]; then
    open "$target" || fail "Installed, but could not open $target."
    for ((i=0; i<30; i++)); do
        pids=$(pet_pids)
        for pid in $pids; do
            if [[ "$(process_path "$pid")" == "$target_exe" ]]; then
                echo "Running: PID $pid ($target_exe)"
                exit 0
            fi
        done
        sleep 0.1
    done
    fail "Installed, but no process started from $target_exe within 3 seconds."
fi
