#!/usr/bin/env bash
# claude-box — refresh Claude Code to the latest release inside the box.
#
# The image pins a baseline at BUILD time; this is what moves it forward at RUN
# time. `entrypoint.sh` calls it automatically when a start actually launches
# `claude`; from a `./claude-box shell` you can run `claude-box-update` by hand.
#
# BEST-EFFORT: the update needs network egress, and the box is routinely started
# offline or behind a VPN that has dropped egress (see the README's networking
# note). Any failure warns and still exits 0 — it must never block
# you from using the version already installed.
set -uo pipefail

echo "claude-box: updating Claude Code to latest…" >&2
# --allow-build lets claude-code's postinstall fetch its platform binary.
#
# --store-dir: install from the IMAGE's own pnpm store (on the container fs,
# reset on every start, already holding the build-time Claude Code), NOT the
# shared store on the workspace bind-mount that ~/.npmrc points everything else
# at. That shared store is box-writable and persists, and pnpm caches the result
# of the postinstall there (the native binary) without checking it against the
# registry: a session or any repo's install script could replace it, and every
# later start would run that copy — one free to ignore the managed settings.
# The cost: a start that finds a newer release downloads it again.
if pnpm add -g --store-dir="${PNPM_HOME:-/root/.local/share/pnpm}/store" \
     --allow-build=@anthropic-ai/claude-code \
     @anthropic-ai/claude-code@latest >&2; then
  echo "claude-box: Claude Code is $(claude --version 2>/dev/null || echo '(version unknown)')" >&2
else
  echo "claude-box: update failed (offline?) — using the version already installed." >&2
fi
