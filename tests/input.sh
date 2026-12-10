#!/bin/sh
# Tests for Gizlet device-input resolution (`app/resolve-input`) and PPSSPP
# configuration generation (`config/apply-input` and `config/set-ini`).
#
# Usage:
#   ./tests/input.sh                          # full host suite (repo checkout)
#   /bin/sh /tmp/input.sh --runtime SHARE_DIR # runtime chroot suite (dash + mawk)
set -eu

mode=host
if [ "${1:-}" = "--runtime" ]; then
    mode=runtime
    share=$2
else
    project=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
    share=$project/config
fi

tmp=$(mktemp -d)
cleanup() { rm -rf "$tmp"; }
trap cleanup EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

ini_get() {
    # ini_get FILE SECTION KEY -> prints trimmed value of first match in SECTION
    LC_ALL=C SECTION="$2" KEY="$3" awk '
        function trim(s) {
            sub(/^[ \t]+/, "", s)
            sub(/[ \t]+$/, "", s)
            return s
        }
        { sub(/\r$/, "") }
        /^\[/ {
            rb = index($0, "]")
            sec = (rb > 2) ? substr($0, 2, rb - 2) : ""
            inside = (sec == ENVIRON["SECTION"])
            next
        }
        inside {
            eq = index($0, "=")
            if (eq > 1 && trim(substr($0, 1, eq - 1)) == ENVIRON["KEY"]) {
                print trim(substr($0, eq + 1))
                exit
            }
        }
    ' "$1"
}

section_count() {
    LC_ALL=C SECTION="$2" awk '
        { sub(/\r$/, "") }
        /^\[/ {
            rb = index($0, "]")
            if (rb > 2 && substr($0, 2, rb - 2) == ENVIRON["SECTION"]) n++
        }
        END { print n + 0 }
    ' "$1"
}

assert_eq() {
    label=$1 got=$2 want=$3
    if [ "$got" != "$want" ]; then
        fail "$label: got '$got', want '$want'"
    fi
}

write_default_resolved() {
    cat <<'EOF' > "$1"
GIZLET_INPUT_VERSION=1
GIZLET_INPUT_FROM_FILE=0
GIZLET_SWAP_AB_RESOLVED=0
GIZLET_GAMEPAD_UP=dpad_up
GIZLET_GAMEPAD_DOWN=dpad_down
GIZLET_GAMEPAD_LEFT=dpad_left
GIZLET_GAMEPAD_RIGHT=dpad_right
GIZLET_GAMEPAD_A=east
GIZLET_GAMEPAD_B=south
GIZLET_GAMEPAD_X=north
GIZLET_GAMEPAD_Y=west
GIZLET_GAMEPAD_L1=left_shoulder
GIZLET_GAMEPAD_R1=right_shoulder
GIZLET_GAMEPAD_L2=left_trigger
GIZLET_GAMEPAD_R2=right_trigger
GIZLET_GAMEPAD_SELECT=back
GIZLET_GAMEPAD_START=start
GIZLET_GAMEPAD_L3=left_stick
GIZLET_GAMEPAD_R3=right_stick
GIZLET_KEYBOARD_UP=ArrowUp,KeyW
GIZLET_KEYBOARD_DOWN=ArrowDown,KeyS
GIZLET_KEYBOARD_LEFT=ArrowLeft,KeyA
GIZLET_KEYBOARD_RIGHT=ArrowRight,KeyD
GIZLET_KEYBOARD_A=Space,Enter,KeyK
GIZLET_KEYBOARD_B=Backspace,KeyJ
GIZLET_KEYBOARD_X=KeyI
GIZLET_KEYBOARD_Y=KeyU
GIZLET_KEYBOARD_L1=KeyQ
GIZLET_KEYBOARD_R1=KeyE
GIZLET_KEYBOARD_L2=KeyZ
GIZLET_KEYBOARD_R2=KeyC
GIZLET_KEYBOARD_SELECT=KeyO
GIZLET_KEYBOARD_START=KeyP
GIZLET_KEYBOARD_L3=
GIZLET_KEYBOARD_R3=
GIZLET_KEYBOARD_LEFT_STICK_UP=
GIZLET_KEYBOARD_LEFT_STICK_DOWN=
GIZLET_KEYBOARD_LEFT_STICK_LEFT=
GIZLET_KEYBOARD_LEFT_STICK_RIGHT=
GIZLET_KEYBOARD_RIGHT_STICK_UP=KeyR
GIZLET_KEYBOARD_RIGHT_STICK_DOWN=KeyF
GIZLET_KEYBOARD_RIGHT_STICK_LEFT=
GIZLET_KEYBOARD_RIGHT_STICK_RIGHT=
GIZLET_DEADZONE_LEFT=0.2
GIZLET_DEADZONE_RIGHT=0.18
EOF
}

write_swapped_resolved() {
    sed \
        -e 's/^GIZLET_SWAP_AB_RESOLVED=.*/GIZLET_SWAP_AB_RESOLVED=1/' \
        -e 's/^GIZLET_GAMEPAD_A=.*/GIZLET_GAMEPAD_A=south/' \
        -e 's/^GIZLET_GAMEPAD_B=.*/GIZLET_GAMEPAD_B=east/' \
        "$1" > "$2"
}

if [ "$mode" = host ]; then
    # 0a. Shell syntax check on all scripts.
    for script in \
        "$project/app/launch.sh" \
        "$project/app/session" \
        "$project/app/find-games" \
        "$project/app/resolve-input" \
        "$project/config/set-ini" \
        "$project/config/apply-input" \
        "$project/config/start" \
        "$project/scripts/ci.sh" \
        "$project/scripts/package.sh" \
        "$project/tests/smoke.sh" \
        "$project/tests/no-root.sh" \
        "$project/tests/input.sh"
    do
        sh -n "$script" || fail "syntax check failed: $script"
    done

    # 0b. Ensure no direct GIZLET_SWAP_AB reads (only GIZLET_SWAP_AB_RESOLVED).
    if grep -rnE 'GIZLET_SWAP_AB([^_]|$)' "$project/app" "$project/config"; then
        fail "found direct GIZLET_SWAP_AB reference in app/ or config/"
    fi

    # 0c. Mock `gizlet input resolve --sh` tests for app/resolve-input.
    write_default_resolved "$tmp/mock-default.sh"
    cat <<EOF > "$tmp/mock-gizlet-ok"
#!/bin/sh
if [ "\$*" != "input resolve --sh" ]; then
    echo "unexpected args: \$*" >&2
    exit 2
fi
cat "$tmp/mock-default.sh"
EOF
    chmod 0755 "$tmp/mock-gizlet-ok"

    "$project/app/resolve-input" "$tmp/mock-gizlet-ok" > "$tmp/resolved.sh"
    cmp -s "$tmp/mock-default.sh" "$tmp/resolved.sh" || fail "resolve-input output mismatch"

    cat <<'EOF' > "$tmp/mock-gizlet-old"
#!/bin/sh
echo "error: unrecognized subcommand 'input'" >&2
exit 2
EOF
    chmod 0755 "$tmp/mock-gizlet-old"
    if "$project/app/resolve-input" "$tmp/mock-gizlet-old" > "$tmp/bad.out"; then
        fail "resolve-input should fail on older gizlet binary"
    fi

    cat <<'EOF' > "$tmp/mock-gizlet-garbage"
#!/bin/sh
echo "not valid output"
EOF
    chmod 0755 "$tmp/mock-gizlet-garbage"
    if "$project/app/resolve-input" "$tmp/mock-gizlet-garbage" > "$tmp/bad.out"; then
        fail "resolve-input should reject unexpected output"
    fi

    if "$project/app/resolve-input" "$tmp/does-not-exist" > "$tmp/bad.out"; then
        fail "resolve-input should fail when binary is missing"
    fi

    # Verify PATH fallback when /usr/bin/gizlet is not installed on test host.
    if [ ! -x /usr/bin/gizlet ]; then
        mkdir -p "$tmp/mock-bin"
        cp "$tmp/mock-gizlet-ok" "$tmp/mock-bin/gizlet"
        PATH="$tmp/mock-bin:$PATH" "$project/app/resolve-input" > "$tmp/resolved-path.sh"
        cmp -s "$tmp/mock-default.sh" "$tmp/resolved-path.sh" || fail "resolve-input PATH lookup failed"
    fi

    # End-to-end pipe: mock swapped `gizlet input resolve --sh` -> resolve-input -> apply-input.
    write_swapped_resolved "$tmp/mock-default.sh" "$tmp/mock-swapped.sh"
    cat <<EOF > "$tmp/mock-gizlet-swap"
#!/bin/sh
[ "\$*" = "input resolve --sh" ] || exit 2
cat "$tmp/mock-swapped.sh"
EOF
    chmod 0755 "$tmp/mock-gizlet-swap"
    "$project/app/resolve-input" "$tmp/mock-gizlet-swap" > "$tmp/e2e.sh"
    cp "$share/ppsspp.ini" "$tmp/e2e-ppsspp.ini"
    "$share/apply-input" "$tmp/e2e-ppsspp.ini" "$tmp/e2e-controls.ini" "$tmp/e2e.sh"
    assert_eq "e2e swap ButtonPreference" "$(ini_get "$tmp/e2e-ppsspp.ini" SystemParam ButtonPreference)" "1"
    assert_eq "e2e swap Cross" "$(ini_get "$tmp/e2e-controls.ini" ControlMapping Cross)" "10-189,1-62,1-66,1-39"
    assert_eq "e2e swap Circle" "$(ini_get "$tmp/e2e-controls.ini" ControlMapping Circle)" "10-190,1-67,1-38"
fi

# 1. Default mapping (SWAP_AB_RESOLVED=0).
write_default_resolved "$tmp/default.sh"
cp "$share/ppsspp.ini" "$tmp/ppsspp.ini"
"$share/apply-input" "$tmp/ppsspp.ini" "$tmp/controls.ini" "$tmp/default.sh"

assert_eq "default ButtonPreference" "$(ini_get "$tmp/ppsspp.ini" SystemParam ButtonPreference)" "0"
assert_eq "default AnalogDeadzone" "$(ini_get "$tmp/ppsspp.ini" Control AnalogDeadzone)" "0.2"
assert_eq "default Graphics preserved" "$(ini_get "$tmp/ppsspp.ini" Graphics InternalResolution)" "1"
assert_eq "default Up" "$(ini_get "$tmp/controls.ini" ControlMapping Up)" "10-19,1-19,1-51"
assert_eq "default Down" "$(ini_get "$tmp/controls.ini" ControlMapping Down)" "10-20,1-20,1-47"
assert_eq "default Left" "$(ini_get "$tmp/controls.ini" ControlMapping Left)" "10-21,1-21,1-29"
assert_eq "default Right" "$(ini_get "$tmp/controls.ini" ControlMapping Right)" "10-22,1-22,1-32"
assert_eq "default Circle" "$(ini_get "$tmp/controls.ini" ControlMapping Circle)" "10-190,1-62,1-66,1-39"
assert_eq "default Cross" "$(ini_get "$tmp/controls.ini" ControlMapping Cross)" "10-189,1-67,1-38"
assert_eq "default Square" "$(ini_get "$tmp/controls.ini" ControlMapping Square)" "10-191,1-49"
assert_eq "default Triangle" "$(ini_get "$tmp/controls.ini" ControlMapping Triangle)" "10-188,1-37"
assert_eq "default Start" "$(ini_get "$tmp/controls.ini" ControlMapping Start)" "10-197,1-44"
assert_eq "default Select" "$(ini_get "$tmp/controls.ini" ControlMapping Select)" "10-196,1-43"
assert_eq "default L" "$(ini_get "$tmp/controls.ini" ControlMapping L)" "10-193,1-45"
assert_eq "default R" "$(ini_get "$tmp/controls.ini" ControlMapping R)" "10-192,1-33"
assert_eq "default An.Up" "$(ini_get "$tmp/controls.ini" ControlMapping An.Up)" "10-4003"
assert_eq "default An.Down" "$(ini_get "$tmp/controls.ini" ControlMapping An.Down)" "10-4002"
assert_eq "default An.Left" "$(ini_get "$tmp/controls.ini" ControlMapping An.Left)" "10-4001"
assert_eq "default An.Right" "$(ini_get "$tmp/controls.ini" ControlMapping An.Right)" "10-4000"
assert_eq "default RightAn.Up" "$(ini_get "$tmp/controls.ini" ControlMapping RightAn.Up)" "10-4007,1-46"
assert_eq "default RightAn.Down" "$(ini_get "$tmp/controls.ini" ControlMapping RightAn.Down)" "10-4006,1-34"
assert_eq "default RightAn.Left" "$(ini_get "$tmp/controls.ini" ControlMapping RightAn.Left)" "10-4005"
assert_eq "default RightAn.Right" "$(ini_get "$tmp/controls.ini" ControlMapping RightAn.Right)" "10-4004"
assert_eq "default Pause" "$(ini_get "$tmp/controls.ini" ControlMapping Pause)" "10-4008,1-54,1-111"
assert_eq "default Fast-forward" "$(ini_get "$tmp/controls.ini" ControlMapping Fast-forward)" "10-4010,1-31"

# 2. Swapped A/B (SWAP_AB_RESOLVED=1) and toggling back to default (0).
write_swapped_resolved "$tmp/default.sh" "$tmp/swapped.sh"
"$share/apply-input" "$tmp/ppsspp.ini" "$tmp/controls.ini" "$tmp/swapped.sh"

assert_eq "swapped ButtonPreference" "$(ini_get "$tmp/ppsspp.ini" SystemParam ButtonPreference)" "1"
assert_eq "swapped Circle" "$(ini_get "$tmp/controls.ini" ControlMapping Circle)" "10-190,1-67,1-38"
assert_eq "swapped Cross" "$(ini_get "$tmp/controls.ini" ControlMapping Cross)" "10-189,1-62,1-66,1-39"
assert_eq "swapped single ControlMapping" "$(section_count "$tmp/controls.ini" ControlMapping)" "1"

"$share/apply-input" "$tmp/ppsspp.ini" "$tmp/controls.ini" "$tmp/default.sh"
assert_eq "restored ButtonPreference" "$(ini_get "$tmp/ppsspp.ini" SystemParam ButtonPreference)" "0"
assert_eq "restored Circle" "$(ini_get "$tmp/controls.ini" ControlMapping Circle)" "10-190,1-62,1-66,1-39"
assert_eq "restored Cross" "$(ini_get "$tmp/controls.ini" ControlMapping Cross)" "10-189,1-67,1-38"

# 3. Custom remapping: multi-bindings, dedup, unbinding, unknown token, Escape conflict, deadzone.
cat <<'EOF' > "$tmp/custom.sh"
GIZLET_INPUT_VERSION=1
GIZLET_INPUT_FROM_FILE=1
GIZLET_SWAP_AB_RESOLVED=0
GIZLET_GAMEPAD_UP=dpad_up
GIZLET_GAMEPAD_DOWN=dpad_down
GIZLET_GAMEPAD_LEFT=dpad_left
GIZLET_GAMEPAD_RIGHT=dpad_right
GIZLET_GAMEPAD_A=north,left_stick
GIZLET_GAMEPAD_B=west,west
GIZLET_GAMEPAD_X=east
GIZLET_GAMEPAD_Y=south
GIZLET_GAMEPAD_L1=
GIZLET_GAMEPAD_R1=right_stick,future_button
GIZLET_GAMEPAD_L2=guide
GIZLET_GAMEPAD_R2=right_trigger,left_trigger
GIZLET_GAMEPAD_SELECT=back
GIZLET_GAMEPAD_START=start
GIZLET_GAMEPAD_L3=left_stick
GIZLET_GAMEPAD_R3=right_stick
GIZLET_KEYBOARD_UP=ArrowUp
GIZLET_KEYBOARD_DOWN=ArrowDown
GIZLET_KEYBOARD_LEFT=ArrowLeft
GIZLET_KEYBOARD_RIGHT=ArrowRight
GIZLET_KEYBOARD_A=F1,ShiftLeft
GIZLET_KEYBOARD_B=Escape,ControlRight
GIZLET_KEYBOARD_X=Digit0
GIZLET_KEYBOARD_Y=Minus
GIZLET_KEYBOARD_L1=
GIZLET_KEYBOARD_R1=Backquote
GIZLET_KEYBOARD_L2=Tab
GIZLET_KEYBOARD_R2=
GIZLET_KEYBOARD_SELECT=BracketLeft
GIZLET_KEYBOARD_START=BracketRight
GIZLET_KEYBOARD_L3=
GIZLET_KEYBOARD_R3=
GIZLET_KEYBOARD_LEFT_STICK_UP=KeyT
GIZLET_KEYBOARD_LEFT_STICK_DOWN=KeyG
GIZLET_KEYBOARD_LEFT_STICK_LEFT=KeyF
GIZLET_KEYBOARD_LEFT_STICK_RIGHT=KeyH
GIZLET_KEYBOARD_RIGHT_STICK_UP=
GIZLET_KEYBOARD_RIGHT_STICK_DOWN=
GIZLET_KEYBOARD_RIGHT_STICK_LEFT=MetaLeft
GIZLET_KEYBOARD_RIGHT_STICK_RIGHT=MetaRight
GIZLET_DEADZONE_LEFT=0.35
GIZLET_DEADZONE_RIGHT=0.18
EOF
"$share/apply-input" "$tmp/custom.ini" "$tmp/custom-controls.ini" "$tmp/custom.sh"

assert_eq "custom ButtonPreference" "$(ini_get "$tmp/custom.ini" SystemParam ButtonPreference)" "0"
assert_eq "custom AnalogDeadzone" "$(ini_get "$tmp/custom.ini" Control AnalogDeadzone)" "0.35"
assert_eq "custom Circle" "$(ini_get "$tmp/custom-controls.ini" ControlMapping Circle)" "10-188,10-106,1-131,1-59"
assert_eq "custom Cross dedup+Escape" "$(ini_get "$tmp/custom-controls.ini" ControlMapping Cross)" "10-191,1-111,1-114"
assert_eq "custom L unbound" "$(ini_get "$tmp/custom-controls.ini" ControlMapping L)" ""
assert_eq "custom R unknown skipped" "$(ini_get "$tmp/custom-controls.ini" ControlMapping R)" "10-107,1-68"
assert_eq "custom Pause no Escape conflict" "$(ini_get "$tmp/custom-controls.ini" ControlMapping Pause)" "10-4,1-61"
assert_eq "custom Fast-forward multi-trigger" "$(ini_get "$tmp/custom-controls.ini" ControlMapping Fast-forward)" "10-4010,10-4008"
assert_eq "custom An.Up with kb" "$(ini_get "$tmp/custom-controls.ini" ControlMapping An.Up)" "10-4003,1-48"
assert_eq "custom RightAn.Left with MetaLeft" "$(ini_get "$tmp/custom-controls.ini" ControlMapping RightAn.Left)" "10-4005,1-117"
assert_eq "custom RightAn.Right with MetaRight" "$(ini_get "$tmp/custom-controls.ini" ControlMapping RightAn.Right)" "10-4004,1-118"

# 4. Custom swapped multi-binding (SWAP_AB_RESOLVED=1).
sed \
    -e 's/^GIZLET_GAMEPAD_A=.*/GIZLET_GAMEPAD_A=south,left_stick/' \
    -e 's/^GIZLET_GAMEPAD_B=.*/GIZLET_GAMEPAD_B=east,right_stick/' \
    "$tmp/swapped.sh" > "$tmp/swapped-multi.sh"
"$share/apply-input" "$tmp/swapped-multi.ini" "$tmp/swapped-multi-controls.ini" "$tmp/swapped-multi.sh"

assert_eq "swapped-multi ButtonPreference" "$(ini_get "$tmp/swapped-multi.ini" SystemParam ButtonPreference)" "1"
assert_eq "swapped-multi Cross" "$(ini_get "$tmp/swapped-multi-controls.ini" ControlMapping Cross)" "10-189,10-106,1-62,1-66,1-39"
assert_eq "swapped-multi Circle" "$(ini_get "$tmp/swapped-multi-controls.ini" ControlMapping Circle)" "10-190,10-107,1-67,1-38"

# 5. Existing PPSSPP-saved INI files with UTF-8 BOM, CRLF, user keys, and stock Rewind=1-67.
printf '\357\273\277[General]\r\nLanguage = en_US\r\n[SystemParam]\r\nButtonPreference = 1\r\n[Control]\r\nAnalogDeadzone = 0.15\r\n' \
    > "$tmp/bom-ppsspp.ini"
printf '\357\273\277[ControlMapping]\r\nUp = 1-19\r\nRewind = 1-67\r\nSave State = 10-106\r\nLoad State = 10-107\r\n\r\n[ExtraSection]\r\nKeep = Yes\r\n' \
    > "$tmp/bom-controls.ini"

"$share/set-ini" "$tmp/bom-ppsspp.ini" General Language zh_CN
"$share/apply-input" "$tmp/bom-ppsspp.ini" "$tmp/bom-controls.ini" "$tmp/default.sh"

assert_eq "BOM General count" "$(section_count "$tmp/bom-ppsspp.ini" General)" "1"
assert_eq "BOM General Language" "$(ini_get "$tmp/bom-ppsspp.ini" General Language)" "zh_CN"
assert_eq "BOM ButtonPreference" "$(ini_get "$tmp/bom-ppsspp.ini" SystemParam ButtonPreference)" "0"
assert_eq "BOM AnalogDeadzone" "$(ini_get "$tmp/bom-ppsspp.ini" Control AnalogDeadzone)" "0.2"
assert_eq "BOM ControlMapping count" "$(section_count "$tmp/bom-controls.ini" ControlMapping)" "1"
assert_eq "BOM stock Rewind cleared" "$(ini_get "$tmp/bom-controls.ini" ControlMapping Rewind)" ""
assert_eq "BOM Save State preserved" "$(ini_get "$tmp/bom-controls.ini" ControlMapping "Save State")" "10-106"
assert_eq "BOM Load State preserved" "$(ini_get "$tmp/bom-controls.ini" ControlMapping "Load State")" "10-107"
assert_eq "BOM ExtraSection preserved" "$(ini_get "$tmp/bom-controls.ini" ExtraSection Keep)" "Yes"
assert_eq "BOM Circle updated" "$(ini_get "$tmp/bom-controls.ini" ControlMapping Circle)" "10-190,1-62,1-66,1-39"

# Custom Rewind binding must NOT be cleared.
printf '[ControlMapping]\nRewind = 10-106\n' > "$tmp/custom-rewind.ini"
"$share/apply-input" "$tmp/bom-ppsspp.ini" "$tmp/custom-rewind.ini" "$tmp/default.sh"
assert_eq "custom Rewind preserved" "$(ini_get "$tmp/custom-rewind.ini" ControlMapping Rewind)" "10-106"

# 6. Missing / empty INPUT_FILE fallback to Gizlet defaults.
"$share/apply-input" "$tmp/fallback.ini" "$tmp/fallback-controls.ini"
assert_eq "fallback omitted ButtonPreference" "$(ini_get "$tmp/fallback.ini" SystemParam ButtonPreference)" "0"
assert_eq "fallback omitted AnalogDeadzone" "$(ini_get "$tmp/fallback.ini" Control AnalogDeadzone)" "0.2"
assert_eq "fallback omitted Circle" "$(ini_get "$tmp/fallback-controls.ini" ControlMapping Circle)" "10-190,1-62,1-66,1-39"
assert_eq "fallback omitted L" "$(ini_get "$tmp/fallback-controls.ini" ControlMapping L)" "10-193,1-45"

"$share/apply-input" "$tmp/fallback2.ini" "$tmp/fallback2-controls.ini" "$tmp/nonexistent.sh"
assert_eq "fallback missing file Circle" "$(ini_get "$tmp/fallback2-controls.ini" ControlMapping Circle)" "10-190,1-62,1-66,1-39"

# 7. Deadzone validation bounds.
for case_pair in "1.5:0.2" "-0.1:0.2" "bogus:0.2" "0:0" "0.9:0.9" "0.18:0.18"; do
    dz_in=${case_pair%%:*}
    dz_want=${case_pair#*:}
    printf 'GIZLET_INPUT_VERSION=1\nGIZLET_DEADZONE_LEFT=%s\n' "$dz_in" > "$tmp/dz.sh"
    "$share/apply-input" "$tmp/dz.ini" "$tmp/dz-controls.ini" "$tmp/dz.sh"
    assert_eq "deadzone $dz_in" "$(ini_get "$tmp/dz.ini" Control AnalogDeadzone)" "$dz_want"
done

echo "input ($mode): all checks passed"
