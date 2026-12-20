#!/bin/sh
# Installer for the ATD5 UNO Q add-on board: display + touch, a CSI camera, and the
# audio fixes. It asks five questions, one step at a time, then installs everything in one go.
#
#   sudo sh install.sh
#
# The five steps:
#   1. display rotation   0, 90, 180 or 270 degrees
#   2. DSI data lanes     4 or 2
#   3. test pattern       off or on (the panel's built-in test pattern, for checking the wiring)
#   4. camera             IMX219 or OV5647
#   5. audio              apply the sound output and microphone fixes (yes) or leave audio alone (no)
#
# Folders that must sit next to this script:
#   ili9881d-driver/   display driver, device tree overlay and touch settings
#   imx219-camera/     IMX219 (Raspberry Pi Camera Module 2) overlay
#   ov5647-camera/     OV5647 (Raspberry Pi Camera v1.3 and clones) driver and overlay
#   audio-fix/         sound output and microphone fixes (per desktop user)
#
# What it does, in this order (the order matters, see below):
#   a. runs ili9881d-driver/install.sh with the chosen rotation, lanes and test pattern
#      (builds the panel module, builds the device tree, installs both, rotates the X desktop)
#   b. runs the install.sh of the chosen camera folder
#   c. if audio was confirmed, runs audio-fix/adsp-firmware.sh (as root: makes sure the sound card
#      appears at boot) and then audio-fix/install.sh as the desktop user
# The display installer replaces the whole device tree in /boot/efi, and each camera installer
# adds its overlay on top of whatever device tree is installed, so the display always goes first.
# That is also why one run always installs both: running it again with other answers is the way to
# change a setting, including switching the camera. The audio step does not touch the device tree.
#
# The answers are saved in /etc/atd5-unoq.conf and offered as the defaults next time.
#
# For scripts and for testing, every answer can be given on the command line (an answer given
# there skips its question):
#   --rotation=0|90|180|270   --lane=4|2   --bist=on|off   --camera=imx219|ov5647   --audio=yes|no
#   --yes             do not ask for the final confirmation
#   --reboot=yes|no   do not ask whether to reboot
#   --dry-run         show what would be run; changes nothing and needs no root
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
SELF="$HERE/$(basename "$0")"
DISPLAY_DIR="$HERE/ili9881d-driver"
IMX219_DIR="$HERE/imx219-camera"
OV5647_DIR="$HERE/ov5647-camera"
AUDIO_DIR="$HERE/audio-fix"
CONF="${CONF_FILE:-/etc/atd5-unoq.conf}"
BASE_DTB=/boot/efi/dtb/qcom/qrb2210-arduino-imola-base.dtb
KVER="$(uname -r)"

usage() {
	cat <<'EOF'
usage: sudo sh install.sh [options]
  --rotation=0|90|180|270   display rotation
  --lane=4|2                MIPI-DSI data lanes
  --bist=on|off             built-in test pattern
  --camera=imx219|ov5647    camera sensor
  --audio=yes|no            apply the audio fixes (sound output and microphone)
  --yes                     do not ask for the final confirmation
  --reboot=yes|no           do not ask whether to reboot
  --dry-run                 show what would be run, change nothing (no root needed)
With no options it asks for each setting, one step at a time.
EOF
}

# Defaults: what a first install offers, or what the previous run saved.
DEF_ROTATION=270
DEF_LANES=4
DEF_BIST=off
DEF_CAMERA=imx219
DEF_AUDIO=yes
if [ -r "$CONF" ]; then
	. "$CONF"
fi
case "$DEF_ROTATION" in 0|90|180|270) ;; *) DEF_ROTATION=270 ;; esac
case "$DEF_LANES" in 2|4) ;; *) DEF_LANES=4 ;; esac
case "$DEF_BIST" in on|off) ;; *) DEF_BIST=off ;; esac
case "$DEF_CAMERA" in imx219|ov5647) ;; *) DEF_CAMERA=imx219 ;; esac
case "$DEF_AUDIO" in yes|no) ;; *) DEF_AUDIO=yes ;; esac

ROTATION=
LANES=
BIST=
CAMERA=
AUDIO=
REBOOT=
ASSUME_YES=0
DRY_RUN=0
for arg in "$@"; do
	case "$arg" in
	--rotation=0|--rotation=90|--rotation=180|--rotation=270) ROTATION="${arg#--rotation=}" ;;
	--lane=2|--lane=4) LANES="${arg#--lane=}" ;;
	--bist=on|--bist=1) BIST=on ;;
	--bist=off|--bist=0) BIST=off ;;
	--camera=imx219|--camera=ov5647) CAMERA="${arg#--camera=}" ;;
	--audio=yes|--audio=no) AUDIO="${arg#--audio=}" ;;
	--reboot=yes|--reboot=no) REBOOT="${arg#--reboot=}" ;;
	--yes) ASSUME_YES=1 ;;
	--dry-run) DRY_RUN=1 ;;
	-h|--help) usage; exit 0 ;;
	*) echo "unknown or invalid option: $arg" >&2; usage >&2; exit 1 ;;
	esac
done

echo "ATD5 UNO Q add-on installer: display + touch, camera, audio fixes"
[ "$DRY_RUN" != 1 ] || echo "(dry run: nothing will be changed)"
[ ! -r "$CONF" ] || echo "(the settings of the previous installation are offered as the defaults)"

# ---- checks before asking anything -----------------------------------------------------------
BAD=0
problem() {
	echo "  - $1" >&2
	BAD=1
}

echo
echo "Checking this system..."
if [ "$DRY_RUN" != 1 ] && [ "$(id -u)" != 0 ]; then
	echo "run with sudo:  sudo sh $SELF" >&2
	exit 1
fi
# The board is recognised by its device tree "compatible" (arduino,imola), which every UNO Q device
# tree carries. The "model" text is not stable: it reads "Arduino SA,Imola" with the original
# image and "Arduino UnoQ" with the 7.x kernel, so it is only the fallback.
is_unoq() {
	grep -qa 'arduino,imola' /proc/device-tree/compatible 2>/dev/null && return 0
	grep -qaiE 'imola|uno ?q' /proc/device-tree/model 2>/dev/null
}
is_unoq || problem "this does not look like an Arduino UNO Q"
for dir in "$DISPLAY_DIR" "$IMX219_DIR" "$OV5647_DIR" "$AUDIO_DIR"; do
	[ -f "$dir/install.sh" ] || problem "missing folder $dir (it must sit next to this script)"
done
[ -f "$AUDIO_DIR/adsp-firmware.sh" ] || problem "missing $AUDIO_DIR/adsp-firmware.sh"
for tool in gcc make dtc fdtoverlay; do
	command -v "$tool" >/dev/null 2>&1 || problem "missing tool: $tool"
done
[ -d "/lib/modules/$KVER/build" ] || problem "missing kernel headers for $KVER"
[ -f "$BASE_DTB" ] || problem "missing $BASE_DTB (the board must run the 7.x kernel from Arduino's apt repository; see README.md, Requirements)"
if [ "$BAD" = 1 ]; then
	echo >&2
	echo "If a tool or the kernel headers are missing, install them with:" >&2
	echo "  sudo apt install build-essential device-tree-compiler linux-headers-$KVER" >&2
	if [ "$DRY_RUN" = 1 ]; then
		echo "(dry run: continuing anyway)" >&2
	else
		exit 1
	fi
else
	echo "  ok"
fi

# ---- the five steps ---------------------------------------------------------------------------
# ask VARIABLE "valid answers" DEFAULT
# Keeps asking until the answer is one of the valid ones; an empty answer takes the default.
ask() {
	_var=$1
	_valid=$2
	_def=$3
	while :; do
		printf 'Your choice [%s]: ' "$_def"
		if ! IFS= read -r _ans; then
			echo
			echo "no input; stopping, nothing was changed" >&2
			exit 1
		fi
		[ -n "$_ans" ] || _ans=$_def
		for _v in $_valid; do
			if [ "$_ans" = "$_v" ]; then
				eval "$_var=\$_ans"
				return 0
			fi
		done
		echo "  '$_ans' is not one of: $_valid"
	done
}

echo
echo "Step 1 of 5 - Display rotation"
if [ -z "$ROTATION" ]; then
	cat <<'EOF'
  The number is how far the panel is turned counter-clockwise from its normal
  portrait position (720 wide, 1280 tall). The desktop, the console and the touch
  screen all turn together.
    0    portrait
    90   landscape, the panel's right edge is up
    180  portrait, upside down
    270  landscape, the panel's left edge is up
  If the picture comes up upside down, run the installer again and pick the
  opposite value (90 <-> 270, 0 <-> 180).
EOF
	ask ROTATION "0 90 180 270" "$DEF_ROTATION"
else
	echo "  $ROTATION degrees (given on the command line)"
fi

echo
echo "Step 2 of 5 - MIPI-DSI data lanes"
if [ -z "$LANES" ]; then
	cat <<'EOF'
    4   four lanes, 24-bit colour, 60 Hz. Needs all four data pairs wired.
    2   two lanes, 16-bit colour, about 53 Hz. Use it when only D0 and D1 are wired.
EOF
	ask LANES "4 2" "$DEF_LANES"
else
	echo "  $LANES lanes (given on the command line)"
fi

echo
echo "Step 3 of 5 - Test pattern"
if [ -z "$BIST" ]; then
	cat <<'EOF'
    off  normal operation: the desktop is shown
    on   the panel draws its own built-in colour patterns instead of the picture.
         Use it only to check the panel and its wiring; the desktop is hidden.
EOF
	ask BIST "on off" "$DEF_BIST"
else
	echo "  $BIST (given on the command line)"
fi

echo
echo "Step 4 of 5 - Camera"
if [ -z "$CAMERA" ]; then
	cat <<'EOF'
    1   IMX219   Raspberry Pi Camera Module 2
    2   OV5647   Raspberry Pi Camera v1.3 and clones (a kernel module is built for it)
  Either one is connected to CAM0 (CSI0), 2 data lanes.
EOF
	if [ "$DEF_CAMERA" = ov5647 ]; then DEF_NUM=2; else DEF_NUM=1; fi
	ask CAMERA_ANSWER "1 2 imx219 ov5647" "$DEF_NUM"
	case "$CAMERA_ANSWER" in
	1|imx219) CAMERA=imx219 ;;
	*) CAMERA=ov5647 ;;
	esac
else
	echo "  $CAMERA (given on the command line)"
fi

echo
echo "Step 5 of 5 - Audio"
if [ -z "$AUDIO" ]; then
	cat <<'EOF'
  Three problems of the stock image can be fixed. The first is a system fix (it rebuilds
  the initramfs of the running kernel); the other two only write files in the desktop
  user's home directory.
    Sound card    On Arduino's kernel 7.2.x the audio DSP firmware is missing from the
                  initramfs, so the board has no sound card at all. The fix adds it.
                  (Nothing is changed when the kernel already handles it.)
    Sound output  The desktop opens the sound card as 24-bit, which plays very quietly on
                  this board. The fix forces 16-bit.
    Microphone    The microphone is never found, because the sound profile waits for a
                  headset-microphone detect signal (the "Mic Jack" control). This board
                  does not use microphone detect, so the signal never comes and the
                  microphone stays off. The fix makes the profile ignore it.
    yes   apply the fixes
    no    leave audio as it is
EOF
	ask AUDIO "yes no" "$DEF_AUDIO"
else
	echo "  $AUDIO (given on the command line)"
fi

case "$BIST" in on) BIST_VALUE=1 ;; *) BIST_VALUE=0 ;; esac
case "$CAMERA" in
imx219) CAMERA_NAME=IMX219; CAMERA_DIR="$IMX219_DIR" ;;
*) CAMERA_NAME=OV5647; CAMERA_DIR="$OV5647_DIR" ;;
esac
case "$AUDIO" in yes) AUDIO_TEXT="fixes applied" ;; *) AUDIO_TEXT="left as it is" ;; esac

echo
echo "Settings"
echo "  Display rotation : $ROTATION degrees"
echo "  DSI data lanes   : $LANES"
echo "  Test pattern     : $BIST"
echo "  Camera           : $CAMERA_NAME"
echo "  Audio            : $AUDIO_TEXT"
if [ "$ASSUME_YES" != 1 ]; then
	echo
	printf 'Install with these settings? [Y/n]: '
	read -r ANSWER || ANSWER=n
	case "$ANSWER" in
	""|y|Y|yes|YES|Yes) ;;
	*) echo "Nothing was changed."; exit 0 ;;
	esac
fi

# ---- install ----------------------------------------------------------------------------------
run() {
	echo "+ $*"
	[ "$DRY_RUN" = 1 ] || "$@"
}

stopped() {
	echo >&2
	echo "The installation stopped at: $1" >&2
	echo "Nothing was rebooted. Read the error above, fix it and run this script again;" >&2
	echo "every step can be repeated safely." >&2
	exit 1
}

echo
echo "=== Display driver and touch ==="
if ! run sh "$DISPLAY_DIR/install.sh" --lane="$LANES" --bist="$BIST_VALUE" --rotation="$ROTATION"; then
	stopped "display driver"
fi

echo
echo "=== Camera ($CAMERA_NAME) ==="
# Switching from the OV5647 to the IMX219: the IMX219 driver is part of the kernel, so the
# OV5647 module that an earlier run installed is no longer needed.
OV5647_KO="/lib/modules/$KVER/updates/ov5647.ko"
if [ "$CAMERA" = imx219 ] && [ -f "$OV5647_KO" ]; then
	echo "removing the OV5647 module installed by an earlier run"
	run rm -f "$OV5647_KO" || stopped "removing the OV5647 module"
	run depmod -a "$KVER" || stopped "depmod"
fi
if ! run sh "$CAMERA_DIR/install.sh"; then
	stopped "camera"
fi

if [ "$AUDIO" = yes ]; then
	echo
	echo "=== Audio fixes ==="
	# The fixes live in the desktop user's home (PipeWire and WirePlumber run per user), so they
	# run as the user who started sudo, or as "arduino" when this was started from a root shell.
	AUDIO_USER="${SUDO_USER:-}"
	if [ -z "$AUDIO_USER" ] || [ "$AUDIO_USER" = root ]; then
		AUDIO_USER=arduino
	fi
	if [ "$DRY_RUN" != 1 ] && ! id "$AUDIO_USER" >/dev/null 2>&1; then
		echo "the user $AUDIO_USER does not exist; the audio fixes belong to the desktop user" >&2
		stopped "audio fixes"
	fi
	# First the system part: put the audio DSP firmware into the initramfs (needs root, so it
	# cannot be part of the per-user script below). It does nothing when the kernel needs no help.
	if ! run sh "$AUDIO_DIR/adsp-firmware.sh"; then
		stopped "audio DSP firmware"
	fi
	echo "for the desktop user: $AUDIO_USER"
	if ! run runuser -u "$AUDIO_USER" -- sh "$AUDIO_DIR/install.sh"; then
		stopped "audio fixes"
	fi
fi

if [ "$DRY_RUN" = 1 ]; then
	echo "+ (would save the settings to $CONF)"
else
	{
		echo "# Written by install.sh. These are offered as the defaults the next time it runs."
		echo "DEF_ROTATION=$ROTATION"
		echo "DEF_LANES=$LANES"
		echo "DEF_BIST=$BIST"
		echo "DEF_CAMERA=$CAMERA"
		echo "DEF_AUDIO=$AUDIO"
	} > "$CONF.new"
	mv "$CONF.new" "$CONF"
fi

# ---- done -------------------------------------------------------------------------------------
echo
echo "=============================================================="
echo "Installation finished."
echo "  Display rotation $ROTATION, $LANES lanes, test pattern $BIST, camera $CAMERA_NAME, audio $AUDIO_TEXT."
echo
echo "You can run this script again at any time to change these settings:"
echo "  sudo sh $SELF"
echo "The settings used now are offered as the defaults, so just press Enter to keep a value."
echo "=============================================================="

case "$REBOOT" in
yes) DO_REBOOT=1 ;;
no) DO_REBOOT=0 ;;
*)
	echo
	echo "The new settings only take effect after a reboot."
	printf 'Reboot now? [y/N]: '
	read -r ANSWER || ANSWER=n
	case "$ANSWER" in
	y|Y|yes|YES|Yes) DO_REBOOT=1 ;;
	*) DO_REBOOT=0 ;;
	esac
	;;
esac

if [ "$DO_REBOOT" = 1 ]; then
	if [ "$DRY_RUN" = 1 ]; then
		echo "(dry run: would reboot now)"
	else
		echo "Rebooting..."
		sync
		reboot
	fi
else
	echo
	echo "Not rebooting. The settings take effect after the next reboot. When you are ready, run:"
	echo "  sudo reboot"
fi
