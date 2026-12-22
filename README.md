# AI incident assistant on Azure

An Azure alert fires. The assistant gathers the logs, finds the matching runbook, explains the likely cause and proposes a fix. A person approves it before anything changes.

**Status:** phase 1 of 9. Sessions can be created and destroyed. The assistant itself comes in later phases.

## How it runs

Nothing stays in Azure between sessions.

| Workflow | What it does |
|---|---|
| **Session up** | Creates a practice (one region) or demo (two regions, needs approval) session |
| **Session down** | Destroys the session and fails if the subscription is not empty |
| **Expiry check** | Runs hourly and destroys a session that has passed its expiry time |
| **Checks** | Tests the Terraform, scripts and workflows on each pull request, without signing in to Azure |

To set it up for the first time, follow [docs/setup.md](docs/setup.md).

## Design choices

- **No stored Azure password.** GitHub signs in with a short-lived token, only from the `main` branch.
- **State is temporary too.** Terraform state lives in a storage account made for each session. It is deleted last, after the check that nothing else is left, so a failed destroy can be retried.
- **Plans stay private.** They pass between jobs through that storage account, because workflow artifacts in a public repository can be downloaded.
- **Soft-deleted services are purged.** Otherwise their names could stay reserved for days or weeks.
- **Leftovers are handled carefully.** Resource groups with this project's tag are deleted. Anything else is reported and never touched.

## Layout

```
.github/workflows/  the four workflows
scripts/            setup, session and cleanup scripts
infra/              Terraform, with settings for each size in infra/envs
docs/               setup guide and explanations
```
