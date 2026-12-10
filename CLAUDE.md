# claude-box — project instructions

`claude-box` builds and runs the **Claude Code CLI sandbox image** (Debian base +
`gh` + the `gh-stack` extension + Python 3 and pre-commit + pinned Rust (rustfmt, clippy) + Vite+/Node + pnpm (from Vite+, no corepack) + Claude Code), run
under Apple `container`. The image is defined in `Dockerfile` and launched by the
`claude-box` runner script; see `README.md` for usage.

## Git workflow — commit directly to the default branch

**This repo commits directly to `main` and pushes — NO feature branches, NO pull
requests.** It is personal infrastructure co-edited with the user; a PR/review flow
adds overhead with no benefit here. **Do not open PRs against this repo.** Just
stage, commit to `main`, and push.

## Security boundary — `~/ai-workspace` is box-only

The runner mounts only `~/ai-workspace` (refusing other targets unless
`CLAUDE_BOX_ALLOW_OUTSIDE=1`). The host never runs git or project tools there,
because the box can write `.git/config`/hooks that the host would execute. Work
reaches the host only via push/fetch. This repo must live **outside**
`~/ai-workspace`. Don't weaken any of this without asking; see README
"`~/ai-workspace` is box-only".

## Git settings come from git-config

Git defaults/aliases and `gh` aliases are not defined here: the Dockerfile downloads
`github.com/assisrafael/git-config` as a tarball and runs its `install.sh`. Change them in that
repo, push, then rebuild. Only the identity comes from the host (see README).

## After changing the image

`Dockerfile` changes take effect only after a rebuild — `./claude-box build` on the
host. Committing alone does not update a running sandbox.
