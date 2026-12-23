# AI incident assistant on Azure

An Azure alert fires. The assistant gathers the logs, finds the matching runbook, explains the likely cause and proposes a fix. A person approves it before anything changes.

**Status:** phase 3 of 9. When the demo shop starts failing, Azure Monitor notices and one incident is recorded for it. The AI diagnosis comes next.

```mermaid
flowchart LR
  shop[Demo shop on AKS] -->|logs| logs[Log Analytics]
  logs --> rule[Alert rule]
  rule -->|signed webhook| intake[Azure Function]
  intake --> queue[Service Bus queue]
  queue --> worker[Worker on AKS]
  worker --> db[(Cosmos DB)]
```

## How it runs

Nothing stays in Azure between sessions.

| Workflow | What it does |
|---|---|
| **Session up** | Creates a practice (one region) or demo (two regions, needs approval) session |
| **Session down** | Destroys the session and fails if the subscription is not empty |
| **Expiry check** | Started by Session up. Waits until the session expires, then destroys it. Also runs hourly as a second chance |
| **Build images** | Publishes the app images when their code changes on `main` |
| **Checks** | Tests the Terraform, scripts and workflows on each pull request, without signing in to Azure |

To set it up for the first time, follow [docs/setup.md](docs/setup.md).

## Design choices

- **No stored Azure password.** GitHub signs in with a short-lived token, only from the `main` branch.
- **State is temporary too.** Terraform state lives in a storage account made for each session. It is deleted last, after the check that nothing else is left, so a failed destroy can be retried.
- **Plans stay private.** They pass between jobs through that storage account, because workflow artifacts in a public repository can be downloaded.
- **Soft-deleted services are purged.** Otherwise their names could stay reserved for days or weeks.
- **Leftovers are handled carefully.** Resource groups with this project's tag are deleted. Anything else is reported and never touched.

## Look around a running cluster

In Azure Cloud Shell:

```bash
az aks list --query "[].{name:name, group:resourceGroup}" --output table
az aks get-credentials --name NAME --resource-group GROUP
kubectl get pods --namespace shop --output wide
kubectl exec deploy/worker --namespace assistant -- python main.py list
```

If kubectl asks you to sign in, run `kubelogin convert-kubeconfig -l azurecli` once.

## Layout

```
.github/workflows/  the five workflows
apps/               the demo shop, the alert receiver and the worker
scripts/            setup, session and cleanup scripts
infra/              Terraform modules, with settings for each size in infra/envs
gitops/             Kubernetes files that Flux installs in the cluster
tests/              tests for the scripts and apps, using a fake Azure
docs/               setup guide and explanations
```
