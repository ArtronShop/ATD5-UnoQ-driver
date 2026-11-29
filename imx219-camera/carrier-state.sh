# Sourced by install.sh and rollback.sh (expects $HERE to be set).
#
# App Lab (arduino-app-cli) only counts a CSI camera that is enabled on a "carrier" in
# arduino-linux-config's state: `arduino-linux-config carrier show` must list a camera, otherwise
# an app that needs a camera stops with "no camera device found".
#
# This camera is wired by hand and already described by our own device tree overlay, so the
# state is recorded directly instead of running `arduino-linux-config carrier enable`. That
# command would replace the whole device tree with Arduino's stock carrier overlays, which
# expect a PCA9555 that is not on this board. media-carrier.json.in is the state file that the
# tool itself writes, with camera0 set to type1-2lanes in both "current" and "next".
# ("created_at" is the kernel boot_id at the time of writing.)

STATE_DIR="${STATE_DIR:-/var/lib/arduino-linux-config/status}"
STATE="$STATE_DIR/media-carrier.json"
BACKUP_DIR="${BACKUP_DIR:-/home/arduino/dtb-backup}"

carrier_state_install() {
	if ! command -v arduino-linux-config >/dev/null 2>&1; then
		echo "arduino-linux-config is not installed; skipping the App Lab carrier state"
		return 0
	fi
	mkdir -p "$STATE_DIR" "$BACKUP_DIR"
	# Keep whatever state existed before our first install, once.
	if [ ! -e "$BACKUP_DIR/media-carrier.state-saved" ]; then
		[ ! -f "$STATE" ] || cp -p "$STATE" "$BACKUP_DIR/media-carrier.json.orig"
		touch "$BACKUP_DIR/media-carrier.state-saved"
	fi
	sed "s/@BOOT_ID@/$(cat /proc/sys/kernel/random/boot_id)/g" "$HERE/media-carrier.json.in" > "$STATE.new"
	mv "$STATE.new" "$STATE"
	echo "App Lab carrier state: media-carrier camera0=type1-2lanes (no overlay applied)"
}

carrier_state_remove() {
	if [ -f "$BACKUP_DIR/media-carrier.json.orig" ]; then
		cp -p "$BACKUP_DIR/media-carrier.json.orig" "$STATE.new"
		mv "$STATE.new" "$STATE"
	else
		rm -f "$STATE"
	fi
	rm -f "$BACKUP_DIR/media-carrier.json.orig" "$BACKUP_DIR/media-carrier.state-saved"
}
