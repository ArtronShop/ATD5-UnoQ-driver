#!/bin/sh
# Undo audio-fix/install.sh. Run it as the same desktop user, without sudo:
#
#   sh audio-fix/rollback.sh
#
# Removes the two WirePlumber rules, the private UCM tree and the systemd drop-in, then restarts
# WirePlumber so the stock behaviour is back (24-bit output; microphone not found if the system
# UCM files still have the active Mic Jack line).
#
# AUDIO_HOME can be set in the environment to work on another home directory (testing).
set -eu

HOME_DIR="${AUDIO_HOME:-$(getent passwd "$(id -un)" | cut -d: -f6)}"
[ -n "$HOME_DIR" ] && [ -d "$HOME_DIR" ] || { echo "cannot find the home directory of $(id -un)" >&2; exit 1; }

rm -f "$HOME_DIR/.config/wireplumber/wireplumber.conf.d/51-imola-audio-format.conf" \
	"$HOME_DIR/.config/wireplumber/wireplumber.conf.d/52-imola-mic-format.conf" \
	"$HOME_DIR/.config/systemd/user/wireplumber.service.d/imola-mic.conf"
rm -rf "$HOME_DIR/.local/share/ucm2-imola"

if command -v systemctl >/dev/null 2>&1; then
	XDG_RUNTIME_DIR="/run/user/$(id -u)"
	export XDG_RUNTIME_DIR
	if systemctl --user daemon-reload 2>/dev/null && systemctl --user restart wireplumber 2>/dev/null; then
		echo "WirePlumber restarted"
	else
		echo "WirePlumber was not restarted (no desktop session for this user?); the stock settings apply the next time it starts"
	fi
fi
echo "audio fixes removed"
