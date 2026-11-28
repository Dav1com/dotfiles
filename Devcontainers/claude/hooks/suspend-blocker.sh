#!/bin/sh
# Claude Code hook: keep the host from suspending while Claude works on a turn.
#   suspend-blocker.sh acquire   (UserPromptSubmit)
#   suspend-blocker.sh release   (Stop, SessionEnd, Notification:idle_prompt)
#
# The blocker is held by a background `suspend-blocker run`, a non-persistent
# blocker on the host's cl.davicom.SuspendBlocker (reached through the filtered
# D-Bus proxy). If the holder dies (released here, Claude exits, container
# stops) its bus connection closes and the host daemon frees the blocker itself.
#
# Interrupting a turn with Esc runs no hook (Stop is skipped, and idle_prompt
# doesn't follow an interrupt), so the holder also watches the session
# transcript and lets go once Claude records "[Request interrupted by user]".
#
# Never prints anything: UserPromptSubmit stdout would be added to Claude's context.
exec >/dev/null 2>&1

# Run by the holder: wait while Claude (pid $2) is alive and the transcript ($3)
# has no interrupt after byte offset $4, i.e. in what this turn appended.
if [ "$1" = watch ]; then
	cpid=$2 transcript=$3 offset=$4
	while kill -0 "$cpid"; do
		# grep is a cheap prefilter; jq only counts the harness's own entry, not
		# the phrase quoted inside a tool result or a request log.
		if [ -f "$transcript" ] &&
			tail -c +"$((offset + 1))" "$transcript" | grep -qF '[Request interrupted by user' &&
			tail -c +"$((offset + 1))" "$transcript" | jq -enR '
				any(inputs | fromjson? | select(.type == "user");
					has("interruptedMessageId")
					or any(.message.content[]?; .type? == "text"
					       and ((.text // "") | startswith("[Request interrupted by user"))))'
		then
			exit 0
		fi
		sleep 5
	done
	exit 0
fi

[ -n "$DBUS_SESSION_BUS_ADDRESS" ] || exit 0
command -v suspend-blocker || exit 0
command -v jq || exit 0

input=$(cat)
session=$(printf '%s' "$input" | jq -r '.session_id // empty')
[ -n "$session" ] || session=default
transcript=$(printf '%s' "$input" | jq -r '.transcript_path // empty')
state_dir="${XDG_RUNTIME_DIR:-/tmp}/claude-suspend-blocker-$(id -u)"
pid_file="$state_dir/$session.pid"

# PID in $pid_file, if it is still our holder (guards against PID reuse).
holder_pid() {
	pid=$(cat "$pid_file" 2>/dev/null) || return 1
	case "$pid" in '' | *[!0-9]*) return 1 ;; esac
	tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null | grep -q suspend-blocker || return 1
	echo "$pid"
}

# Nearest ancestor named claude (the hook may run under an intermediate shell),
# else our parent.
claude_pid() {
	pid=$$
	while [ "$pid" -gt 1 ] 2>/dev/null; do
		pid=$(awk '/^PPid:/ {print $2}' "/proc/$pid/status" 2>/dev/null) || break
		[ "$(cat "/proc/$pid/comm" 2>/dev/null)" = claude ] && { echo "$pid"; return; }
	done
	echo "$PPID"
}

case "$1" in
acquire)
	holder_pid && exit 0
	mkdir -p "$state_dir"
	cpid=$(claude_pid)
	# Only what this turn appends counts, so an earlier interrupt doesn't end it.
	offset=$(wc -c <"$transcript" 2>/dev/null) || offset=0
	# setsid: own process group, so release can kill the holder and its loop together.
	setsid suspend-blocker run "Claude Code ($(uname -n))" -- \
		sh "$0" watch "$cpid" "$transcript" "${offset:-0}" \
		</dev/null &
	echo $! >"$pid_file"
	;;
release)
	if pid=$(holder_pid); then
		kill -TERM -- "-$pid" || kill -TERM "$pid"
	fi
	rm -f "$pid_file"
	;;
esac
exit 0
