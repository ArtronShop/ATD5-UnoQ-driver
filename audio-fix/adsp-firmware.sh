#!/bin/sh
# Make the sound card appear at boot on kernels that do not list the audio DSP firmware.
# Needs root. The install.sh one folder up runs it for you (as root) when you confirm the audio step:
#
#   sudo sh audio-fix/adsp-firmware.sh            install the fix (safe to run again)
#   sudo sh audio-fix/adsp-firmware.sh --remove   undo it
#
# The problem: the sound card lives behind the audio DSP (ADSP) of the QRB2210. The kernel starts
# the DSP very early in the boot, from the initramfs, using the firmware file
#   /lib/firmware/qcom/qcm2290/adsp.mbn
# initramfs-tools only copies the firmware files that a driver names in its module information.
# Arduino's kernel 7.0.x names this file; their kernel 7.2.x (linux-image-arduino 7.2.11) does not
# (commit b31279e of arduino/linux-qcom was never ported to it). Without the file in the initramfs
# the kernel logs
#   remoteproc remoteproc1: Direct firmware load for qcom/qcm2290/adsp.mbn failed with error -2
# never tries again, and the system has no sound card at all ("no soundcards found").
#
# The fix, in this order:
#   1. nothing to do when the running kernel already names the firmware (modinfo shows it);
#   2. writes the initramfs hook /etc/initramfs-tools/hooks/adsp-firmware, which copies
#      adsp.mbn into every initramfs that is built from now on (also after kernel updates);
#   3. rebuilds the initramfs of the running kernel and checks that the file is inside;
#   4. if the DSP is switched off right now, starts it, so the sound card shows up without waiting
#      for a reboot (the install.sh one folder up then restarts WirePlumber, which finds it).
# Only the hook file and the initramfs of the running kernel are touched.
set -eu

HOOK=/etc/initramfs-tools/hooks/adsp-firmware
FW=/lib/firmware/qcom/qcm2290/adsp.mbn
KVER="$(uname -r)"

[ "$(id -u)" -eq 0 ] || { echo "run this with sudo" >&2; exit 1; }

if [ "${1:-}" = "--remove" ]; then
	rm -f "$HOOK"
	echo "removed $HOOK"
	update-initramfs -u -k "$KVER"
	exit 0
fi

# 1. Does the running kernel already name the firmware? Then initramfs-tools copies it by itself.
if modinfo -F firmware qcom_q6v5_pas 2>/dev/null | grep -q 'qcm2290/adsp.mbn'; then
	echo "  audio DSP: the kernel $KVER already lists its firmware, nothing to do"
	exit 0
fi

# A board without the firmware file cannot be helped by this script; say so, do not stop the installer.
if [ ! -f "$FW" ]; then
	echo "  audio DSP: $FW is missing, so the hook cannot be made (is the firmware-qcom-soc package installed?)" >&2
	exit 0
fi

# 2. The hook. initramfs-tools runs every executable file in this folder when it builds an initramfs.
mkdir -p "$(dirname "$HOOK")"
cat > "$HOOK.new" <<'EOF'
#!/bin/sh
# Written by the ATD5 installer (audio-fix/adsp-firmware.sh): copy the audio DSP firmware into the initramfs.
PREREQ=""
prereqs() { echo "$PREREQ"; }
case "$1" in prereqs) prereqs; exit 0;; esac
. /usr/share/initramfs-tools/hook-functions
copy_file firmware /lib/firmware/qcom/qcm2290/adsp.mbn /lib/firmware/qcom/qcm2290/adsp.mbn
EOF
chmod 755 "$HOOK.new"
mv "$HOOK.new" "$HOOK"
echo "  audio DSP: wrote $HOOK"

# 3. Rebuild the initramfs of the running kernel and check the result.
echo "  audio DSP: rebuilding the initramfs of $KVER (about a minute)"
update-initramfs -u -k "$KVER"
# No "grep -q" here: it quits at the first match, which makes lsinitramfs print "zstd failed" (harmless noise).
if ! lsinitramfs "/boot/initrd.img-$KVER" | grep 'qcm2290/adsp.mbn' >/dev/null; then
	echo "  audio DSP: adsp.mbn is still not inside /boot/initrd.img-$KVER" >&2
	exit 1
fi
echo "  audio DSP: adsp.mbn is now inside the initramfs; the sound card will be there after every boot"

# 4. Start the DSP now if it is off, so no reboot is needed to hear sound today.
for rp in /sys/class/remoteproc/remoteproc*; do
	[ -r "$rp/name" ] && [ "$(cat "$rp/name")" = adsp ] || continue
	if [ "$(cat "$rp/state")" = offline ]; then
		echo start > "$rp/state"
		sleep 5
		echo "  audio DSP: started it now ($(cat "$rp/state")); sound cards: $(grep -c '^ *[0-9]' /proc/asound/cards 2>/dev/null || echo 0)"
	fi
done
