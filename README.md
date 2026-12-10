# claude-box

Run the **Claude Code CLI inside an Apple `container` sandbox** (macOS 26, Apple
Silicon). The agent's filesystem and network reach stay off the host; credentials
are issued for the box, never your host's own.

Requires macOS 26 + Apple Silicon, the `container` CLI, `jq`, and Rosetta
(`softwareupdate --install-rosetta`) for the buildkit VM.

## Files

- **`claude-box`**: the runner. Starts the daemon, writes the policy, mounts the
  workspace, wires credentials, launches `claude`.
- **`Dockerfile`**: the image `claude-box:latest`: Debian, `git`, `gh` (+
  `gh-stack`), `ripgrep`, `jq`, `python3`, `pre-commit`, Rust 1.91.1 (stable, pinned; `rustfmt` and `clippy`), Node and
  pnpm via Vite+, Claude Code, and [git-config](#git-and-gh-settings).
- **`entrypoint.sh`**: checks the policy mounts are read-only, sets the git
  identity, refreshes Claude Code, then execs the command.
- **`update-claude.sh`**: the refresh, installed as `claude-box-update`.
- **`defaults.example.json`**: seeds `defaults.json` on first run.
- **`registries.npmrc.example`**: template for [private scopes](#private-registries).

## Usage

```sh
./claude-box build            # build (or rebuild) the image
./claude-box [dir] [args]     # run claude on dir (default: current dir); args go to claude
./claude-box [dir] shell      # bash inside the box
./claude-box init [dir]       # create/replace the per-folder config (interview)
./claude-box --publish PORT …  # publish PORT on 127.0.0.1 only (run and bg)
./claude-box bg [dir] <cmd>   # run <cmd> in the box in the background, no terminal needed
./claude-box stop             # stop the container daemon
./claude-box install [dir]    # link claude-box and claude-box-update into dir (default ~/.local/bin)
./claude-box uninstall [dir]  # remove those links (only ones pointing to this clone)
```

`install` lets you run `claude-box` from any folder. It symlinks `claude-box` and
`claude-box-update` into `dir` (default `~/.local/bin`); the script finds its
support files next to the real file, not the link. It refuses a clone inside the
box-only root, warns when `dir` is not on your `PATH` (and what to add), leaves a
link that already points here alone, and asks before replacing any other file.
`uninstall` removes only links that point to this clone. Nothing is written
outside `dir`.

`bg` runs the same command detached, with no terminal, and appends its output to
`~/.config/claude-box/logs/<folder>.log` (host-only, never mounted). Use it for
long jobs such as a task dispatcher:
`./claude-box bg ~/ai-workspace/ai-works node dispatcher/dispatch.mjs run`.
The box gets a terminal (`-it`) only when you have one.

`dir` must be inside the workspace root. To target a directory literally named
`build`, `init`, `install` or `stop`, write `./build` etc.

Host environment variables are **not** passed in. The runner forwards only the
box's `GH_TOKEN`, your git name/email, and `CLAUDE_BOX_SKIP_UPDATE`.

## The workspace is box-only

The box works under one **workspace root** (default `~/ai-workspace`, set with
`workspace`). The whole root is mounted at `~/workspace` in the box and `claude`
starts in the target's subpath, so a project's `.claude/agents` load while
sibling clones stay reachable. (`/workspace` is a symlink to it, for absolute
paths baked into worktrees, agents and session history.)

**The host never runs git or project tooling inside the root.** The box can
write anything there, and the host would execute some of it the next time it
touches the repo: `.git/config` (`core.fsmonitor`, `core.hooksPath`,
`core.sshCommand`, …), `.git/hooks/*`, `Makefile`, `package.json` scripts. Git's
`safe.directory` doesn't help, since the bind mount makes files look host-owned.
Work crosses to the host only as commits: push from the box, fetch in a separate
host clone.

The runner enforces it:

- A target **outside the root** is refused, with no override.
- The runner refuses to run (`build` and `stop` too) from a clone **inside the
  root**, or with the config dir inside it. This check lives in a file the box
  could edit, so it only keeps you from running a clone the box can reach.

## Sub-workspaces

To isolate a group of repos, give them their own workspace root: a profile with
`workspace` set to a subfolder, e.g. `~/ai-workspace/sample-workspace`. Running
`./claude-box ~/ai-workspace/sample-workspace/sample-working-dir` then mounts
only `sample-workspace/` at `~/workspace` and starts in `sample-working-dir`;
siblings of `sample-workspace` stay invisible, and it gets its own
`.pnpm-store`. Answer the workspace question in `init` (the profile then covers
everything under it and is named after it), or write it by hand:

```json
{ "path": "~/ai-workspace/sample-workspace", "workspace": "~/ai-workspace/sample-workspace" }
```

Workspace-wide instructions: a `CLAUDE.md` in the workspace root is loaded
(Claude Code reads it from every parent of the working dir). The box can edit
that file. For instructions it must not change, or for per-workspace skills,
agents and rules, use the profile's read-only folder (see below).

## Configuration

Config lives on the host in `${XDG_CONFIG_HOME:-~/.config}/claude-box/`, which
the box can't reach, so a session can't loosen its own settings.

```
defaults.json          seeded from defaults.example.json on first run
folders/<name>.json    per-folder overrides, deep-merged over the defaults
folders/<name>.d/      this profile's own policy.d/ and claude/ (below)
policy.d/  claude/     read-only customization for every profile (below)
gh-token               optional box GitHub token (below)
```

**Which folder file applies:** the one whose `"path"` is the longest prefix of
the target dir, or the one named by `CLAUDE_BOX_PROFILE=<name>`. The runner
prints `claude-box: profile <name>.json` when one applies.

**First run in a folder:** with no match, the runner asks for the workspace
root, the folder (only for the default workspace), model, effort, entrypoint and
security preset, and saves `folders/<name>.json`, named after the folder it
covers (the workspace folder, for a sub-workspace). Press Enter for the defaults. `./claude-box init [dir]` runs it on demand. It is
skipped without a terminal, outside the workspace root, or when
`CLAUDE_BOX_PROFILE` or `CLAUDE_BOX_NO_INIT=1` is set. A file holding only
`path` stops the question from returning.

| Key | Meaning |
|-----|---------|
| `model`, `effort` | passed as `--model` / `--effort` when the entrypoint is `claude`, unless given on the command line |
| `workspace` | host workspace root (default `~/ai-workspace`) |
| `workdir` | start dir, relative to the workspace; used when no dir argument is given |
| `memory`, `cpus` | VM size for this profile (default `4G` / `2`); `CLAUDE_BOX_MEM` / `CLAUDE_BOX_CPUS` override it |
| `publish` | one port to publish on `127.0.0.1` (see "Publishing a port"); `--publish` / `CLAUDE_BOX_PUBLISH` override it |
| `user` | only `"root"` is supported |
| `entrypoint` | argv to run (default `["claude"]`). A non-flag first CLI arg replaces it (`bash`, `shell`); other args are appended |
| `security` | the managed policy, below. **Required**: no block, no start. `{"unrestricted": true}` replaces it with no policy |

### Policy

On every start the runner writes `security` to `50-claude-box.json`, adds the
`policy.d` drop-ins, and mounts the result **read-only** at
`/etc/claude-code/managed-settings.d`. The entrypoint refuses to start unless it
is read-only and non-empty. The default block:

```json
{
  "permissions": { "defaultMode": "auto", "disableBypassPermissionsMode": "disable" },
  "allowManagedHooksOnly": true,
  "allowManagedPermissionRulesOnly": true,
  "allowManagedMcpServersOnly": true,
  "allowedMcpServers": [
    { "serverUrl": "https://api.anthropic.com/v1/pages/mcp" },
    { "serverUrl": "https://mcp-proxy.anthropic.com/v1/mcp/*" }
  ]
}
```

- **`defaultMode: "auto"`, `disableBypassPermissionsMode`**: sessions start in
  auto mode and `--dangerously-skip-permissions` is unavailable.
- **`allowManagedHooksOnly`**: only hooks from this policy run. `/root/.claude`
  is writable from the box, so otherwise a session could plant a hook that every
  later session runs.
- **`allowManagedPermissionRulesOnly`**: allow/ask/deny rules from user or
  project settings, `--allowedTools` and non-managed skills are ignored. Otherwise
  a session could write `Bash(*)` to a persisted settings file. The cost: "don't
  ask again" doesn't stick; put rules you want in `policy.d`.
- **`allowManagedMcpServersOnly`**: only listed MCP servers connect. The two
  entries are claude.ai connectors, configured at claude.ai, which the box can't
  write to.

The policy sits at `/etc/claude-code`, outside every writable mount, so it
applies however `claude` starts, including by hand in `shell`. Memory files and
`CLAUDE.md` under `/root/.claude` can't be locked this way; for instructions the
box must not change, use `claude/` below.

### Read-only customization

Two host folders are mounted **read-only** (the mount is `readonly`, the box's
root lacks `CAP_SYS_ADMIN` to remount it, and the entrypoint checks):

| Host folder (in the config dir) | In the box | Put here |
|---|---|---|
| `policy.d/` | `/etc/claude-code/managed-settings.d` | `*.json` drop-ins: `permissions.allow` rules, `allowedMcpServers` entries, hooks |
| `claude/` | `/etc/claude-code/.claude` | `rules/*.md` (like `CLAUDE.md`), `skills/`, `agents/`, `commands/` |

Example `policy.d/60-mine.json`:

```json
{
  "permissions": { "allow": ["Bash(pnpm test:*)"] },
  "allowedMcpServers": [{ "serverName": "my-local-server" }]
}
```

- **Per profile:** the same `policy.d/` and `claude/` folders may also live in
  `folders/<name>.d/`, next to `folders/<name>.json`. They are layered over the
  global ones (the profile wins on the same file name), so one sub-workspace can
  have its own rules, skills, agents and allow rules.
- The folders are copied into a temporary directory that is mounted read-only,
  so the box sees only the merged result.
- Takes effect on the next start; no rebuild.
- Claude Code merges the folder **alphabetically, later wins**, and the base
  policy is `50-claude-box.json`. Name drop-ins `60-` or higher to be able to
  override it; that name itself is reserved.
- Drop-ins add rules and servers. They aren't meant to switch the lock-down off;
  check with `claude mcp list` that an unlisted server is still blocked.
- The config dir itself is never exposed (it holds the token). A folder inside
  the workspace or state dir, or one that contains the config dir, is refused.
- They apply to **every** session, so keep allow rules narrow.

## Auth

**Claude:** credentials live in `~/Library/Application Support/claude-box/`,
mounted read-write at `/root/.claude`, so you `/login` once. The host Keychain
and host Claude Code agents are never touched. Anything running in the box,
including hooks, tests and build scripts from any repo, can use what it is given.

### GitHub token

The runner ignores your host `gh` login and any exported `GH_TOKEN`. Create a
**fine-grained PAT** for the box: only the repos it works on, **Contents** and
**Pull requests** read/write (Metadata read-only is added automatically), no
Workflows, no Administration, with an expiry. Give it per run or in a file:

```sh
CLAUDE_BOX_GH_TOKEN=github_pat_… ./claude-box <dir>
pbpaste > ~/.config/claude-box/gh-token && chmod 600 ~/.config/claude-box/gh-token
```

The file is ignored with a warning if it is group/world-readable or inside the
workspace root or state dir (both are mounted writable). The box sees only
`GH_TOKEN`, passed as `-e GH_TOKEN` without a value so it stays out of `ps`.
With no token, `gh` is logged out.

### Git over HTTPS, no SSH

`gh auth git-credential` is git's credential helper for `https://github.com`, so
clone/fetch/push use the box token (public repos only without one). The host SSH
agent is not forwarded and the image has no SSH client: an agent's keys reach
your whole account, never expire, and could sign "Verified" commits. GitHub SSH
remotes (`git@github.com:…`) are rewritten to HTTPS; other SSH remotes don't work.

### Git identity

The host `~/.gitconfig` is not mounted (a writable one could plant config the
host runs). The runner reads only `user.name` and `user.email` (following
`[include]`s) and the entrypoint sets them at git's **system** level, so a
repo's own identity still wins. Override with `CLAUDE_BOX_GIT_NAME` /
`CLAUDE_BOX_GIT_EMAIL`. Commit signing is deliberately not configured: unsigned
commits mark what came from the box. A repo that requires signing needs a
separate box-only key.

## Git and gh settings

Git defaults, aliases, global ignores and `gh` aliases come from
[git-config](https://github.com/assisrafael/git-config), downloaded as a tarball
into `/opt/git-config` at build time (so only pushed commits reach the box). The
runner passes its current commit as a build argument, so a build re-downloads it
only when it has moved. Pick another version or fork:

```sh
CLAUDE_BOX_GIT_CONFIG_REF=<branch|tag|sha> ./claude-box build
CLAUDE_BOX_GIT_CONFIG_REPO=https://github.com/<you>/git-config ./claude-box build
```

Changes take effect on the next `build`. Check with `git aliases`,
`git config --show-origin pull.rebase`, `gh alias list`.

## Keeping Claude Code updated

The image pins Claude Code at build time. On start, the entrypoint refreshes it,
but **only when launching `claude`**; `shell` and explicit commands skip it and
print how to run it (`claude-box-update`). The refresh is best-effort: offline,
it warns and keeps the installed version.

It installs from the image's own pnpm store, not the shared one below, because
the shared store is box-writable and persists: a session could plant a binary
there that every later start would run. A start that finds a newer release
downloads it each time until you rebuild.

```sh
CLAUDE_BOX_SKIP_UPDATE=1 ./claude-box <dir>   # skip it (fast offline start)
```

Run `./claude-box build` once to pick up entrypoint changes.

## VM sizing

Each background agent is another Claude Code process, so parallel fan-out
multiplies memory and CPU. At the default 4 GiB with no swap, a few agents can
OOM-kill or thrash, which looks like a freeze. Raise it:

```sh
CLAUDE_BOX_MEM=16G CLAUDE_BOX_CPUS=8 ./claude-box <dir>   # defaults: 4G, 2
```

or set `memory` and `cpus` in the folder's profile.

To confirm memory is the cause, in `./claude-box shell` run
`watch -n1 'free -m; ps aux --sort=-%mem | head'`.

## Publishing a port

Nothing is published by default. To reach a server running in the box from the
host (for example the control app talking to the engine server), publish one port:

```sh
./claude-box --publish 8080 <dir>          # flag goes first; also works with bg
./claude-box bg --publish 8080 <dir> <cmd>
CLAUDE_BOX_PUBLISH=8080 ./claude-box <dir> # or "publish": 8080 in defaults.json / a profile
```

The host side is always `127.0.0.1:PORT`, passed to `container run --publish`.
`PORT` or `127.0.0.1:PORT` is accepted; any other address (`0.0.0.0`, a LAN IP,
…) is refused. Why loopback only: a port bound to all addresses is reachable by
every machine on the network, and the service inside has the box's credentials
and no authentication of its own. On loopback only processes on this Mac can
connect. The port must be an integer 1-65535; flag beats env, env beats config.

## pnpm store

The container is `--rm`, so pnpm's `store-dir` points at
`/root/workspace/.pnpm-store`: it persists, and shares a filesystem with
`node_modules` so pnpm can hardlink. Like the rest of the workspace it is
**box-only**; don't point host pnpm at it.

## Private registries

Scope-to-registry mappings are not hardcoded. Copy `registries.npmrc.example` to
`registries.npmrc` (gitignored) and list one per line:

```
@your-scope:registry=https://npm.pkg.github.com/
```

They are appended to `/root/.npmrc` at build time; a fresh clone builds without
the file. **No registry auth is configured** (no `_authToken`, no token
forwarded), so a registry that requires auth rejects installs. Never put a
token in this file, since it is baked into the image.

## Networking (VPN gotcha)

The sandbox sits on a vmnet subnet behind `bridge100`, and the host must forward
its packets out `en0`. A VPN (e.g. AWS Client VPN) zeroes
`net.inet.ip.forwarding` on connect and doesn't restore it, so the box silently
loses egress (a hang at "Checking connectivity…"). The runner doesn't check; fix
it on the host:

```sh
sysctl net.inet.ip.forwarding        # 0 means egress is broken
sudo sysctl -w net.inet.ip.forwarding=1
```
