#!/bin/sh
# Undo install.sh: put back the DTB that was installed before the camera overlay was added and
# remove the ov5647 module. (The display driver and its device tree changes are not touched.)
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
ESP_DTB=/boot/efi/dtb/qcom/qrb2210-arduino-imola.dtb
PRE="$ESP_DTB.pre-camera"
BACKUP=/home/arduino/dtb-backup/qrb2210-arduino-imola.dtb.pre-camera

[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }

SRC=""
[ -f "$PRE" ] && SRC="$PRE"
[ -z "$SRC" ] && [ -f "$BACKUP" ] && SRC="$BACKUP"
[ -n "$SRC" ] || { echo "no pre-camera DTB copy found"; exit 1; }
dtc -q -I dtb -O dts -o /dev/null "$SRC" || { echo "copy does not parse"; exit 1; }

cp "$SRC" "$ESP_DTB.new"
sync
cmp -s "$SRC" "$ESP_DTB.new" || { rm -f "$ESP_DTB.new"; echo "copy verify failed"; exit 1; }
mv "$ESP_DTB.new" "$ESP_DTB"
sync

rm -f "/lib/modules/$(uname -r)/updates/ov5647.ko"
depmod -a
rm -f /etc/udev/rules.d/60-libcamera.rules
. "$HERE/carrier-state.sh"
carrier_state_remove
udevadm control --reload

echo "restored the DTB from $SRC (camera removed). Reboot to apply."
