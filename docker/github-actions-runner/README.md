# GitHub Actions Self-Hosted Runner

A Docker image for GitHub Actions self-hosted organization runners.

## Features

- **Ephemeral Loop**: Registers a fresh single-use JIT runner per job internally without needing a Docker restart policy; after each job kills every job process (detached ones included) and removes every file the job user owns (`_work`, `_diag`, caches, `HOME`, temp files)
- **Hardened Job User**: Jobs run as `github` without `sudo` and with `no_new_privs`; the entrypoint that holds `GITHUB_TOKEN` runs as root, so jobs can't read the token from its environment or signal it, and runner binaries and `/home/github` are read-only
- **Graceful Shutdown**: Handles `SIGTERM`/`SIGINT` cleanly and deletes idle registrations from GitHub
- **Pre-installed Tools**: Python, Go, Node.js, npm, GitHub CLI (`gh`), and common utilities
- **Lightweight**: Minimal footprint with only essential dependencies

## Environment Variables

| Variable | Required | Description | Example |
|----------|----------|-------------|---------|
| `GITHUB_TOKEN` | Yes | GitHub PAT with required permissions | `ghp_xxxxx...` |
| `ORG` | Yes | GitHub organization name | `my-org` |
| `LABELS` | Yes | Comma-separated runner labels | `linux,self-hosted` |
| `NAME` | Yes | Base name for the runner (random suffix auto-appended) | `my-runner` |
| `RUNNER_GROUP_ID` | No | Organization runner group ID (default: `1`) | `1` |

## GitHub Token

1. Go to GitHub Settings → Developer settings → Personal access tokens
2. Create a new token with permissions:
   - `Repository access` - default
   - Organization `Self-hosted runners` read & write
3. Use this token as `GITHUB_TOKEN` in your deployment

## Docker Build & Run

```bash
# Build
docker build -t github-runner:latest .

# Run (example)
docker run -d \
  -e GITHUB_TOKEN=$GITHUB_TOKEN \
  -e ORG=$ORG \
  -e LABELS="linux,self-hosted" \
  -e NAME="custom-runner" \
  github-runner:latest
```

## Operations Notes

- **Concurrency**: Each container runs one job at a time. Run multiple containers to handle parallel jobs.
- **No Restart Policy Needed**: The container stays running across jobs and exits non-zero only on fatal auth/config errors or repeated runner crashes.
- **Runner Updates**: `ACTIONS_RUNNER_DISABLE_UPDATE=true` is set because the runner binaries are read-only. Bump `RUNNER_VERSION` in the `Dockerfile` and rebuild periodically when GitHub deprecates older runner versions.
