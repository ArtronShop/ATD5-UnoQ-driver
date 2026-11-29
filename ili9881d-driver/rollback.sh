#!/bin/sh
# Undo install.sh: restore the stock UNO Q device tree and remove the panel module.
set -eu

KVER="$(uname -r)"
ESP_DTB=/boot/efi/dtb/qcom/qrb2210-arduino-imola.dtb
BACKUP=/home/arduino/dtb-backup/qrb2210-arduino-imola.dtb.stock

[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }

SRC=""
[ -f "$ESP_DTB.stock" ] && SRC="$ESP_DTB.stock"
[ -z "$SRC" ] && [ -f "$BACKUP" ] && SRC="$BACKUP"
[ -n "$SRC" ] || { echo "no stock DTB backup found"; exit 1; }
dtc -q -I dtb -O dts -o /dev/null "$SRC" || { echo "backup does not parse"; exit 1; }

cp "$SRC" "$ESP_DTB.new"
sync
cmp -s "$SRC" "$ESP_DTB.new" || { rm -f "$ESP_DTB.new"; echo "copy verify failed"; exit 1; }
mv "$ESP_DTB.new" "$ESP_DTB"
sync

rm -f "/lib/modules/$KVER/updates/panel-ilitek-ili9881d.ko" /etc/modprobe.d/ili9881d.conf
# The X rotation file written by install.sh. Earlier versions used another name, so match by content.
for rotate_file in /etc/X11/xorg.conf.d/90-*-rotate.conf; do
	if [ -f "$rotate_file" ] && grep -q 'Identifier "DSI-1"' "$rotate_file"; then
		rm -f "$rotate_file"
	fi
done
depmod -a "$KVER"

echo "restored stock DTB from $SRC and removed the module. Reboot to apply."
