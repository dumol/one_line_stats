# one_line_stats

Prints desktop stats in one line, for the status line of tmux or Sway:

    Focused window • 💻 0.76 0.33 0.12 1/234 • 🔋 81% • 🔊 40% • 📅 Tue 29.12 11:57

There are two versions, both meant to run once per second:

- `one_line_stats.sh` is a POSIX shell script. It gets the volume from PipeWire,
  PulseAudio, ALSA or OSS.
- `src/` is a faster program in Zig. It gets the volume from PipeWire only, and
  its only direct dependency is `libpipewire`.

## Building the Zig version

You need Zig 0.17.x, and PipeWire's development package if your distribution has
one (such as `libpipewire-0.3-dev` or `pipewire-devel`). If your distribution has
another version of Zig, get 0.17.1 from <https://ziglang.org/download/>.

    zig build          # creates zig-out/bin/one_line_stats
    zig build test     # runs the unit tests

A binary built on a glibc distribution doesn't run on a musl one, such as Alpine,
or the other way around, so build it once for each.

To check the direct dependencies:

    readelf -d zig-out/bin/one_line_stats | grep NEEDED

## Comparing the two

Paste this in `oksh` or `bash` to time 100 runs of each:

    bench() { time (i=0; while [ $i -lt 100 ]; do "$1" >/dev/null; i=$((i+1)); done); }
    bench ./one_line_stats.sh
    bench zig-out/bin/one_line_stats

Do it while the battery needs no attention, or both can send many alerts.

## Differences from the script

- The volume shows as `🔊 N/A` if PipeWire can't be reached.
- The day of the week is always in English, whatever the locale.
