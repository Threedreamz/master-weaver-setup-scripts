# master-weaver-setup-scripts

Public mirror of Mac/Linux onboarding scripts for the **Master Weaver cluster** (private monorepo `Threedreamz/Grand-Master-Weaver`).

This repo exists so the `setup.threedreamz.org` static-file mirror can fetch onboarding scripts via plain `curl` without needing a GitHub PAT. GMW itself stays private.

## What's here

| Script | Target | Purpose |
|---|---|---|
| `scripts/setup-mac-cluster-member.sh` | macOS (Apple Silicon) | One-liner Mac onboarding to the Headscale mesh — installs Tailscale + Ollama, joins cluster, runs audit |

## How it gets here

CI workflow in GMW (`.github/workflows/sync-setup-scripts.yml`) runs on push to `dev` that touches `scripts/setup-mac-*.sh`. The workflow checks out this public repo and force-pushes the latest scripts from GMW. **Don't edit files in this repo directly — they will be overwritten.**

## Usage

```bash
# 1. Generate a Headscale pre-auth-key (orchestrator-side, requires GMW + deploy-manager access):
#    node scripts/headscale-preauthkey-create.cjs --user your.email@threedreamz.com --confirm
#    → writes to ~/.headscale/preauthkey-<timestamp>.txt (chmod 600)

# 2. On target Mac (paste the key value, never the orchestrator's chat):
export HEADSCALE_AUTH_KEY=hskey-xxxxx
curl -fsSL https://setup.threedreamz.org/mac | sh
```

The setup script auto-detects hardware role (M-Ultra → inference-server; MacBook → worker; Mac Mini → edge), installs Tailscale CLI + tailscaled daemon, joins Headscale via the pre-auth-key, installs Ollama, and runs a model-inventory audit.

## What's NOT here

- No registry.json, no business specs, no infrastructure secrets — those stay in GMW (private).
- No auth credentials — the script reads `HEADSCALE_AUTH_KEY` from env, never embeds anything.

## Security notes

- Scripts are public — auditable by anyone. They contain no secrets.
- The script runs `sudo` for `brew services start tailscale` (sets up tailscaled as system daemon) and `sudo tailscale up` (joins mesh). User sees the sudo prompts.
- Pre-auth-keys are single-use + 1h expiry by default. Generate fresh per Mac, never reuse.

## Canonical source

This is a **mirror**. Source of truth: `Threedreamz/Grand-Master-Weaver` (private) → `scripts/setup-mac-cluster-member.sh`.

Linked handover (GMW-internal): `docs/handovers/process/2026-05-18-mac-onboarding-one-liner.md`.

Linked decision (GMW-internal): `.claude/memory/decisions/2026-05-18-mesh-strategy-level1-only.md` (Headscale Level 1).
