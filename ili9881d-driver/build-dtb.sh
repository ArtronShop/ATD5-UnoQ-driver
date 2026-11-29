#!/bin/sh
# Build the device trees for the WKS50095 panel: base DTB + our overlay, 4 and 2 lanes.
# No root needed; output goes to build/. install.sh puts one of them in place.
#
#   ./build-dtb.sh [rotation]        rotation = 0, 90, 180 or 270 (default 270)
#
# The rotation is how far the panel is turned counter-clockwise from its native portrait
# position. It is written into the panel's "rotation" property, and the touch screen flags are
# chosen so the touch coordinates turn with the picture (derivation in the overlay's comment):
#
#    rotation   touch flags
#       0       touchscreen-inverted-y
#      90       touchscreen-swapped-x-y
#     180       touchscreen-inverted-x
#     270       touchscreen-inverted-x touchscreen-inverted-y touchscreen-swapped-x-y
#
# BASE can be set in the environment to build against another base DTB (testing off the board).
set -eu
cd "$(dirname "$0")"

ROTATION="${1:-270}"
case "$ROTATION" in
0)   TOUCH_FLAGS="touchscreen-inverted-y;" ;;
90)  TOUCH_FLAGS="touchscreen-swapped-x-y;" ;;
180) TOUCH_FLAGS="touchscreen-inverted-x;" ;;
270) TOUCH_FLAGS="touchscreen-inverted-x; touchscreen-inverted-y; touchscreen-swapped-x-y;" ;;
*)   echo "rotation must be 0, 90, 180 or 270 (got: $ROTATION)" >&2; exit 1 ;;
esac

BASE="${BASE:-/boot/efi/dtb/qcom/qrb2210-arduino-imola-base.dtb}"
[ -f "$BASE" ] || { echo "missing $BASE"; exit 1; }
mkdir -p build

for n in 4 2; do
	if [ "$n" = 2 ]; then src=unoq-display-ili9881d-2lane.dtso; else src=unoq-display-ili9881d.dtso; fi
	# dtc does not run cpp, so resolve the two GPIO flag macros by hand, and fill in the
	# rotation and the touch flags.
	sed -e '/#include/d' -e 's/GPIO_ACTIVE_LOW/1/g' -e 's/GPIO_ACTIVE_HIGH/0/g' \
		-e "s/@ROTATION@/$ROTATION/" -e "s/@TOUCH_FLAGS@/$TOUCH_FLAGS/" "$src" > "build/ov$n.dts"
	dtc -@ -q -I dts -O dtb -o "build/ov$n.dtbo" "build/ov$n.dts"
	fdtoverlay -i "$BASE" -o "build/imola-wks50095-${n}lane.dtb" "build/ov$n.dtbo"
	echo "built build/imola-wks50095-${n}lane.dtb (rotation $ROTATION)"
done
