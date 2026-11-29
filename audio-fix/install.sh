#!/bin/sh
# Audio fixes for the UNO Q add-on board. Run it as the desktop user (arduino), without sudo:
#
#   sh audio-fix/install.sh
#
# (The install.sh one folder up runs it for you, as that user, when you confirm the audio step.)
# Everything is written inside that user's home directory; no system file is changed.
#
# It fixes two problems of the stock image:
#
# 1. Sound output is very quiet on the desktop (Chromium, pw-play) while `aplay` is loud.
#    PipeWire opens the sound card as 24-bit (S24_LE), which comes out much quieter on this
#    board's codec path than 16-bit (S16_LE). A WirePlumber rule forces S16LE.
#      ~/.config/wireplumber/wireplumber.conf.d/51-imola-audio-format.conf
#
# 2. The microphone is never found: applications see no input device, recordings are silent.
#    The sound card's UCM profile (the file that tells the audio server which controls to switch
#    on for each device) lists a "Mic Jack" control for the headset microphone. That control is
#    the headset-microphone detect signal, and this board does not use microphone detect, so it
#    never turns on; without it the audio server treats the microphone as "not plugged in"
#    (route "[In] Headset" is "not available") and never enables the capture path.
#    The fix builds a private UCM tree and points WirePlumber at it. The tree is made of symbolic
#    links to the system files, except the file that holds the Mic Jack line, which is a real
#    copy with that line commented out (so every other UCM file still follows system updates):
#      ~/.local/share/ucm2-imola/                                       (the private tree)
#      ~/.config/systemd/user/wireplumber.service.d/imola-mic.conf      (sets ALSA_CONFIG_UCM2)
#    The file names are the ones used by board-setup/microphone.sh of the atd5-unoq-full-demo
#    project, so either script can be used and either one's removal cleans up after both.
#    A second WirePlumber rule forces S16LE on the capture side as well:
#      ~/.config/wireplumber/wireplumber.conf.d/52-imola-mic-format.conf
#    Newer UCM packages from Arduino already have the line commented out. In that case there is
#    nothing to override, no tree is made, and a tree left by an earlier run is removed so that
#    later package updates are not hidden by it. After a system update that changes the edited
#    file, run this script again (the edited copy does not follow updates).
#
# Safe to run again (it rebuilds the private tree from the current system UCM files). rollback.sh removes
# everything this script created.
#
# For testing off the board, these can be set in the environment:
#   AUDIO_HOME   home directory to write into (default: the home of the user running this)
#   UCM_SYSTEM   UCM tree to read (default /usr/share/alsa/ucm2)
set -eu

HOME_DIR="${AUDIO_HOME:-$(getent passwd "$(id -un)" | cut -d: -f6)}"
[ -n "$HOME_DIR" ] && [ -d "$HOME_DIR" ] || { echo "cannot find the home directory of $(id -un)" >&2; exit 1; }
UCM_SYSTEM="${UCM_SYSTEM:-/usr/share/alsa/ucm2}"
UCM_BOARD_DIR=Qualcomm/qcm2290

UCM_COPY="$HOME_DIR/.local/share/ucm2-imola"
WP_DIR="$HOME_DIR/.config/wireplumber/wireplumber.conf.d"
DROPIN_DIR="$HOME_DIR/.config/systemd/user/wireplumber.service.d"
DROPIN="$DROPIN_DIR/imola-mic.conf"
MIC_JACK_ACTIVE='^[[:space:]]*JackControl[[:space:]]+"Mic Jack"'

# write_rule FILE NODE_NAME_PATTERN: a WirePlumber rule that forces 16-bit on the matching nodes.
# "~" in the pattern means a wildcard match; the file is written next to its place, then renamed.
write_rule() {
	cat > "$1.new" <<EOF
monitor.alsa.rules = [
  {
    matches = [
      {
        node.name = "$2"
      }
    ]
    actions = {
      update-props = {
        audio.format = "S16LE"
      }
    }
  }
]
EOF
	mv "$1.new" "$1"
}

echo "audio fixes for user $(id -un) (home $HOME_DIR)"

# ---- 1. sound output and capture format ---------------------------------------------------------
mkdir -p "$WP_DIR"
write_rule "$WP_DIR/51-imola-audio-format.conf" "~alsa_output.platform-sound.*"
write_rule "$WP_DIR/52-imola-mic-format.conf" "~alsa_input.platform-sound.*"
echo "  output: forced 16-bit (51-imola-audio-format.conf); capture: forced 16-bit (52-imola-mic-format.conf)"

# ---- 2. microphone: ignore the headset-microphone detect control --------------------------------
ACTIVE="$(grep -rlE "$MIC_JACK_ACTIVE" "$UCM_SYSTEM/$UCM_BOARD_DIR" 2>/dev/null || true)"
if [ -n "$ACTIVE" ]; then
	# cp -s makes symbolic links and needs an absolute source path.
	UCM_ABS="$(cd "$UCM_SYSTEM" && pwd)"
	rm -rf "$UCM_COPY"
	mkdir -p "$UCM_COPY"
	cp -rs "$UCM_ABS/." "$UCM_COPY/"
	for file in $ACTIVE; do
		rel="${file#"$UCM_SYSTEM"/}"
		# Replace the link by a real copy of the file, then edit the copy.
		rm -f "$UCM_COPY/$rel"
		cp "$UCM_SYSTEM/$rel" "$UCM_COPY/$rel"
		sed -i -E 's/^([[:space:]]*)(JackControl[[:space:]]+"Mic Jack")/\1#\2/' "$UCM_COPY/$rel"
		echo "  microphone: commented out the Mic Jack line in $rel (links to the system files for the rest)"
	done
	mkdir -p "$DROPIN_DIR"
	# %h is the user's home directory in a systemd user unit.
	printf '[Service]\nEnvironment=ALSA_CONFIG_UCM2=%%h/.local/share/ucm2-imola\n' > "$DROPIN"
else
	echo "  microphone: the system UCM files have no active Mic Jack line, nothing to override"
	rm -rf "$UCM_COPY"
	rm -f "$DROPIN"
fi

# ---- 3. make the running audio server read the new settings -------------------------------------
# Needs this user's desktop session (user systemd). Without one, the settings apply the next time
# WirePlumber starts, for example after a reboot.
if command -v systemctl >/dev/null 2>&1; then
	XDG_RUNTIME_DIR="/run/user/$(id -u)"
	export XDG_RUNTIME_DIR
	if systemctl --user daemon-reload 2>/dev/null && systemctl --user restart wireplumber 2>/dev/null; then
		echo "  WirePlumber restarted: the fixes are active now"
	else
		echo "  WirePlumber was not restarted (no desktop session for this user?); the fixes apply the next time it starts, for example after a reboot"
	fi
fi
echo "audio fixes installed. To undo: sh $(cd "$(dirname "$0")" && pwd)/rollback.sh"
