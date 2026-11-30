# claude-box

Run the **Claude Code CLI inside an Apple `container` sandbox** (macOS 26, Apple
Silicon). Keeps the agent's filesystem and network blast radius off the host while
reusing your existing host credentials.

## Files

- **`Dockerfile`** — the sandbox image (`claude-box:latest`). Debian base plus
  `git`, `curl`, `ripgrep`, `jq`, `less`, the GitHub CLI (`gh`)
  with the **`gh-stack`** extension, **`python3`** and **`pre-commit`**
  (so repo git hooks run), Node via **Vite+** (VoidZero), pnpm provided by Vite+
  (no corepack), and Claude Code. Git and `gh` settings come from
  [git-config](#git-and-gh-settings-git-config).
- **`entrypoint.sh`** — container entrypoint; decides what to run and refreshes
  Claude Code first when that is `claude` (see
  [Keeping Claude Code updated](#keeping-claude-code-updated)).
- **`update-claude.sh`** — the refresh itself, installed as `claude-box-update`
  inside the image so you can also run it by hand from a shell.
- **`defaults.example.json`** — template for the host-side config; copied to
  `~/.config/claude-box/defaults.json` on first run (see
  [Configuration](#configuration-and-policy)).
- **`registries.npmrc.example`** — template for your private `@scope` mappings
  (see [Private registry auth](#private-registry-auth-github-packages)).
- **`claude-box`** — the runner script. Starts the Apple `container` daemon if
  needed, mounts your workspace, wires auth, and launches `claude`.

## Usage

```sh
./claude-box build           # build (or rebuild) the image
./claude-box                 # run claude on the CURRENT directory (must be in ~/ai-workspace)
./claude-box <dir>           # run claude on <dir> (must be in ~/ai-workspace)
./claude-box [<dir>] <args>  # pass args to claude (e.g. --resume, --model …)
./claude-box [<dir>] shell   # drop into a bash shell inside the sandbox
./claude-box stop            # stop the Apple container daemon
```

`build` and `stop` are matched before the directory check, so to target a
directory literally named `build` or `stop`, write it as `./build` / `./stop`.

Environment variables are **not** inherited by the container. The runner forwards
only a box-specific `GH_TOKEN` (see [GitHub token](#github-token)), your git
name and email (see
[Git identity](#git-identity)) and
`CLAUDE_BOX_SKIP_UPDATE`; anything else you export on the host stays on the host.

## Where the workspace lands

Inside the container the mount point is always **`/root/workspace`**
(`~/workspace` for the container's root user). `/workspace` is a **symlink** to
it, because absolute `/workspace/...` paths are baked into things the image can't
rewrite: git worktree `gitdir` files in existing clones, agent definitions and
slash commands, and Claude Code session history.

On the host, the box works in **`~/ai-workspace`**. The **whole directory** is
mounted at `~/workspace` (so sibling dirs stay reachable) and claude's working
dir is set to the target's subpath. That combination is what lets a project's
`.claude/agents` load while its sibling clones remain available. For example,
`~/ai-workspace/repos/x` on the host is `~/workspace/repos/x` in the box.

### `~/ai-workspace` is box-only

**The host never runs git or project tooling inside `~/ai-workspace`.** The box
has read-write access to everything there, including each repo's `.git/`, and
several things it can write there are *executed* by the host when it next
touches the repo:

- `.git/config` — `core.fsmonitor` runs on every `git status`, which shell
  prompts and editors run on their own; also `core.hooksPath`, `core.sshCommand`,
  `core.pager`, `diff.external`, filter drivers, `include.path`
- `.git/hooks/*` — run on commit, checkout, merge, rebase
- `Makefile`, `package.json` scripts, `.vscode/tasks.json`, …

Git's `safe.directory` check doesn't help: over the bind mount, the files are
owned by your host user. So the box works only in **its own clones**, and work
crosses to the host only through the remote: push from the box, then `git fetch`
in a separate host clone (or review in the browser). That way work arrives as
commits, never as config or hooks.

The runner enforces the boundary: a target **outside `~/ai-workspace`** (typically
a host clone) is **refused**, and there is no override. Mounting any other
directory read-write would let the box plant config or hooks the host later
runs, and in the worst case (`~`) hand it `~/.ssh`, shell rc files and
LaunchAgents. To work on a repo in the box, clone it into `~/ai-workspace`.

Keep **this repo** (claude-box) outside `~/ai-workspace` too: the runner runs on
the host, and `Dockerfile` shapes the next image. The runner
**refuses to run** (including `build` and `stop`) if it finds itself inside the
root. That check lives in the very file the box could edit, so it can't stop a
copy the box already changed. What it does is make sure you never get into the
habit of running a clone the box can reach.

## Configuration and policy

All settings live on the host in `~/.config/claude-box/`, which the box cannot
reach, so a session can't loosen its own settings. The image carries no policy.

```
~/.config/claude-box/
  defaults.json          seeded from defaults.example.json on first run
  folders/<name>.json    per-folder overrides, deep-merged over the defaults
```

**First run in a folder:** if no folder file matches and you're on a terminal,
the runner interviews you (name, folder, model, effort, entrypoint, security
preset) and saves `folders/<name>.json`, so you're asked once. Press Enter
through it to accept the defaults; a file with just `path` stops the question
from returning. `./claude-box init [dir]` runs the same interview on demand, and
`CLAUDE_BOX_NO_INIT=1` skips it. Security offers only `default` (the policy from
`defaults.json`) or `unrestricted` (typed twice); edit the file for anything
finer. (To target a directory literally named `init`, write `./init`.)

A folder file applies when its `"path"` is a prefix of the target dir (longest
wins), or when you set `CLAUDE_BOX_PROFILE=<name>`. Keys:

| Key | Meaning |
|-----|---------|
| `model`, `effort` | passed as `--model` / `--effort` to `claude` unless given on the command line |
| `workspace` | host dir mounted at `~/workspace` (default `~/ai-workspace`); same box-only rules as before |
| `workdir` | start dir, relative to the workspace, used when no dir argument is given |
| `user` | only `"root"` is supported so far |
| `entrypoint` | argv to run, default `["claude"]`; a non-flag first CLI arg replaces it (`bash`, `shell`), other args are appended |
| `security` | the managed (policy) settings, below. **Required**: no block, no start. `{"unrestricted": true}` opts out and replaces the inherited block |

On every start the runner writes `security` to a fresh temp dir as
`managed-settings.d/50-claude-box.json`, merges in `policy.d/*.json`, and mounts
the result **read-only** at `/etc/claude-code/managed-settings.d`. The
entrypoint refuses to start unless that folder is read-only and non-empty.

The default `security` block (from `defaults.example.json`):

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

- **`defaultMode: "auto"`** — every session starts in auto permission mode.
- **`disableBypassPermissionsMode`** — `--dangerously-skip-permissions` and the
  bypass mode are unavailable, so auto mode's checks can't be switched off.
- **`allowManagedHooksOnly`** — only hooks from this policy file run; hooks in
  user settings, project `.claude/settings*.json` and plugins are ignored. This
  closes the main way to persist across sessions: `/root/.claude` is writable
  from inside the box, so a session could plant a hook that every later session
  runs. The policy is a read-only mount, so even though the agent is root, it
  can't edit it. If you want a hook in the box, add it to `security`.
- **`allowManagedPermissionRulesOnly`** — allow, ask and deny rules in user
  settings, project/local `.claude/settings*.json`, `--settings` and
  `--allowedTools`, and the `allowed-tools` of non-managed skills and commands,
  are ignored. Without it, a session could write an allow rule like `Bash(*)`
  to `/root/.claude/settings.json` (persisted on the host) or to a clone's
  `.claude/settings.local.json`, and auto mode would run matching commands in
  every later session without its check. The cost: "don't ask again" answers
  no longer stick; put a rule you want to keep in
  [`policy.d`](#host-side-customization-read-only).
- **`allowManagedMcpServersOnly` + `allowedMcpServers`** — only MCP servers on
  this list connect. A server a session adds to `/root/.claude/.claude.json`, a
  repo's `.mcp.json` or plugin config won't run, the same persistence route as
  hooks. The two entries are the URLs claude.ai connectors use (your account's
  connectors are configured at claude.ai, which the box can't write to). To use
  a local MCP server in the box, add an entry for it in
  [`policy.d`](#host-side-customization-read-only).

Memory files and `CLAUDE.md` under `/root/.claude` can't be locked this way;
they are instructions, not code, but still worth a glance now and then. For
instructions the box must not be able to change, use the read-only `claude/`
folder below instead.

The policy lives at `/etc/claude-code/managed-settings.d` rather than in
`$CLAUDE_CONFIG_DIR`, for two reasons: `/root/.claude` is bind-mounted from the
host, so a file there is shadowed or writable; and Claude Code honours
`defaultMode: "auto"` only from **policy**, **user**, or `--settings` sources.
The policy path sits outside every writable mount, so it applies however
`claude` starts, including by hand after `./claude-box shell`.

> It is the policy layer, so it wins over the user config in
> `~/Library/Application Support/claude-box`: anything in `security` can't be
> changed from inside a session. (shift+tab still switches mode for the session
> at hand.)

### Host-side customization (read-only)

To add to the policy for every box, use two folders next to the gh-token
file. The runner creates them and mounts them **read-only** into Claude Code's
managed location, so a session can use them but not change them:

| Host folder                     | In the box                            | Put here |
|---------------------------------|---------------------------------------|----------|
| `~/.config/claude-box/policy.d` | `/etc/claude-code/managed-settings.d` | `*.json` drop-in policy files: `permissions.allow` rules, `allowedMcpServers` entries, other settings |
| `~/.config/claude-box/claude`   | `/etc/claude-code/.claude`            | `rules/*.md` (instructions, like `CLAUDE.md`), `skills/`, `agents/`, `commands/` |

For example, `~/.config/claude-box/policy.d/10-mine.json`:

```json
{
  "permissions": { "allow": ["Bash(pnpm test:*)"] },
  "allowedMcpServers": [{ "serverName": "my-local-server" }]
}
```

- **Takes effect on the next start**; no rebuild. Drop-ins load after the base
  policy. Claude Code treats `allowManaged*Only` as restrictive switches, so a
  drop-in can add rules and servers but is not meant to switch the lock-down
  off. Check the base still holds after adding one: `claude mcp list` in the box
  should still block a server that isn't on the list.
- **Only the two subfolders** are mounted, never `~/.config/claude-box` itself,
  which holds the token. The runner refuses a folder that resolves into
  `~/ai-workspace` or the state dir, or that is or contains the token folder.
- **Read-only is enforced twice:** the mount is `readonly`, and the box's root
  has no `CAP_SYS_ADMIN`, so it can't remount it writable. The entrypoint
  refuses to start if either folder arrives writable or missing, so start the
  box with `./claude-box`, not a hand-typed `container run`.
- Anything here applies to **every** session in the box, as policy does: keep
  allow rules narrow.

## Keeping Claude Code updated

The image bakes in a pinned Claude Code at **build** time, so it would otherwise
only move forward when you `./claude-box build`. To stay current, `entrypoint.sh`
refreshes it on container **start** — but **only when that start is actually
launching `claude`**:

| How you start it                     | Refresh? |
| ------------------------------------ | -------- |
| `./claude-box [<dir>] [<claude args>]` | yes    |
| `./claude-box [<dir>] shell`, or any explicit command | no |

A shell should hand you a prompt straight away, not after a package install it
has no use for — so it skips the refresh and tells you the command to run it
yourself:

```sh
claude-box-update            # inside the box: refresh Claude Code by hand
```

The refresh is **best-effort and non-fatal**: it needs network egress, and the
box is often launched offline or behind a VPN that has dropped egress (see the
[networking note](#networking-note-vpn-gotcha)). If `pnpm add` fails for any
reason it prints a warning and falls back to the version already installed (the
message suggests "offline?", but check pnpm's output above it for the real cause).

The refresh installs from the **image's own pnpm store** (on the container
filesystem, reset on every start), not the
[shared store](#pnpm-store-persistent--shared) in the workspace. pnpm caches
Claude Code's native binary in its store without checking it against the
registry, and the shared store is box-writable and persists, so a session or a
repo's install script could replace it and every later start would run that
copy. The image store already holds the build-time version, so a start that is
current is still fast. A start that finds a newer release downloads it again,
every time, until you rebuild.

```sh
CLAUDE_BOX_SKIP_UPDATE=1 ./claude-box <dir>   # skip it for claude too (fast offline start)
```

> Because this lives in the image, run `./claude-box build` once to pick up
> entrypoint changes; every start after that self-updates.

## VM sizing (memory & CPUs)

Apple `container` runs the sandbox in its own lightweight VM. Each **background
agent** is another full Claude Code (Node) process plus the tools it spawns, so
parallel agent fan-out multiplies the RAM and CPU the box needs. At the default
`4G`, a few concurrent agents can exhaust the VM's memory — with no swap that
means an OOM kill (leaving the parent hung on a dead child) or thrashing, both of
which present as the box **freezing / not responding**.

The runner defaults to **4 GiB / 2 CPUs**; both are overridable via env vars, so
multi-agent runs can go higher:

```sh
CLAUDE_BOX_MEM=16G CLAUDE_BOX_CPUS=8 ./claude-box <dir>
```

| Env var            | Default | `container run` flag |
| ------------------ | ------- | -------------------- |
| `CLAUDE_BOX_MEM`   | `4G`    | `-m` / `--memory`    |
| `CLAUDE_BOX_CPUS`  | `2`     | `-c` / `--cpus`      |

To confirm memory is the bottleneck during a freeze, watch usage from inside the
box (`./claude-box shell`, then `watch -n1 'free -m; ps aux --sort=-%mem | head'`)
— if available memory collapses toward zero as the freeze hits, raise
`CLAUDE_BOX_MEM`.

## Auth

Claude: decoupled and persistent. Sandbox credentials live on the host at
`~/Library/Application Support/claude-box/` (`BOX_STATE_DIR` in the runner,
bind-mounted read-write to `/root/.claude`), so
you `/login` once and never again. The host Keychain and any Claude Code agents
running outside the container are never touched.

The principle for everything else: **the box gets credentials issued for the
box, never your host's own.** Anything running inside — including hooks, test
runners and build scripts from any repo it works on — can use what it is given.

### GitHub token

The runner does **not** forward your host `gh` login or an exported
`GH_TOKEN`/`GITHUB_TOKEN`; those carry your full GitHub reach. Create a
**fine-grained personal access token** for the box instead:

- Repository access: only the repos the box works on
- Permissions: **Contents** and **Pull requests** read/write (plus Metadata,
  read-only, which GitHub adds); **no** Workflows, **no** Administration
- An expiration date

Then give it to the runner, either per run or in a file:

```sh
CLAUDE_BOX_GH_TOKEN=github_pat_… ./claude-box <dir>      # per run

mkdir -p ~/.config/claude-box                             # or once, in a file
pbpaste > ~/.config/claude-box/gh-token && chmod 600 ~/.config/claude-box/gh-token
```

The file (`$XDG_CONFIG_HOME/claude-box/gh-token`, default `~/.config/…`) is
ignored with a warning if it is group/world-readable, inside `~/ai-workspace`, or
inside `~/Library/Application Support/claude-box`. Both of those are mounted
read-write into the box, so a session could read the file or replace the token.
Keep it in `~/.config/claude-box`, which is never mounted: the box only ever
sees the token as `GH_TOKEN`, not the file it came from.
The token reaches the box as `GH_TOKEN`, passed as `-e GH_TOKEN` **without a
value** so `container` copies it from the runner's environment — it never
appears on the command line, so other users can't see it in `ps`. With no token,
`gh` in the box is simply logged out.

### Git over HTTPS (no SSH)

The same token is what **git** uses: the image sets `gh auth git-credential` as
git's credential helper for `https://github.com`, so clone, fetch and push
authenticate with the box's `GH_TOKEN`. With no token, git gets no credentials
and can only read public repos.

There is **no SSH** in the box: the host SSH agent is not forwarded and the
image has no SSH client. An agent's keys would reach your whole GitHub account
and any other host that trusts them, with no expiry, and could sign commits that
GitHub shows as "Verified". The token is limited to the repos and permissions you
picked and expires. SSH-style GitHub remotes (`git@github.com:…`,
`ssh://git@github.com/…`) are rewritten to HTTPS, so existing clones keep
working unchanged. Non-GitHub SSH remotes don't work in the box.

### Git identity

The host `~/.gitconfig` is **not** mounted: a writable one would let the box plant
config the host then runs, and even read-only it carries macOS-only paths and
helpers. Instead the runner reads just `user.name` and `user.email` from your
host global config (following its `[include]`s, so an identity kept in
`~/.gitconfig.local` is found) and passes them in, and the entrypoint sets them as git's
**system-level** default (`/etc/gitconfig`, discarded when the container exits).
A repo's own `user.name` / `user.email` therefore still wins. To use a different
identity in the box:

```sh
CLAUDE_BOX_GIT_NAME="…" CLAUDE_BOX_GIT_EMAIL="…" ./claude-box <dir>
```

The identity is the only git setting taken from the host. Everything else
comes from [git-config](#git-and-gh-settings-git-config), which is baked into
the image. Its `~/.gitconfig.local` is left empty, so it doesn't override the
system-level identity.

Commit **signing is deliberately not configured**, and with no SSH agent there
is no key to sign with. Box commits show as unsigned on GitHub, which marks
where they came from. A repo that requires signed commits needs a separate, box-only
signing key, not your host one.

## Git and gh settings (git-config)

The box's git defaults, aliases, global ignore rules and `gh` aliases come from
[git-config](https://github.com/assisrafael/git-config). `./claude-box build`
downloads it as a tarball into `/opt/git-config` in the image and runs its
`install.sh`, which links `~/.gitconfig` and `~/.config/git/ignore` there and
sets the `gh` aliases.

It comes **from GitHub, not from a host checkout**, so only pushed commits reach
the box. The runner resolves the repo's current commit with `git ls-remote` and
passes it as a build argument, so a build downloads it again only when
git-config has moved, and the layer sits near the end of the Dockerfile so that
doesn't reinstall Node or Claude Code. To pick a version or a fork (any GitHub
repo URL; a trailing `.git` is dropped):

```sh
CLAUDE_BOX_GIT_CONFIG_REF=<branch|tag|sha> ./claude-box build
CLAUDE_BOX_GIT_CONFIG_REPO=https://github.com/<you>/git-config ./claude-box build
```

Changes to git-config take effect on the next `./claude-box build`. Inside a
running box `~/.gitconfig` is writable, but like the rest of the image it resets
when the container exits. To check what the box got: `git aliases`,
`git config --show-origin pull.rebase`, `gh alias list`.

## Networking note (VPN gotcha)

Apple `container` puts the sandbox on a vmnet subnet behind `bridge100`; reaching
the internet needs the **host** to forward those packets out `en0`. A VPN (e.g.
AWS Client VPN) zeroes `net.inet.ip.forwarding` on connect and doesn't restore it
— so the container silently loses egress (looks like a hang at
"Checking connectivity…"). The runner does **not** check for this; fix it by hand
on the host:

```sh
sysctl net.inet.ip.forwarding              # 0 means egress is broken
sudo sysctl -w net.inet.ip.forwarding=1
```

## pnpm store (persistent + shared)

The container runs with `--rm`, so anything on its own filesystem is lost on exit.
To avoid re-downloading packages every run, the image sets pnpm's `store-dir` to
`/root/workspace/.pnpm-store` (a global `~/.npmrc` setting). Because that is the
bind-mounted host workspace, the store:

- persists across runs as a real host dir (`~/ai-workspace/.pnpm-store`), and
- lives on the same filesystem as `node_modules`, so pnpm can hardlink instead of
  copy.

Like the rest of `~/ai-workspace`, the store is **box-only**: don't point host
pnpm at it. Host `node_modules` would be hardlinked to files the box can rewrite.
For the same reason, the Claude Code refresh doesn't use it (see
[Keeping Claude Code updated](#keeping-claude-code-updated)).

## Private registries (scope mappings)

Which `@scope` resolves to a private registry is deployment-specific, so it is
**not** hardcoded in the image. List your scopes in `registries.npmrc` in this
folder — one per line, gitignored so no org name is committed:

```
@your-scope:registry=https://npm.pkg.github.com/
```

Copy `registries.npmrc.example` to `registries.npmrc` to start. At build time the
Dockerfile copies the file in and appends it to the user-level `/root/.npmrc`
(after the `store-dir` line). A fresh clone with no `registries.npmrc` still
builds (the committed `.example` keeps the glob `COPY` from failing) — you just
get no private scopes until you add one.

> **No registry auth is configured.** The image writes no `_authToken` line and
> the runner forwards no registry token, so a private registry that requires
> auth will reject installs. Note that whatever you put in `registries.npmrc` is
> baked into the image, so don't put a literal token there.

## Requirements

macOS 26 + Apple Silicon, the `container` CLI, and Rosetta
(`softwareupdate --install-rosetta`) for the buildkit VM.

