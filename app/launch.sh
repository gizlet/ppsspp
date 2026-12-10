#!/bin/sh
# PPSSPP's Gizlet entry script, run by `gizlet run` through bin/launch. It
# starts PPSSPP from the package's read-only runtime in private mount and PID
# namespaces.
#
#   launch [--games DIR]
#
# PPSSPP's game browser opens in DIR, which Emulation Center passes; without
# it, in the TF2 card where it is mounted, else /home.
#
# A Gizlet OS that runs apps as root starts this as root: it mounts
# runtime.sqfs itself and runs PPSSPP as nobody. One that runs each app as its
# own user mounts runtime.sqfs (the manifest's rootfs) at $GIZLET_ROOTFS
# first: the namespaces are then made in a user namespace, and PPSSPP keeps
# the app's user and groups.
set -eu

app_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
if [ "$(id -u)" -eq 0 ]; then
    mode=root
    runtime=$app_dir/runtime.sqfs
    run_dir=/run
elif [ -n "${GIZLET_ROOTFS:-}" ]; then
    mode=user
    runtime=$GIZLET_ROOTFS
    run_dir=${TMPDIR:-/tmp}
    if [ ! -x "$runtime/usr/share/gizlet-ppsspp/start" ]; then
        echo "PPSSPP's runtime is not mounted at GIZLET_ROOTFS ($runtime)." >&2
        exit 1
    fi
else
    echo "PPSSPP has to be started by Gizlet OS, which runs it as root or mounts its runtime at GIZLET_ROOTFS: open it from the launcher or Emulation Center, or run 'gizlet run io.gizlet.ppsspp'." >&2
    exit 1
fi

games=
while [ $# -gt 0 ]; do
    case $1 in
        --games) games=${2:-}; [ $# -lt 2 ] || shift ;;
        --games=*) games=${1#--games=} ;;
    esac
    shift
done
if [ -z "$games" ] || [ ! -d "$games" ]; then
    games=$("$app_dir/bin/find-games")
fi
games=$(readlink -f -- "$games")
save=${GIZLET_SAVE_DIR:-/opt/gizlet/saves/io.gizlet.ppsspp}
mkdir -p "$save"

session_dir=$(mktemp -d "$run_dir/gizlet-ppsspp.XXXXXX")
trap 'rm -f -- "$session_dir/input.sh"; rmdir "$session_dir/root" "$session_dir" 2>/dev/null || true' EXIT
mkdir "$session_dir/root"
# Controls are resolved here, outside the namespaces, where `gizlet` runs as
# the user Gizlet OS started this as. Without them PPSSPP uses Gizlet's
# defaults.
"$app_dir/bin/resolve-input" > "$session_dir/input.sh" || rm -f "$session_dir/input.sh"

# Slave propagation lets a TF2 card inserted while PPSSPP runs appear in it.
# A user namespace receives the host's mounts that way too.
if [ "$mode" = user ]; then
    set -- --user --map-root-user
else
    set --
fi
unshare "$@" --mount --propagation slave --pid --fork --kill-child \
    /bin/sh "$app_dir/bin/session" "$mode" "$runtime" "$session_dir/root" "$save" "$games" "$session_dir/input.sh" &
session_pid=$!
# unshare --fork ignores SIGTERM and SIGINT while it waits, so a request to
# stop goes to the session it forked, which becomes PPSSPP. If that is still
# running three seconds later, it is killed, and unshare with it.
stop() {
    children=$(pgrep -P "$session_pid" 2>/dev/null || :)
    for child in $children; do
        kill -TERM "$child" 2>/dev/null || :
    done
    tries=0
    while kill -0 "$session_pid" 2>/dev/null && [ "$tries" -lt 30 ]; do
        sleep 0.1
        tries=$((tries + 1))
    done
    for child in $children; do
        kill -KILL "$child" 2>/dev/null || :
    done
    kill -KILL "$session_pid" 2>/dev/null || :
    wait "$session_pid" 2>/dev/null || :
    exit 143
}
trap stop TERM INT
wait "$session_pid"
