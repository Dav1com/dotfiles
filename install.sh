#!/usr/bin/env bash
# Devcontainer dotfiles installer: fish (as the interactive shell), Claude Code
# CLI, and Helix (with grammars).
#
# Devcontainers run install.sh from the dotfiles repo automatically.
# Override the Helix release with HELIX_VERSION=25.07.1 ./install.sh
set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Config files installed into devcontainers live under Devcontainers/.
CONFIG_DIR="$DOTFILES_DIR/Devcontainers"
LOCAL_BIN="$HOME/.local/bin"
HELIX_DIR="$HOME/.local/lib/helix"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }

if [ "$(id -u)" -eq 0 ]; then
	SUDO=""
elif command -v sudo >/dev/null 2>&1; then
	SUDO="sudo"
else
	echo "Need root or sudo to install packages" >&2
	exit 1
fi

# --- System packages ----------------------------------------------------------
# fish, plus what Helix needs to fetch (git) and build (C/C++ compiler) grammars,
# gdbus + jq for the Claude notification hook, and python3 + PyGObject for
# suspend-blocker (keeps the host awake while Claude works) and clipboard-bridge
# (wl-copy to the host clipboard).
install_packages() {
	if command -v apt-get >/dev/null 2>&1; then
		export DEBIAN_FRONTEND=noninteractive
		$SUDO apt-get update
		$SUDO apt-get install -y --no-install-recommends \
			fish git curl ca-certificates xz-utils tar build-essential \
			libglib2.0-bin jq python3 python3-gi
	elif command -v dnf >/dev/null 2>&1; then
		$SUDO dnf install -y fish git curl ca-certificates xz tar gcc gcc-c++ \
			glib2 jq python3 python3-gobject
	elif command -v apk >/dev/null 2>&1; then
		# musl: the upstream Helix tarball is glibc-only, so use Alpine's package.
		# helix-tree-sitter-vendor provides the runtime queries Alpine splits out.
		# libgcc/libstdc++/ripgrep are required by Claude Code's native build.
		$SUDO apk add --no-cache fish git curl ca-certificates bash build-base \
			libgcc libstdc++ ripgrep helix helix-tree-sitter-vendor glib jq \
			python3 py3-gobject3
	elif command -v pacman >/dev/null 2>&1; then
		$SUDO pacman -Sy --noconfirm --needed fish git curl ca-certificates xz tar base-devel \
			glib2 jq python python-gobject
	else
		echo "Unsupported package manager" >&2
		exit 1
	fi
}

# --- Claude Code --------------------------------------------------------------
install_claude() {
	if command -v claude >/dev/null 2>&1; then
		log "Claude Code already installed"
		return
	fi
	log "Installing Claude Code"
	curl -fsSL https://claude.ai/install.sh | bash
}

# --- Helix --------------------------------------------------------------------
install_helix() {
	if command -v hx >/dev/null 2>&1; then
		log "Helix already installed"
		return
	fi

	local arch
	case "$(uname -m)" in
		x86_64 | amd64) arch="x86_64" ;;
		aarch64 | arm64) arch="aarch64" ;;
		*)
			echo "Unsupported architecture for Helix: $(uname -m)" >&2
			exit 1
			;;
	esac

	local version="${HELIX_VERSION:-}"
	if [ -z "$version" ]; then
		# /releases/latest redirects to /releases/tag/<version>
		version="$(curl -fsSLI -o /dev/null -w '%{url_effective}' \
			https://github.com/helix-editor/helix/releases/latest)"
		version="${version##*/}"
	fi

	log "Installing Helix $version ($arch)"
	local tmp
	tmp="$(mktemp -d)"
	curl -fsSL -o "$tmp/helix.tar.xz" \
		"https://github.com/helix-editor/helix/releases/download/${version}/helix-${version}-${arch}-linux.tar.xz"
	tar -xJf "$tmp/helix.tar.xz" -C "$tmp"

	rm -rf "$HELIX_DIR"
	mkdir -p "$(dirname "$HELIX_DIR")" "$LOCAL_BIN"
	mv "$tmp/helix-${version}-${arch}-linux" "$HELIX_DIR"
	rm -rf "$tmp"

	# hx finds runtime/ next to its resolved executable, so a symlink is enough.
	ln -sf "$HELIX_DIR/hx" "$LOCAL_BIN/hx"
}

# --- Config files -------------------------------------------------------------
# Symlink a repo file into $HOME, backing up any real file already there.
link_file() {
	local source="$CONFIG_DIR/$1" target="$2"
	mkdir -p "$(dirname "$target")"
	if [ -e "$target" ] && [ ! -L "$target" ]; then
		mv "$target" "$target.bak"
	fi
	ln -sfn "$source" "$target"
}

link_configs() {
	# languages.toml restricts which grammars get fetched/built, so it must be
	# in place before build_helix_grammars runs.
	link_file helix/languages.toml "$HOME/.config/helix/languages.toml"
	link_file helix/config.toml "$HOME/.config/helix/config.toml"
	link_file fish/conf.d/local-bin.fish "$HOME/.config/fish/conf.d/local-bin.fish"
	link_file fish/conf.d/dbus-notifications.fish "$HOME/.config/fish/conf.d/dbus-notifications.fish"
	link_file fish/conf.d/env.fish "$HOME/.config/fish/conf.d/env.fish"
	# The host's script doubles as the client; Claude's suspend-blocker hook runs it
	mkdir -p "$LOCAL_BIN"
	ln -sfn "$DOTFILES_DIR/Host/suspend-blocker" "$LOCAL_BIN/suspend-blocker"
	# Same for clipboard-bridge: linked as wl-copy, it sends copies to the host clipboard
	ln -sfn "$DOTFILES_DIR/Host/clipboard-bridge" "$LOCAL_BIN/wl-copy"
}

# Set just the identity keys so the rest of any copied-in ~/.gitconfig is kept.
configure_git() {
	log "Configuring git user"
	git config --global user.name "Dav1com"
	git config --global user.email "42521812+Dav1com@users.noreply.github.com"
}

# Merge into settings.json rather than linking a repo copy, since Claude writes
# to it (e.g. /config, permission approvals) and that shouldn't dirty the repo.
configure_claude() {
	local dir="$HOME/.claude"
	local settings="$dir/settings.json"
	local notify_cmd='sh "$HOME/.claude/hooks/notify.sh"'
	local blocker_cmd='sh "$HOME/.claude/hooks/suspend-blocker.sh"'
	local hook
	mkdir -p "$dir/hooks"

	for hook in notify.sh suspend-blocker.sh; do
		if [ ! -e "$dir/hooks/$hook" ]; then
			cp "$CONFIG_DIR/claude/hooks/$hook" "$dir/hooks/$hook"
		fi
	done

	# Linked so edits in the repo reach every container; a CLAUDE.md of my own is kept
	if [ ! -e "$dir/CLAUDE.md" ] || [ -L "$dir/CLAUDE.md" ]; then
		ln -sfn "$CONFIG_DIR/claude/CLAUDE.md" "$dir/CLAUDE.md"
	fi

	[ -s "$settings" ] || echo '{}' >"$settings"
	local merged
	# Desktop notifications go through the host's filtered D-Bus proxy; empty
	# attribution strings stop Claude adding co-author trailers to commits/PRs;
	# remoteControlAtStartup makes every session remote controllable (it's only
	# honored in user settings, not project/local ones). The suspend blocker is
	# held from prompt submit until Claude stops, the session ends, or the prompt
	# sits idle; turns interrupted with Esc run no hook, so the hook itself watches
	# the transcript for the interrupt. Claude only copies with wl-copy (our
	# clipboard-bridge shim) when WAYLAND_DISPLAY is set, and falls back to OSC 52
	# otherwise, so it gets a placeholder that points at no real socket. Effort
	# defaults to high. A value that is already set is kept, so an effort picked
	# with /model or /effort sticks.
	if ! merged="$(jq --arg notify "$notify_cmd" --arg blocker "$blocker_cmd" '
		# Add a command hook to an event unless that exact command is already there
		def add_hook($event; $matcher; $cmd):
			if any(.hooks[$event][]?.hooks[]?; .command == $cmd) then .
			else .hooks[$event] += [
				(if $matcher then {matcher: $matcher} else {} end)
				+ {hooks: [{type: "command", command: $cmd}]}]
			end;
		.attribution = ((.attribution // {}) + {commit: "", pr: ""})
		| .remoteControlAtStartup = true
		| .env.WAYLAND_DISPLAY //= "clipboard-bridge"
		| .effortLevel //= "high"
		| add_hook("Notification"; null; $notify)
		| add_hook("UserPromptSubmit"; null; $blocker + " acquire")
		| add_hook("Stop"; null; $blocker + " release")
		| add_hook("SessionEnd"; null; $blocker + " release")
		| add_hook("Notification"; "idle_prompt"; $blocker + " release")
		' "$settings")"; then
		log "Warning: $settings isn't valid JSON, leaving it alone"
		return
	fi
	log "Configuring Claude Code settings"
	printf '%s\n' "$merged" >"$settings"
}

# Append to the image's existing rc files rather than replacing them, so any
# setup the devcontainer image ships with is kept.
# env.sh must come before start-fish.sh, which execs fish. Any earlier hook is
# removed first (including ones pointing at the old pre-Devcontainers/ path),
# so reruns keep that order and don't duplicate lines.
hook_into_rc_files() {
	local marker="# dotfiles: terminal env, then switch to fish"
	local rc rest
	for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
		if [ "$rc" = "$HOME/.zshrc" ] && ! command -v zsh >/dev/null 2>&1; then
			continue
		fi
		if [ -f "$rc" ]; then
			rest="$(grep -vF -e "$marker" -e "$CONFIG_DIR/shell/" -e "$DOTFILES_DIR/shell/" "$rc" || true)"
			printf '%s\n' "$rest" >"$rc"
		fi
		log "Hooking env and fish into $rc"
		printf '\n%s\n. "%s/shell/env.sh"\n. "%s/shell/start-fish.sh"\n' \
			"$marker" "$CONFIG_DIR" "$CONFIG_DIR" >>"$rc"
	done
}

# devcontainer-up mounts a podman volume here that every devcontainer shares,
# so grammars are only compiled by the first container per Helix version:
# fetch skips grammars already at their pinned revision, and build skips those
# whose .so is newer than their sources.
GRAMMAR_CACHE="/helix-grammars"

# Point ~/.config/helix/runtime/grammars (where hx --grammar fetch/build
# write) at this container's subdirectory of the shared volume, and print the
# lock file that guards it. Fails when there's no usable volume.
link_shared_grammars() {
	[ -d "$GRAMMAR_CACHE" ] && [ -w "$GRAMMAR_CACHE" ] || return 1
	local grammars="$HOME/.config/helix/runtime/grammars" libc=glibc key shared
	if ls /lib/ld-musl-*.so.1 >/dev/null 2>&1; then
		libc=musl
	fi
	# Each Helix release pins its own grammar revisions, and the .so files are
	# tied to the libc, so containers only share with ones that match all three.
	key="$(hx --version | awk '{print $2}')"
	key="${key:-unknown}-$(uname -m)-$libc"
	shared="$GRAMMAR_CACHE/$key"
	mkdir -p "$shared" "$(dirname "$grammars")"
	# Grammars this container already built locally (from an earlier install
	# without the volume) seed the cache; ones the cache already has are kept.
	if [ -d "$grammars" ] && [ ! -L "$grammars" ]; then
		cp -an "$grammars/." "$shared/" 2>/dev/null || true
		rm -rf "$grammars"
	fi
	ln -sfn "$shared" "$grammars"
	printf '%s\n' "$GRAMMAR_CACHE/$key.lock"
}

build_helix_grammars() {
	local lock
	if lock="$(link_shared_grammars)"; then
		log "Using the shared Helix grammar cache ${lock%.lock}"
	else
		lock=""
		log "No shared grammar cache at $GRAMMAR_CACHE, building grammars locally"
	fi
	(
		# Containers starting at the same time take turns, so they don't compile
		# into the same files; the later ones then find everything up to date.
		if [ -n "$lock" ] && command -v flock >/dev/null 2>&1 && exec 9>"$lock"; then
			if ! flock -n 9; then
				log "Waiting for another container to finish building grammars"
				flock 9 || log "Warning: couldn't lock $lock, building anyway"
			fi
		fi
		# A few upstream grammar repos occasionally vanish or go private; don't let
		# one bad grammar abort the install, and never block on a credential prompt.
		export GIT_TERMINAL_PROMPT=0
		log "Fetching Helix grammars"
		hx --grammar fetch || log "Warning: some grammars failed to fetch"
		log "Building Helix grammars"
		hx --grammar build || log "Warning: some grammars failed to build"
	)
}

main() {
	install_packages
	export PATH="$LOCAL_BIN:$PATH"
	install_claude
	install_helix
	link_configs
	configure_git
	configure_claude
	hook_into_rc_files
	build_helix_grammars
	log "Done. Open a new terminal to start fish."
}

main "$@"
