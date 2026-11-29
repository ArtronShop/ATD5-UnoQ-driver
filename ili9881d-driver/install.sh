#!/bin/sh
# Install the WKS50095 (ILI9881D) panel driver and device tree on an UNO Q.
# It builds the module and the device trees first, so this is the only script to run.
#
#   sudo ./install.sh [--lane=4|2] [--bist=0|1] [--rotation=0|90|180|270]
#
#   --lane=4        4 data lanes, RGB888, 60 Hz (default)
#   --lane=2        2 data lanes, RGB565
#   --bist=0        normal video (default)
#   --bist=1        show the panel's built-in test pattern instead of video
#   --rotation=270  how far the panel is turned counter-clockwise from its native portrait
#                   position (default 270 = landscape, native left edge up). It sets the panel
#                   "rotation" in the device tree, the X desktop's Rotate entry and the touch
#                   flags together:  0 normal, 90 right, 180 inverted, 270 left.
#
# What it changes (all undone by rollback.sh):
#   - /lib/modules/<kernel>/updates/panel-ilitek-ili9881d.ko  (+ depmod)
#   - /etc/modprobe.d/ili9881d.conf                           (module options)
#   - /etc/X11/xorg.conf.d/90-atd5-rotate.conf                (rotation of the X desktop)
#   - /boot/efi/dtb/qcom/qrb2210-arduino-imola.dtb            (backed up first)
# This replaces the whole device tree, so a camera added by ../imx219-camera/install.sh has to be
# installed again afterwards.
set -eu

usage() {
	cat <<'EOF'
usage: sudo ./install.sh [--lane=4|2] [--bist=0|1] [--rotation=0|90|180|270]
  --lane=4        4 data lanes, RGB888, 60 Hz (default)
  --lane=2        2 data lanes, RGB565
  --bist=0        normal video (default)
  --bist=1        show the panel's built-in test pattern instead of video
  --rotation=270  panel turned this many degrees counter-clockwise from portrait (default 270)
EOF
}

LANES=4
BIST=0
ROTATION=270
for arg in "$@"; do
	case "$arg" in
	--lane=2|--lane=4) LANES="${arg#--lane=}" ;;
	--bist=0|--bist=1) BIST="${arg#--bist=}" ;;
	--rotation=0|--rotation=90|--rotation=180|--rotation=270) ROTATION="${arg#--rotation=}" ;;
	-h|--help) usage; exit 0 ;;
	*) echo "unknown or invalid option: $arg" >&2; usage >&2; exit 1 ;;
	esac
done

HERE="$(cd "$(dirname "$0")" && pwd)"
KVER="$(uname -r)"
ESP_DTB=/boot/efi/dtb/qcom/qrb2210-arduino-imola.dtb
NEW_DTB="$HERE/build/imola-atd5-${LANES}lane.dtb"
KO="$HERE/panel-ilitek-ili9881d.ko"
BACKUP_DIR=/home/arduino/dtb-backup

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
echo "building the module..."
as_user make -C "$HERE"
echo "building the device trees..."
as_user sh "$HERE/build-dtb.sh" "$ROTATION"

[ -f "$NEW_DTB" ] || { echo "missing $NEW_DTB after the build"; exit 1; }
[ -f "$KO" ]      || { echo "missing $KO after the build"; exit 1; }

# The module must have been built for the running kernel.
[ "$(modinfo -F vermagic "$KO" | cut -d' ' -f1)" = "$KVER" ] || {
	echo "module vermagic does not match running kernel $KVER"; exit 1; }

# The new DTB must parse.
dtc -q -I dtb -O dts -o /dev/null "$NEW_DTB" || { echo "new DTB does not parse"; exit 1; }

# Back up the stock DTB once, on the ESP and in the home directory.
mkdir -p "$BACKUP_DIR"
[ -f "$ESP_DTB.stock" ] || cp -p "$ESP_DTB" "$ESP_DTB.stock"
[ -f "$BACKUP_DIR/qrb2210-arduino-imola.dtb.stock" ] || cp -p "$ESP_DTB" "$BACKUP_DIR/qrb2210-arduino-imola.dtb.stock"
cmp -s "$ESP_DTB.stock" "$BACKUP_DIR/qrb2210-arduino-imola.dtb.stock" || {
	echo "existing stock backups differ; refusing to continue"; exit 1; }

# Module.
install -D -m 644 "$KO" "/lib/modules/$KVER/updates/panel-ilitek-ili9881d.ko"
depmod -a "$KVER"
printf 'options panel_ilitek_ili9881d bist=%s\n' "$BIST" > /etc/modprobe.d/ili9881d.conf

# Rotation of the X desktop (login screen). This Xorg (1.21) does not read the DRM "panel
# orientation" property, so rotate the output explicitly. The panel is turned ROTATION degrees
# counter-clockwise, so the picture is turned the other way to compensate: 270 -> "left" (the
# verified landscape; "right" came up upside down there), 90 -> "right", 180 -> "inverted".
case "$ROTATION" in
0)   XROTATE=normal ;;
90)  XROTATE=right ;;
180) XROTATE=inverted ;;
270) XROTATE=left ;;
esac
mkdir -p /etc/X11/xorg.conf.d
# Earlier versions of this installer wrote the file under another name. Remove any such file (found
# by its content) so that two Monitor sections for DSI-1 cannot disagree about the rotation.
for old in /etc/X11/xorg.conf.d/90-*-rotate.conf; do
	if [ -f "$old" ] && grep -q 'Identifier "DSI-1"' "$old"; then
		rm -f "$old"
	fi
done
cat > /etc/X11/xorg.conf.d/90-atd5-rotate.conf <<XEOF
Section "Monitor"
	Identifier "DSI-1"
	Option "Rotate" "$XROTATE"
EndSection
XEOF

# Device tree: write next to the target, then rename over it.
cp "$NEW_DTB" "$ESP_DTB.new"
sync
cmp -s "$NEW_DTB" "$ESP_DTB.new" || { rm -f "$ESP_DTB.new"; echo "copy verify failed"; exit 1; }
mv "$ESP_DTB.new" "$ESP_DTB"
sync

echo "installed: ${LANES} lanes, bist=${BIST}, rotation ${ROTATION} (module, options, device tree)"
echo "stock DTB backups: $ESP_DTB.stock and $BACKUP_DIR/"
echo "reboot to apply. To undo: sudo $HERE/rollback.sh"
