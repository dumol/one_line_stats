#!/bin/sh
#
# Checks that the Zig program prints the same line as the script.
#
# Usage: tests/compare.sh TEST
#
# As a normal user: environment, pipewire_pulse, wpctl, pulseaudio.
# As root, under "unshare --mount" because it hides system files: battery.
# In a virtual machine, with tests/vm.sh, because they load sound drivers: alsa, oss.

set -eu
cd "$(dirname "$0")/.."

PROGRAM="$PWD/zig-out/bin/one_line_stats"
SCRIPT="$PWD/one_line_stats.sh"
SHELLS="dash mksh"
TMP="$(mktemp -d)"
PIDS=""
CHECKS=0
FAILED=0

# Let the tests choose the sound system, whatever is in use here.
unset TMUX SWAYSOCK PULSE_SERVER PULSE_RUNTIME_PATH PIPEWIRE_REMOTE
export XDG_RUNTIME_DIR="$TMP/run" HOME="$TMP" LC_ALL=C.UTF-8
mkdir -m 700 "$XDG_RUNTIME_DIR"

clean_up() {
    for pid in $PIDS; do
        kill "$pid" 2>/dev/null || true
    done
    wait
    rm -rf "${TMP:?}"
}
trap clean_up EXIT
trap 'exit 1' INT TERM

start() {
    "$@" >"$TMP/$(basename "$1").log" 2>&1 &
    PIDS="$! $PIDS"
}

# Wait until a command works, and give up after about 10 seconds.
wait_for() {
    tries=0
    until "$@" >/dev/null 2>&1; do
        tries=$((tries + 1))
        if [ "$tries" -ge 100 ]; then
            echo "Gave up waiting for: $*"
            tail -n 20 "$TMP"/*.log
            exit 1
        fi
        sleep 0.1
    done
}

# Hide commands from the program and the script, but not from the tests.
RUN_PATH="$PATH"
hide() {
    RUN_PATH="$TMP/bin"
    mkdir "$RUN_PATH"
    for command in amixer awk cat cut dash date grep jq mksh pactl paste swaymsg wpctl; do
        case " $* " in
            *" $command "*) ;;
            *) if path="$(command -v "$command")"; then ln -s "$path" "$RUN_PATH/$command"; fi ;;
        esac
    done
}

program() {
    env PATH="$RUN_PATH" "$PROGRAM"
}

# Drop the load, which changes, and which counts the script's own processes.
without_load() {
    sed 's/💻 [0-9./ ]*•/💻 •/'
}

# Compare both lines, in the same minute.
compare() {
    for shell in $SHELLS; do
        CHECKS=$((CHECKS + 1))
        minute=""
        while [ "$minute" != "$(date +%M)" ]; do
            minute="$(date +%M)"
            zig="$(program | without_load)"
            sh="$(env PATH="$RUN_PATH" "$shell" "$SCRIPT" | without_load)"
        done
        [ "$zig" != "$sh" ] || continue
        FAILED=$((FAILED + 1))
        echo "FAILED: $1, with the script in $shell"
        echo "  program: $zig"
        echo "  script:  $sh"
    done
}

# Check that the program's line has the given part.
expect() {
    CHECKS=$((CHECKS + 1))
    line="$(program)"
    case "$line" in
        *"$2"*) return ;;
    esac
    FAILED=$((FAILED + 1))
    echo "FAILED: $1"
    echo "  program:  $line"
    echo "  expected: $2"
}

start_pipewire() {
    export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
    start dbus-daemon --session --nofork --address="$DBUS_SESSION_BUS_ADDRESS"
    wait_for test -S "$XDG_RUNTIME_DIR/bus"
    start pipewire
    wait_for pw-cli info 0
    start wireplumber
    pw-cli create-node adapter '{ "factory.name": "support.null-audio-sink",
        "node.name": "test", "media.class": "Audio/Sink", "object.linger": true,
        "audio.position": "FL,FR" }' >/dev/null
    wait_for wpctl_works
}

# wpctl succeeds even if there is no output yet.
wpctl_works() {
    wpctl get-volume @DEFAULT_AUDIO_SINK@ | grep '^Volume:'
}

compare_pipewire() {
    for volume in 0 0.05 0.29 0.57 1.0 1.3; do
        wpctl set-volume @DEFAULT_AUDIO_SINK@ "$volume"
        compare "$1 at $volume"
    done
    wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.4
    expect "$1 at 0.4" "• 🔊 40% •"
    wpctl set-mute @DEFAULT_AUDIO_SINK@ 1
    compare "$1, muted"
    expect "$1, muted" "• 🔇 40% •"
}

test_wpctl() {
    start_pipewire
    compare_pipewire "PipeWire through wpctl"
}

test_pipewire_pulse() {
    start_pipewire
    start pipewire-pulse
    wait_for pactl get-sink-volume @DEFAULT_SINK@
    compare_pipewire "PipeWire through pipewire-pulse"
    # Without wpctl, only the socket is left.
    hide wpctl
    expect "PipeWire's PulseAudio socket" "• 🔇 40% •"
}

test_pulseaudio() {
    start pulseaudio -n --daemonize=no --exit-idle-time=-1 \
        --load="module-null-sink sink_name=test" --load=module-native-protocol-unix
    wait_for pactl get-sink-volume @DEFAULT_SINK@
    hide wpctl
    for volume in 0 5 43 100 130; do
        pactl set-sink-volume @DEFAULT_SINK@ "$volume%"
        compare "PulseAudio at $volume%"
        expect "PulseAudio at $volume%" "• 🔊 $volume% •"
    done
    pactl set-sink-mute @DEFAULT_SINK@ 1
    compare "PulseAudio, muted"
    # PulseAudio once refused about 1 in 100 connections.
    runs=0
    while [ "$runs" -lt 1000 ]; do
        expect "PulseAudio, muted" "• 🔇 130% •"
        runs=$((runs + 1))
    done
}

# Without a sound system, make up a volume that both can read.
fake_volume() {
    hide wpctl
    printf '#!/bin/sh\necho "Volume: 0,07 [MUTED]"\n' >"$RUN_PATH/wpctl"
    chmod +x "$RUN_PATH/wpctl"
}

# The window and the time.
test_environment() {
    fake_volume
    compare "Neither Sway nor tmux"
    expect "Neither Sway nor tmux" "N/A • 💻"
    expect "A decimal comma" "• 🔇 7% •"
    for zone in UTC Europe/Bucharest America/St_Johns Asia/Kathmandu EST5EDT "<-02>2<-01>,M3.5.0/-1,M10.5.0/0"; do
        TZ="$zone" compare "Time zone $zone"
    done

    export WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman
    : >"$TMP/sway.conf"
    start sway --config "$TMP/sway.conf"
    wait_for sway_socket
    SWAYSOCK="$(sway_socket)"
    export SWAYSOCK
    wait_for swaymsg -t get_tree
    for name in 'plain' 'café • “日本” 🔊' 'back\\slash and tab	here'; do
        swaymsg "rename workspace to \"$name\"" >/dev/null
        compare "Sway with the name: $name"
    done
    expect "Sway" "here • 💻"
    export TMUX=yes
    compare "tmux"
}

sway_socket() {
    find "$XDG_RUNTIME_DIR" -name 'sway-ipc.*.sock' | grep .
}

set_alsa() {
    amixer --quiet --card 0 cset "name=$1" -- "$2"
}

test_alsa() {
    hide wpctl pactl
    modprobe snd-dummy index=0
    wait_for test -e /dev/snd/controlC0
    # This card's range starts below zero, and it only has a capture switch.
    for level in -50 0 25 26 99 100; do
        set_alsa "Master Volume" "$level,$level"
        compare "ALSA at $level from -50 to 100"
    done
    expect "ALSA at the maximum" "• 🔊 100% •"
    modprobe --remove snd-dummy

    modprobe snd-aloop index=0
    wait_for test -e /dev/snd/controlC0
    start "$ALSA_CONTROLS"
    wait_for set_alsa "Master Capture Switch" off,off
    set_alsa "Master Playback Switch" on,on
    for level in 0 1 2 11 22 33 43 44 45 60 76 86 87; do
        set_alsa "Master Playback Volume" "$level,3"
        compare "ALSA at $level from 0 to 87"
    done
    for microphone in on off; do
        set_alsa "Master Capture Switch" "$microphone,$microphone"
        for output in on,on off,off off,on on,off; do
            set_alsa "Master Playback Switch" "$output"
            compare "ALSA with output $output and microphone $microphone"
        done
    done
    set_alsa "Master Playback Switch" off,off
    expect "ALSA, muted" "• 🔇 100% •"
}

# This uses ALSA's imitation of OSS. The script needs ossmix, which only works
# with OSS version 4, so there is nothing to compare with.
test_oss() {
    hide wpctl pactl amixer
    modprobe --remove snd-aloop || true
    modprobe snd-dummy index=0
    modprobe snd-mixer-oss
    wait_for test -e /dev/mixer
    for level in "-50 0" "25 50" "40 60" "100 100"; do
        set_alsa "Master Volume" "${level% *},${level% *}"
        mount -t tmpfs none /dev/snd
        expect "OSS at ${level#* }%" "• 🔊 ${level#* }% •"
        umount /dev/snd
    done
}

test_battery() {
    supply=/sys/class/power_supply
    mount -t tmpfs none "$supply"
    fake_volume
    # Don't show alerts, in case this runs at the start of a minute.
    ln -s /bin/true "$RUN_PATH/notify-send"
    compare "No battery"
    mkdir "$supply/BAT0" "$supply/ADP1"
    for plugged in 1 0; do
        echo "$plugged" >"$supply/ADP1/online"
        for percent in 5 10 11 20 21 79 80 89 90 100; do
            echo "$percent" >"$supply/BAT0/capacity"
            compare "Battery at $percent% with $plugged chargers"
        done
    done
    expect "A full battery" "• 🔋 100% •"
    umount "$supply"
}

"test_$1"
echo "$1: $CHECKS checks, $FAILED failed"
[ "$FAILED" -eq 0 ]
