# Claude Code CLI sandbox — Linux/arm64, runs under Apple `container`.
# Node is provided by Vite+ (VoidZero), NOT the base image. Build: ./claude-box build
FROM docker.io/library/debian:bookworm-slim

# Base tools (no node here — Vite+ installs it). python3 + pre-commit run the git
# hooks repos like end-2-end install; without them every commit there aborts.
RUN apt-get update && apt-get install -y --no-install-recommends \
        git ca-certificates curl bash ripgrep less jq gnupg \
        python3 pre-commit \
    && rm -rf /var/lib/apt/lists/*

# --- GitHub CLI (`gh`) — not in Debian repos, so add its official apt source --
RUN curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /usr/share/keyrings/githubcli-archive-keyring.gpg \
 && chmod go+r /usr/share/keyrings/githubcli-archive-keyring.gpg \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
 && apt-get update && apt-get install -y --no-install-recommends gh \
 && rm -rf /var/lib/apt/lists/*

# --- gh `stack` extension (GitHub's official stacked-PRs preview; the extension
# repo is public, but actually creating stacks needs your org/account enabled for
# the preview) — bake it into the trusted image so agents get the CLI without a
# reactive runtime fetch (which the tool-use classifier blocks). No auth is needed
# at build time. If a future version gates the repo behind auth, install it at
# container start instead.
RUN gh extension install github/gh-stack

# --- Rust toolchain (pinned stable) with rustfmt + clippy --------------------
# Installed via rustup's official installer, minimal profile plus the two
# components, so Rust PRs can run `cargo fmt --check` and `cargo clippy`. The
# version is pinned (bump RUST_VERSION and rebuild to upgrade). gcc + libc6-dev
# give cargo the `cc` linker it needs to build. rustup-init is fetched per
# architecture and removed after use.
ARG RUST_VERSION=1.91.1
ENV RUSTUP_HOME=/usr/local/rustup \
    CARGO_HOME=/usr/local/cargo
ENV PATH=$CARGO_HOME/bin:$PATH
RUN apt-get update && apt-get install -y --no-install-recommends gcc libc6-dev \
 && rm -rf /var/lib/apt/lists/* \
 && case "$(dpkg --print-architecture)" in \
      arm64) rust_target=aarch64-unknown-linux-gnu ;; \
      amd64) rust_target=x86_64-unknown-linux-gnu ;; \
      *) echo "unsupported architecture" >&2; exit 1 ;; \
    esac \
 && curl -fsSL "https://static.rust-lang.org/rustup/dist/$rust_target/rustup-init" -o /tmp/rustup-init \
 && chmod +x /tmp/rustup-init \
 && /tmp/rustup-init -y --no-modify-path --profile minimal \
      --default-toolchain "$RUST_VERSION" -c rustfmt -c clippy \
 && rm /tmp/rustup-init \
 && rustc --version && cargo fmt --version && cargo clippy --version

# --- Vite+ (VoidZero unified toolchain) manages the Node.js runtime ----------
# Docker RUN steps don't source shell profiles, so put VP_HOME/bin (where the
# `vp` binary + its node/npm/pnpm shims live) on PATH explicitly.
ENV VP_HOME=/root/.vite-plus
ENV PATH=$VP_HOME/bin:$PATH
RUN curl -fsSL https://vite.plus | bash

# Vite+ manages Node by default and auto-installs the latest LTS on first use of
# its shims (node/npm), so no explicit `vp env install` step is needed.

# --- pnpm (provided by Vite+, no corepack), then Claude Code -----------------
# Vite+ ships pnpm itself: VP_HOME/bin/pnpm is a shim to `vp`, which downloads
# and runs pnpm on first use. Corepack is not involved (Node 25+ drops it anyway).
# pnpm's global installs land in PNPM_HOME; put it on PATH so `claude` resolves.
ENV PNPM_HOME=/root/.local/share/pnpm
ENV PATH=$PNPM_HOME/bin:$PATH
# pnpm v11+ also refuses any version published less than a day ago
# (`minimumReleaseAge`), and silently resolves `@latest` to an older release
# instead. Exempt Claude Code alone, so the box runs the current release while
# every other package keeps the delay. pnpm 12 reads this from its global
# config.yaml, NOT from ~/.npmrc (an npmrc entry is ignored there).
RUN mkdir -p /root/.config/pnpm \
 && printf '%s\n' \
      'minimumReleaseAgeExclude:' \
      '  - "@anthropic-ai/claude-code"' \
      '  - "@anthropic-ai/claude-code-*"' \
      > /root/.config/pnpm/config.yaml
# pnpm v11+ blocks dependency build scripts by default; --allow-build lets
# claude-code run its postinstall (which downloads the platform-native binary).
RUN pnpm --version \
 && pnpm add -g --allow-build=@anthropic-ai/claude-code @anthropic-ai/claude-code

# --- pnpm: persistent shared store + private scope mappings ------------------
# The USER-level ~/.npmrc gets one fixed setting, plus an OPTIONAL deployment-
# specific piece supplied out-of-band, so NO org/scope name is hardcoded here.
# (No registry auth line is written.)
#
#  store-dir  — the container is ephemeral (--rm), so a store on the container fs
#    is wiped and re-downloaded every run. Point pnpm at a dir INSIDE the bind-
#    mounted workspace: same (virtiofs) filesystem as node_modules (so pnpm can
#    hardlink instead of copy), survives container exit, and is a real host dir.
#    This is written AFTER the Claude Code install above, so that install used
#    pnpm's default in-container store ($PNPM_HOME/store) — and claude-box-update
#    keeps using that one, because the shared store is box-writable and persists
#    (see update-claude.sh).
#
#  scope→registry mappings — put lines like
#    `@your-scope:registry=https://npm.pkg.github.com/` in `registries.npmrc`
#    (gitignored; copy `registries.npmrc.example` to start). The glob COPY never
#    fails on a fresh clone because the committed .example always matches; only
#    the real file, if present, is appended to ~/.npmrc.
COPY registries.npmrc* /tmp/npmrc.d/
RUN printf '%s\n' \
      'store-dir=/root/workspace/.pnpm-store' \
      > /root/.npmrc \
 && if [ -f /tmp/npmrc.d/registries.npmrc ]; then \
      cat /tmp/npmrc.d/registries.npmrc >> /root/.npmrc; \
    fi \
 && rm -rf /tmp/npmrc.d

# Keep ALL Claude config + credentials under one dir so a single bind-mount
# persists the login across container restarts (decoupled from the host).
ENV CLAUDE_CONFIG_DIR=/root/.claude

# --- No baked-in policy -------------------------------------------------------
# The image carries NO Claude Code policy. The runner generates it per run from
# the host-side config (~/.config/claude-box/defaults.json + folders/<name>.json,
# its `security` block) and mounts it READ-ONLY at
# /etc/claude-code/managed-settings.d, where Claude Code reads policy. That path
# is outside every writable mount, so it applies to `claude` however it starts.
# The entrypoint refuses to start unless that folder is read-only and non-empty.
# Rules/skills/agents from ~/.config/claude-box/claude arrive the same way at
# /etc/claude-code/.claude.

# Entrypoint refreshes Claude Code to the latest release when a container START
# actually launches `claude` (the build only pins a baseline), then execs the
# CMD/args. An explicit command — `shell`/bash and friends — skips the refresh
# and can run `claude-box-update` by hand instead. The refresh is best-effort:
# an offline start falls back to the version already installed. Skip it for
# `claude` too with -e CLAUDE_BOX_SKIP_UPDATE=1. The entrypoint also re-attaches
# bare runner flags to `claude` (runner args replace CMD), so `./claude-box
# --resume` and arg passthrough keep working.
COPY update-claude.sh /usr/local/bin/claude-box-update
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/claude-box-update /usr/local/bin/entrypoint.sh
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]

# --- Git over HTTPS with the box token (no SSH) ------------------------------
# The box has no SSH client and gets no SSH agent: git reaches GitHub over HTTPS
# only, authenticated by the box's fine-grained GH_TOKEN (see the runner). `gh
# auth git-credential` hands git that token; the empty helper first clears any
# inherited helper, as `gh auth setup-git` does. With no token git just gets no
# credentials. SSH-style GitHub URLs are rewritten to HTTPS, so clones whose
# origin is git@github.com:… keep working. All at SYSTEM level, like the
# identity, so a repo's own config still wins.
RUN git config --system credential.https://github.com.helper '' \
 && git config --system --add credential.https://github.com.helper '!gh auth git-credential' \
 && git config --system url.https://github.com/.insteadOf git@github.com: \
 && git config --system --add url.https://github.com/.insteadOf ssh://git@github.com/

# --- Git + gh settings from the git-config repo ------------------------------
# Download github.com/assisrafael/git-config as a tarball into /opt/git-config
# and run its install.sh, which links ~/.gitconfig and ~/.config/git/ignore
# there, creates an empty ~/.gitconfig.local and sets the `gh` aliases. A
# tarball rather than a clone: install.sh needs no .git, and GitHub's archive
# URL takes a commit, branch or tag alike. Fetched from GitHub rather than
# copied from a host checkout, so only pushed changes reach the box — the same
# rule as for the repos it works on. The runner passes the commit to use as
# GIT_CONFIG_REF; a new commit busts only this layer and the ones after it,
# which is why it sits near the end. Download and extract are separate steps
# so a failed fetch fails the build (sh has no pipefail). Identity is not set
# here: the entrypoint writes user.name/user.email at system level, and
# ~/.gitconfig.local (empty) doesn't override it.
ARG GIT_CONFIG_REPO=https://github.com/assisrafael/git-config
ARG GIT_CONFIG_REF=main
RUN curl -fsSL "$GIT_CONFIG_REPO/archive/$GIT_CONFIG_REF.tar.gz" -o /tmp/git-config.tgz \
 && mkdir -p /opt/git-config \
 && tar -xzf /tmp/git-config.tgz -C /opt/git-config --strip-components=1 \
 && rm /tmp/git-config.tgz \
 && /opt/git-config/install.sh \
 && echo "git-config at $GIT_CONFIG_REF"

# The workspace bind-mount lives at ~/workspace (/root/workspace); on the host it
# is ~/ai-workspace (see the runner).
#
# /workspace stays as a compatibility symlink — absolute `/workspace/...` paths
# are baked into things we cannot rewrite from here: git worktree `gitdir` files
# in existing clones, agent definitions and slash commands, and Claude Code
# session history. The symlink keeps both spellings valid.
RUN mkdir -p /root/workspace && ln -sfn /root/workspace /workspace

WORKDIR /root/workspace
CMD ["claude"]
