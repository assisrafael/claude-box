#!/usr/bin/env bash
# claude-box container entrypoint.
#
# Two jobs, in this order:
#   1. work out what we were actually asked to run, and
#   2. refresh Claude Code first — but ONLY when that command is `claude`.
#
# The order matters: a `./claude-box shell` should hand you a prompt now, not
# after a package install it has no use for. Explicit commands (bash, git, …)
# skip the refresh and print how to run it by hand.
#
# The refresh itself is best-effort and non-fatal; see update-claude.sh.
set -euo pipefail

# Runner args REPLACE the image CMD (`container run <img> --resume` → argv is
# just `--resume`), so a bare flag would arrive here as the command to exec and
# die with "exec: --: invalid option". Re-attach it to `claude`; a leading dash
# is the tell. `shell` and explicit commands ($1 = bash, claude, …) exec as-is.
if [ "$#" -eq 0 ]; then
  set -- claude
elif [ "${1#-}" != "$1" ]; then
  set -- claude "$@"
fi

# The runner mounts the host's customization folders over Claude Code's managed
# location READ-ONLY (see its "Host-side customization" note). If one is missing
# or writable — an older runner, a hand-typed `container run`, or a runtime that
# ignored `readonly` — a session could write managed config, so stop here.
# /proc/mounts lists the latest mount on a path last; fields are space-separated.
for d in /etc/claude-code/managed-settings.d /etc/claude-code/.claude; do
  opts="$(awk -v d="$d" '$2 == d { o = $4 } END { print o }' /proc/mounts)"
  case ",$opts," in
    *,ro,*) ;;
    *)
      echo "claude-box: $d is not a read-only mount (${opts:-not mounted}); refusing to start. Launch the box with ./claude-box." >&2
      exit 1
      ;;
  esac
done

# Git identity forwarded by the runner (see its "Git identity" note). Written
# at SYSTEM level — /etc/gitconfig on the ephemeral container fs — so a repo's
# own user.name/user.email still overrides it. Non-fatal, like the refresh.
for kv in "user.name=${CLAUDE_BOX_GIT_NAME:-}" "user.email=${CLAUDE_BOX_GIT_EMAIL:-}"; do
  [ -n "${kv#*=}" ] || continue
  git config --system "${kv%%=*}" "${kv#*=}" \
    || echo "claude-box: could not set git ${kv%%=*}." >&2
done

# Set CLAUDE_BOX_SKIP_UPDATE=1 to skip the refresh for `claude` too (fast
# offline start). Always exits 0, so a failed update never stops the handoff.
if [ "$1" != "claude" ]; then
  echo "claude-box: starting '$1' — skipping the Claude Code refresh (run 'claude-box-update' for it)." >&2
elif [ "${CLAUDE_BOX_SKIP_UPDATE:-}" != "1" ]; then
  claude-box-update
fi

exec "$@"
