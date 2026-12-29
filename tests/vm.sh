#!/bin/sh
#
# Runs the ALSA and OSS tests in a virtual machine with virtual sound cards.
# This is for Ubuntu, and downloads its kernel. It needs QEMU, cpio and mksh.
#
# Usage: tests/vm.sh PATH_TO_BUILT_ALSA_CONTROLS

set -eu
CONTROLS="$(realpath "$1")"
cd "$(dirname "$0")/.."
REPO="$PWD"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP:?}"' EXIT
ROOT="$TMP/root"

# Get the kernel, its sound drivers and nothing else.
KERNEL="$(apt-cache depends linux-image-generic | sed -n 's/.*Depends: linux-image-\([0-9]\)/\1/p' | head -n 1)"
mkdir "$TMP/packages" "$TMP/kernel" "$ROOT"
cd "$TMP/packages"
apt-get download "linux-image-$KERNEL" "linux-modules-$KERNEL" "linux-modules-extra-$KERNEL"
for package in *.deb; do
    dpkg-deb --extract "$package" "$TMP/kernel"
done
modules="lib/modules/$KERNEL"
mkdir -p "$ROOT/$modules/kernel"
cp -r "$TMP/kernel/$modules/kernel/sound" "$ROOT/$modules/kernel"
cp "$TMP/kernel/$modules/modules.order" "$TMP/kernel/$modules/modules.builtin" \
    "$TMP/kernel/$modules/modules.builtin.modinfo" "$ROOT/$modules"
depmod --basedir "$ROOT" "$KERNEL"

# Copy the commands that the tests use, and their libraries.
mkdir -p "$ROOT/bin" "$ROOT/dev" "$ROOT/proc" "$ROOT/sys" "$ROOT/tmp" "$ROOT/usr/share" "$ROOT/usr/lib/locale"
for command in amixer awk basename cat chmod cut dash date dirname env grep ln mkdir mksh \
    mktemp modprobe mount paste rm sed sh sleep tail umount; do
    path="$(command -v "$command")"
    cp -L "$path" "$ROOT/bin/$command"
    ldd "$path" | grep -o '/[^ ]*' | while read -r library; do
        mkdir -p "$ROOT$(dirname "$library")"
        cp -L "$library" "$ROOT$library"
    done
done
cp -r /usr/share/alsa "$ROOT/usr/share"
cp -r /usr/lib/locale/C.utf8 "$ROOT/usr/lib/locale"
cp "$CONTROLS" "$ROOT/bin/alsa_controls"
mkdir -p "$ROOT/repo/zig-out/bin"
cp -r "$REPO/tests" "$REPO/one_line_stats.sh" "$ROOT/repo"
cp "$REPO/zig-out/bin/one_line_stats" "$ROOT/repo/zig-out/bin"

cat >"$ROOT/init" <<'EOF'
#!/bin/sh
export PATH=/bin ALSA_CONTROLS=/bin/alsa_controls
mount -t devtmpfs none /dev
mount -t proc none /proc
mount -t sysfs none /sys
echo
/repo/tests/compare.sh alsa && /repo/tests/compare.sh oss && echo "All passed in the virtual machine."
echo o >/proc/sysrq-trigger
sleep 60
EOF
chmod +x "$ROOT/init"
(cd "$ROOT" && find . | cpio --quiet -o -H newc | gzip -1) >"$TMP/initrd"

case "$(uname -m)" in
    x86_64) set -- qemu-system-x86_64 -cpu max -append "console=ttyS0 quiet" ;;
    aarch64) set -- qemu-system-aarch64 -machine virt -cpu cortex-a72 -append "console=ttyAMA0 quiet" ;;
    *) echo "Unknown processor" >&2; exit 1 ;;
esac
# Without KVM, this takes about a minute.
timeout 600 "$@" -accel kvm -accel tcg -m 1024 -nic none -nographic -no-reboot \
    -kernel "$TMP/kernel/boot/vmlinuz-$KERNEL" -initrd "$TMP/initrd" </dev/null | tee "$TMP/output"
grep -q "All passed in the virtual machine." "$TMP/output"
