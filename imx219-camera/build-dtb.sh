#!/bin/sh
# Build the IMX219 camera overlay for the UNO Q and check that it applies to the device tree
# installed now. No root needed; output goes to build/. install.sh puts it in place.
#
#   sh build-dtb.sh [--rotation=0|180]
#
# --rotation is how far the camera is turned on the board (the "rotation" property of the sensor
# node, which libcamera uses to deliver an upright picture). Default 0.
set -eu
cd "$(dirname "$0")"

ROT=0
for arg in "$@"; do
	case "$arg" in
	--rotation=0|--rotation=180) ROT="${arg#--rotation=}" ;;
	*) echo "usage: sh build-dtb.sh [--rotation=0|180]" >&2; exit 1 ;;
	esac
done

ESP_DTB=/boot/efi/dtb/qcom/qrb2210-arduino-imola.dtb
[ -f "$ESP_DTB" ] || { echo "missing $ESP_DTB"; exit 1; }
mkdir -p build

# dtc does not run cpp, so resolve the two GPIO flag macros by hand.
sed -e '/#include/d' -e 's/GPIO_ACTIVE_LOW/1/g' -e 's/GPIO_ACTIVE_HIGH/0/g' \
	unoq-camera-imx219-csi0.dtso > build/cam.dts
sed -i "s/rotation = <0>;/rotation = <$ROT>;/" build/cam.dts
grep -q "rotation = <$ROT>;" build/cam.dts || { echo "rotation property not found in the overlay"; exit 1; }
dtc -@ -q -I dts -O dtb -o build/cam.dtbo build/cam.dts

# Dry run on the DTB in use, or on the saved pre-camera copy if the camera is already in it.
SRC="$ESP_DTB"
if dtc -q -I dtb -O dts "$ESP_DTB" 2>/dev/null | grep -qE 'sony,imx219|ovti,ov5647' && [ -f "$ESP_DTB.pre-camera" ]; then
	SRC="$ESP_DTB.pre-camera"
fi
fdtoverlay -i "$SRC" -o build/check.dtb build/cam.dtbo
echo "built build/cam.dtbo (applies cleanly on $SRC)"
