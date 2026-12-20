#!/bin/sh
# Add OV5647 camera support to an UNO Q: builds the driver module and the device tree overlay,
# installs both. This is the only script to run.
#
#   sudo ./install.sh
#
# Independent of the display driver and of the IMX219 folder. It takes whatever DTB is in /boot/efi now,
# keeps a copy of it as <dtb>.pre-camera (and in /home/arduino/dtb-backup), and installs that DTB plus
# the camera overlay. If an IMX219 overlay is installed it is replaced (only one camera overlay at a
# time). It also installs ov5647.ko, a udev rule so libcamera can use the DMA heaps, and records the
# camera in arduino-linux-config's carrier state so App Lab sees it. rollback.sh undoes all of it.
# Re-running is safe. After a kernel update or after the display installer, run it again.
#
#   sudo ./install.sh [--rotation=0|180]
#
# --rotation: how far the camera is turned on the board. 180 gives an upright picture when the
# camera sits upside down. Default 0.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
ESP_DTB=/boot/efi/dtb/qcom/qrb2210-arduino-imola.dtb
PRE="$ESP_DTB.pre-camera"
OVL="$HERE/build/cam.dtbo"
BACKUP_DIR=/home/arduino/dtb-backup
MOD_DIR="/lib/modules/$(uname -r)/updates"

ROT=0
for arg in "$@"; do
	case "$arg" in
	--rotation=0|--rotation=180) ROT="${arg#--rotation=}" ;;
	*) echo "usage: sudo ./install.sh [--rotation=0|180]"; exit 1 ;;
	esac
done

[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
[ -f "$ESP_DTB" ] || { echo "missing $ESP_DTB; is the ESP mounted?"; exit 1; }

# Build as the user who called sudo, so the build files stay owned by that user.
as_user() {
	if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
		runuser -u "$SUDO_USER" -- "$@"
	else
		"$@"
	fi
}
echo "building the OV5647 module and overlay..."
as_user sh "$HERE/build-dtb.sh" --rotation="$ROT"
[ -f "$OVL" ] || { echo "missing $OVL after the build"; exit 1; }
[ -f "$HERE/ov5647.ko" ] || { echo "missing ov5647.ko after the build"; exit 1; }

if dtc -q -I dtb -O dts "$ESP_DTB" 2>/dev/null | grep -qE 'sony,imx219|ovti,ov5647'; then
	[ -f "$PRE" ] || { echo "the installed DTB already has a camera but $PRE is missing; refusing"; exit 1; }
else
	cp -p "$ESP_DTB" "$PRE"
fi
mkdir -p "$BACKUP_DIR"
cp -p "$PRE" "$BACKUP_DIR/qrb2210-arduino-imola.dtb.pre-camera"

# Write next to the target, check it, then rename over it.
fdtoverlay -i "$PRE" -o "$ESP_DTB.new" "$OVL" || { rm -f "$ESP_DTB.new"; echo "overlay did not apply"; exit 1; }
dtc -q -I dtb -O dts -o /dev/null "$ESP_DTB.new" || { rm -f "$ESP_DTB.new"; echo "new DTB does not parse"; exit 1; }
sync
mv "$ESP_DTB.new" "$ESP_DTB"
sync

# The module; depmod makes the "ovti,ov5647" compatible load it by itself at boot.
install -D -m 644 "$HERE/ov5647.ko" "$MOD_DIR/ov5647.ko"
depmod -a

# libcamera needs the DMA heaps for its software ISP (debayer, auto exposure, white balance).
install -D -m 644 "$HERE/60-libcamera.rules" /etc/udev/rules.d/60-libcamera.rules
udevadm control --reload
udevadm trigger --action=change --subsystem-match=dma_heap --subsystem-match=misc

# Tell App Lab the camera exists (see carrier-state.sh for why this is not `carrier enable`).
. "$HERE/carrier-state.sh"
carrier_state_install

echo "OV5647 overlay installed on top of the DTB saved in $PRE; module in $MOD_DIR"
echo "reboot to apply. To undo: sudo $HERE/rollback.sh"
