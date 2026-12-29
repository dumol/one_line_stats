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

get_vol() {
    if command -v wpctl >/dev/null; then
        # PipeWire detected.
        VOL="$(wpctl get-volume @DEFAULT_AUDIO_SINK@ | sed 's/Volume:\ //; s/\.//; s/^0*//')"%
    elif command -v pactl >/dev/null; then
        # Pulseaudio detected.
        VOL="$(pactl get-sink-volume @DEFAULT_SINK@ | cut -d' ' -f6)"
    elif command -v amixer >/dev/null; then
        # Alsa detected.
        VOL="$(amixer -c 0 sget Master | sed -n 's/.*\[\([0-9]\+\)%\].*/\1/p')"%
        # An alternative using awk.
        #VOL="$(amixer -c 0 get Master | awk -F'[][]|%' '/%/ {print $2; exit}')"%
    elif command -v ossmix >/dev/null; then
        # OSS detected.
        VOL="$(ossmix | awk '/^[[:space:]]*vol / {print $NF}')"
    else
        VOL="N/A"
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
    if [ "$sec" == "00" ]; then
        ${NOTIFY_CMD} --icon "$icon" --urgency="$urgency" "Battery level: $BAT"
    fi
}

#
# Here we go
#
get_win
get_vol
check_bat_and_notif

# If the "column" command is not available, use this awk-based alternative.
#echo -n "$WIN • 💻 $LOAD • $BAT • 🔊 $VOL • 📅 $TIME" | awk -vOFS=' ' 'NF > 0 { $1 = $1 } 1'
echo -n "$WIN • 💻 $LOAD • $BAT • 🔊 $VOL • 📅 $TIME" | column -s s'•'
