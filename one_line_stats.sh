#!/bin/sh

LOAD="$(cat /proc/loadavg | cut -d' ' -f-4)"
TIME="$(date +'%a %d.%m %H:%M')"
BAT_CAP="/sys/class/power_supply/BAT0/capacity"
BAT_STAT="/sys/class/power_supply/ADP1/online"
NOTIFY_CMD="notify-send"
ADWAITA_ICON_DIR="/usr/share/icons/Adwaita/"

get_win() {
    if [ -n "$TMUX" ]; then
        WIN=""
    elif [ -n "$SWAYSOCK" ]; then
        if ! command -v jq >/dev/null; then
            WIN="jq missing, can't find current WIN"
            return
        fi
        WIN="$(swaymsg -t get_tree | jq -r '..|try select(.focused == true) | .name')"
    else
        WIN="N/A"
    fi
}

# Print the mute state and the first percentage found, e.g. "🔊 40%".
# Muted is "Mute: yes" for pactl, and "[off]" next to the level for amixer,
# unless it comes after "Capture", because then it is about the microphone.
icon_and_pct() {
    awk '
        { sub(/ Capture .*/, "") }
        /^Mute: yes|\[off\]/ { muted = 1 }
        match($0, /[0-9]+%/) { pct = substr($0, RSTART, RLENGTH); exit }
        END { print (muted ? "🔇" : "🔊") " " pct }
    '
}

get_vol() {
    if command -v wpctl >/dev/null; then
        # PipeWire detected.
        # The volume always has two decimals, so dropping the separator gives
        # the percentage, whether the locale uses a dot or a comma.
        VOL="$(wpctl get-volume @DEFAULT_AUDIO_SINK@ | awk '{
            icon = /MUTED/ ? "🔇" : "🔊"
            gsub(/[.,]/, "", $2)
            printf "%s %d%%", icon, $2
        }')"
    elif command -v pactl >/dev/null; then
        # Pulseaudio detected.
        # The mute state needs its own call, and "yes" is otherwise translated.
        VOL="$({
            LC_ALL=C pactl get-sink-mute @DEFAULT_SINK@
            pactl get-sink-volume @DEFAULT_SINK@
        } | icon_and_pct)"
    elif command -v amixer >/dev/null; then
        # Alsa detected.
        VOL="$(amixer -c 0 sget Master | icon_and_pct)"
    elif command -v ossmix >/dev/null; then
        # OSS detected.
        VOL="🔊 $(ossmix | awk '/^[[:space:]]*vol / {print $NF}')"
    else
        VOL="🔊 N/A"
    fi
}

check_bat_and_notif() {
    if [ ! -f "$BAT_CAP" ]; then
        BAT="🔌"
        return
    fi

    juice="$(cat $BAT_CAP)"
    sec="$(date +%S)"
    urgency="normal"

    if grep -q 1 "$BAT_STAT"; then
        icon="$ADWAITA_ICON_DIR/symbolic/status/battery-caution-symbolic.svg"
        if [ "$juice" -lt 80 ]; then
            BAT="🔌 ${juice}%"
            # If still not charged to 80%, no need to notify.
            return
        elif [ "$juice" -lt 90 ]; then
            BAT="⚡ ${juice}%"
        else
            BAT="⚡ ${juice}%"
            urgency="critical"
        fi
    else
        icon="$ADWAITA_ICON_DIR/symbolic/status/battery-action-symbolic.svg"
        if [ "$juice" -gt 20 ]; then
            # If still charged over 20%, no need to notify.
            BAT="🔋 ${juice}%"
            return
        elif [ "$juice" -gt 10 ]; then
            BAT="🪫 ${juice}%"
        else
            BAT="🪫 ${juice}%"
            urgency="critical"
        fi
    fi

    # Only notify once per minute.
    if [ "$sec" = "00" ]; then
        ${NOTIFY_CMD} --icon "$icon" --urgency="$urgency" "Battery level: $BAT"
    fi
}

#
# Here we go
#
get_win
get_vol
check_bat_and_notif

# "paste" keeps the output on one line, even if a window title has line breaks.
# The here-document avoids "echo -n", which is not portable, and "printf", which
# is not built into every shell and would mean one more process per run.
paste -s -d ' ' - <<EOF
$WIN • 💻 $LOAD • $BAT • $VOL • 📅 $TIME
EOF
