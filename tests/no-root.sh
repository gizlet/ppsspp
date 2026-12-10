#!/bin/sh
# Starts a built package as a Gizlet OS that runs each app as its own user
# does: as a user other than root, with the manifest's rootfs mounted
# read-only, nodev and nosuid at $GIZLET_ROOTFS. In that mount a probe is
# bound over PPSSPP's start script. It checks what PPSSPP would see in the
# namespaces (the runtime as the root, its save folder, the user's folders
# read-only, a card mounted after the start, no capabilities), then waits to
# be stopped. Linux only: it needs unprivileged user namespaces and uses sudo
# for the mounts.
#
#   tests/no-root.sh GZL
set -eu

[ $# -eq 1 ] || { echo "usage: $0 GZL" >&2; exit 2; }
if [ "$(id -u)" -eq 0 ]; then
    echo "$0: run as a user other than root; it uses sudo for the mounts." >&2
    exit 2
fi
gzl=$(readlink -f -- "$1")
work=$(mktemp -d)
app=$work/app
rootfs=$work/rootfs
start=$rootfs/usr/share/gizlet-ppsspp/start
save=$work/save
games=$work/games
card=/media/gizlet-no-root-test.$$
log=$work/launch.log
launch_pid=

cleanup() {
    status=$?
    if [ -n "$launch_pid" ]; then
        pkill -KILL -P "$launch_pid" 2>/dev/null || :
        kill -KILL "$launch_pid" 2>/dev/null || :
    fi
    sudo umount "$card" 2>/dev/null || :
    sudo rmdir "$card" 2>/dev/null || :
    sudo umount "$start" 2>/dev/null || :
    sudo umount "$rootfs" 2>/dev/null || :
    rm -rf --one-file-system "$work"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 1' INT TERM

fail() {
    echo "FAIL: $*" >&2
    if [ -s "$log" ]; then
        echo '--- launch output ---' >&2
        cat "$log" >&2
    fi
    if [ -s "$save/probe.log" ]; then
        echo '--- probe ---' >&2
        cat "$save/probe.log" >&2
    fi
    exit 1
}

mkdir "$app" "$rootfs" "$games" "$work/bin" "$work/tmp"
mkdir -m 0700 "$save"
touch "$games/marker"
python3 -I -m zipfile -e "$gzl" "$app"
chmod 0755 "$app/bin/"*
runtime=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1])).get("rootfs", ""))' "$app/manifest.json")
[ "$runtime" = runtime.sqfs ] || fail "manifest.json names rootfs '$runtime', not runtime.sqfs"

# Gizlet OS mounts the rootfs as root before it drops privileges.
sudo mount -t squashfs -o loop,ro,nodev,nosuid "$app/$runtime" "$rootfs"
cat > "$work/probe" <<'EOF'
#!/bin/sh
# Stands in for PPSSPP's start script in tests/no-root.sh.
log=/save/probe.log
: > "$log"
check() {
    name=$1
    shift
    if "$@" >/dev/null 2>&1; then
        echo "ok: $name" >> "$log"
    else
        echo "FAIL: $name" >> "$log"
    fi
}
# read_only TARGET: whether the topmost mount at TARGET is read-only.
read_only() {
    found=
    while read -r _ _ _ _ target options _; do
        [ "$target" != "$1" ] || found=${options%%,*}
    done < /proc/self/mountinfo
    [ "$found" = ro ]
}
libraries() {
    ldd /usr/lib/ppsspp/PPSSPPSDL > /tmp/ldd.txt && ! grep -q 'not found' /tmp/ldd.txt
}
games() {
    [ -f /run/games/marker ] && read_only /run/games
}
resolver() {
    [ ! -f /save/resolver ] || cmp -s /save/resolver /etc/resolv.conf
}

check 'PID 1 of its own PID namespace' [ "$$" -eq 1 ]
check 'no capabilities' grep -Eq '^CapEff:[[:space:]]+0+$' /proc/self/status
check 'no new privileges' grep -Eq '^NoNewPrivs:[[:space:]]+1$' /proc/self/status
check 'the runtime is the root' [ -x /usr/lib/ppsspp/PPSSPPSDL ]
check "PPSSPP's libraries resolve" libraries
check 'the root is read-only' read_only /
check '/sys is read-only' read_only /sys
check '/home is read-only' read_only /home
check '/media is read-only' read_only /media
check 'the games folder is at /run/games, read-only' games
check '/dev/null works' sh -c 'echo > /dev/null'
check '/tmp is writable' touch /tmp/probe
check "the host's resolver is there" resolver
check 'HOME is the save folder' [ "$HOME" = /save ]
check 'the memory stick is in the save folder' [ "$XDG_CONFIG_HOME" = /save/config ]
check 'SDL uses KMS/DRM and ALSA' [ "$SDL_VIDEODRIVER/$SDL_AUDIODRIVER" = kmsdrm/alsa ]
check 'the game browser opens /run/games' [ "$GIZLET_PPSSPP_BROWSE" = /run/games/ ]
check 'the language is English' [ "$GIZLET_PPSSPP_LANGUAGE" = en_US ]
check 'the resolved controls are there' grep -qx GIZLET_INPUT_VERSION=1 "$GIZLET_PPSSPP_INPUT"
check 'the save folder is writable' touch /save/written
touch /save/ready

if [ -f /save/card ]; then
    card=$(cat /save/card)
    tries=0
    while [ ! -e "$card/marker" ] && [ "$tries" -lt 300 ]; do
        sleep 0.1
        tries=$((tries + 1))
    done
    check 'a card mounted after the start appears' [ -e "$card/marker" ]
fi
if [ "$(cat /save/mode 2>/dev/null)" = ignore-term ]; then
    trap '' TERM
else
    trap 'touch /save/terminated; exit 0' TERM
fi
touch /save/checked
while :; do
    sleep 1 &
    wait $!
done
EOF
chmod 0755 "$work/probe"
sudo mount --bind "$work/probe" "$start"

# A stand-in for `gizlet input resolve --sh`, on PATH when Gizlet OS's is not
# installed.
cat > "$work/bin/gizlet" <<'EOF'
#!/bin/sh
[ "$*" = 'input resolve --sh' ] || exit 2
printf '%s\n' GIZLET_INPUT_VERSION=1 GIZLET_SWAP_AB_RESOLVED=0 GIZLET_DEADZONE_LEFT=0.2 \
    GIZLET_DEADZONE_RIGHT=0.18 GIZLET_GAMEPAD_SELECT=back GIZLET_KEYBOARD_SELECT=KeyO
EOF
chmod 0755 "$work/bin/gizlet"

launch() {
    GIZLET_ROOTFS=$rootfs GIZLET_SAVE_DIR=$save GIZLET_LANG=en TMPDIR=$work/tmp PATH=$work/bin:$PATH \
        "$app/bin/launch" --games "$games" > "$log" 2>&1 &
    launch_pid=$!
}
# wait_for FILE: until the probe makes FILE.
wait_for() {
    tries=0
    while [ ! -e "$1" ]; do
        kill -0 "$launch_pid" 2>/dev/null || fail "launch exited before the probe made ${1##*/}"
        [ "$tries" -lt 600 ] || fail "the probe did not make ${1##*/} within a minute"
        sleep 0.1
        tries=$((tries + 1))
    done
}
# stop: sends SIGTERM to launch as Gizlet OS does and waits for it. The probe
# is the child of unshare, launch's child.
stop() {
    probe_pid=$(pgrep -P "$(pgrep -P "$launch_pid")") || fail 'the probe does not run'
    kill -TERM "$launch_pid"
    status=0
    wait "$launch_pid" || status=$?
    launch_pid=
    [ "$status" -eq 143 ] || fail "launch exited with $status after SIGTERM, not 143"
    ! kill -0 "$probe_pid" 2>/dev/null || fail 'the probe still runs after launch exited'
    rmdir "$work/tmp" 2>/dev/null || fail "launch left files in TMPDIR"
    mkdir "$work/tmp"
}

# Neither root nor GIZLET_ROOTFS.
if "$app/bin/launch" > "$log" 2>&1; then
    fail 'launch started without root or GIZLET_ROOTFS'
fi
grep -q 'has to be started by Gizlet OS' "$log" || fail 'launch did not say why it cannot start'

# Started, checked, a card inserted, then stopped.
echo "$card" > "$save/card"
[ ! -r /etc/resolv.conf ] || cp -L /etc/resolv.conf "$save/resolver"
sudo mkdir -p "$card"
launch
wait_for "$save/ready"
sudo mount -t tmpfs -o size=1m,mode=0755 tmpfs "$card"
sudo touch "$card/marker"
wait_for "$save/checked"
stop
[ -e "$save/terminated" ] || fail 'PPSSPP did not get SIGTERM'
! grep -q '^FAIL' "$save/probe.log" || fail 'the probe found problems'
[ "$(stat -c %u "$save/written")" = "$(id -u)" ] || fail "files PPSSPP writes in its save folder are not its user's"
cat "$save/probe.log"

# PPSSPP ignores SIGTERM: it is killed three seconds later.
rm -f "$save/card" "$save/ready" "$save/checked" "$save/terminated"
echo ignore-term > "$save/mode"
launch
wait_for "$save/checked"
started=$(date +%s)
stop
elapsed=$(($(date +%s) - started))
if [ "$elapsed" -lt 2 ] || [ "$elapsed" -gt 10 ]; then
    fail "stopping took ${elapsed}s, not about 3s"
fi
[ ! -e "$save/terminated" ] || fail 'the probe should have ignored SIGTERM'
! grep -q '^FAIL' "$save/probe.log" || fail 'the probe found problems'

echo 'tests/no-root.sh: all checks passed'
