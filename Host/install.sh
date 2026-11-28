#!/usr/bin/env bash
# Host installer: copies the scripts in Host/ to ~/.local/bin and renders the
# systemd user unit templates in Host/systemd/ into ~/.config/systemd/user/.
#
# Anything already installed is skipped unless --update is given, in which case
# it is replaced (a symlink is replaced by the copy, its target is left alone).
#
# Unit templates may use these placeholders:
#   @BIN_DIR@   where the scripts are installed (~/.local/bin)
#
# Usage: install.sh [--update] [-n|--dry-run]
set -euo pipefail

HOST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="$HOME/.local/bin"
UNIT_SRC="$HOST_DIR/systemd"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"

UPDATE=0
DRY_RUN=0
for arg in "$@"; do
	case "$arg" in
		--update) UPDATE=1 ;;
		-n | --dry-run) DRY_RUN=1 ;;
		-h | --help)
			sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
			exit 0
			;;
		*)
			echo "Unknown option: $arg (see --help)" >&2
			exit 1
			;;
	esac
done

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
run() {
	if [[ $DRY_RUN -eq 1 ]]; then
		printf '    [dry-run] %s\n' "$*"
	else
		"$@"
	fi
}

# Whether $1 should be (re)written; logs why when it isn't.
should_install() {
	local target="$1"
	if [[ -e "$target" || -L "$target" ]]; then
		if [[ $UPDATE -eq 0 ]]; then
			log "Skipping $target (exists; use --update to replace)"
			return 1
		fi
		log "Updating $target"
	else
		log "Installing $target"
	fi
}

# --- Scripts ------------------------------------------------------------------
# Every executable file directly in Host/, except this installer.
install_scripts() {
	local src name target
	run mkdir -p "$BIN_DIR"
	for src in "$HOST_DIR"/*; do
		name="$(basename "$src")"
		[[ -f "$src" && -x "$src" && "$name" != install.sh ]] || continue
		target="$BIN_DIR/$name"
		should_install "$target" || continue
		# rm first: cp onto a symlink would overwrite whatever it points at
		run rm -f "$target"
		run cp "$src" "$target"
		run chmod 755 "$target"
	done
}

# --- systemd units ------------------------------------------------------------
INSTALLED_UNITS=()

install_units() {
	local src name target
	[[ -d "$UNIT_SRC" ]] || return 0
	run mkdir -p "$UNIT_DIR"
	for src in "$UNIT_SRC"/*; do
		[[ -f "$src" ]] || continue
		name="$(basename "$src")"
		target="$UNIT_DIR/$name"
		should_install "$target" || continue
		if [[ $DRY_RUN -eq 1 ]]; then
			printf '    [dry-run] render %s -> %s\n' "$src" "$target"
		else
			rm -f "$target"
			# Drop the template's leading comment lines, then fill in the placeholders
			sed -e '0,/^[^#]/{/^#/d}' -e "s|@BIN_DIR@|$BIN_DIR|g" "$src" >"$target"
		fi
		INSTALLED_UNITS+=("$name")
	done
}

# Reload systemd and enable the units that were written (enabling is idempotent;
# nothing is started, so a running service keeps its old version until restarted).
enable_units() {
	[[ ${#INSTALLED_UNITS[@]} -gt 0 ]] || return 0
	if ! systemctl --user show-environment >/dev/null 2>&1; then
		log "Warning: no systemd user session; enable these yourself: ${INSTALLED_UNITS[*]}"
		return
	fi
	log "Reloading systemd and enabling: ${INSTALLED_UNITS[*]}"
	run systemctl --user daemon-reload
	run systemctl --user enable "${INSTALLED_UNITS[@]}"
	if [[ $UPDATE -eq 1 ]]; then
		log "Restart updated services to pick up changes: systemctl --user restart ${INSTALLED_UNITS[*]}"
	fi
}

main() {
	install_scripts
	install_units
	enable_units
	case ":$PATH:" in
		*":$BIN_DIR:"*) ;;
		*) log "Warning: $BIN_DIR is not on PATH" ;;
	esac
	log "Done. The SELinux module is installed separately (needs root):"
	printf '    sudo semodule -i %s /usr/share/udica/templates/{base_container,net_container}.cil\n' \
		"$HOST_DIR/devcontainer.cil"
}

main "$@"
