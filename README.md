# one_line_stats

Prints desktop stats in one line, for the status line of tmux or Sway:

    Focused window • 💻 0.76 0.33 0.12 1/234 • 🔋 81% • 🔊 40% • 📅 Tue 29.12 11:57

There are two versions, both meant to run once per second:

- `one_line_stats.sh` is a POSIX shell script.
- `src/` is a faster program in Zig. It builds to one static file with no
  dependencies, which runs on any Linux distribution.

Both support PipeWire, PulseAudio, ALSA and OSS.

## Building the Zig version

You need Zig 0.17.x and nothing else. If your distribution has another version of
Zig, get 0.17.1 from <https://ziglang.org/download/>.

    zig build          # creates zig-out/bin/one_line_stats
    zig build test     # runs the unit tests

To build for another kind of processor:

    zig build -Dtarget=aarch64-linux

## Where the volume comes from

The Zig version uses the first of these that answers:

1. PulseAudio's socket, which PipeWire has too if `pipewire-pulse` is running.
   `PULSE_SERVER` works if it is the path of a socket.
2. `wpctl`, for PipeWire without `pipewire-pulse`. This is slower, because it
   starts another program.
3. The `Master` control of the first ALSA sound card.
4. The main volume of the first OSS mixer, `/dev/mixer`.

## Comparing the two

Paste this in `oksh` or `bash` to time 100 runs of each:

    bench() { time (i=0; while [ $i -lt 100 ]; do "$1" >/dev/null; i=$((i+1)); done); }
    bench ./one_line_stats.sh
    bench zig-out/bin/one_line_stats

Do it while the battery needs no attention, or both can send many alerts.

## Differences from the script

- The volume shows as `🔊 N/A` if no sound system answers.
- On ALSA, only the playback switch counts as muted. The script also shows 🔇 if
  the card has no playback switch and its capture switch is off.
- On OSS, the volume is always a percentage.
- The day of the week is always in English, whatever the locale.
