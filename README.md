# AI incident assistant on Azure

An Azure alert fires. The assistant gathers the logs, finds the matching runbook, explains the likely cause and proposes a fix. A person approves it before anything changes.

**Status:** phase 6 of 9. When the demo shop starts failing, Azure Monitor notices, one incident is recorded, and the assistant explains the likely cause and proposes a fix. A person approves it on a web page, and a separate app carries it out. Workers scale with the number of waiting alerts, and a load test sends 200 at once.

```mermaid
flowchart LR
  shop[Demo shop on AKS] -->|logs| logs[Log Analytics]
  logs --> rule[Alert rule]
  rule -->|signed webhook| intake[Azure Function]
  intake --> queue[Service Bus queue]
  queue --> worker[Worker on AKS]
  worker --> db[(Cosmos DB)]
  logs -->|evidence| worker
  runbooks[Runbooks in AI Search] --> worker
  worker <-->|proposal| model[AI model in Foundry]
  person((Approver)) -->|signs in| web[Approval page]
  web <-->|decision| db
  db -->|approved action| runner[Runner]
  runner -->|rolls back| shop
```

## How it runs

Nothing stays in Azure between sessions.

| Workflow | What it does |
|---|---|
| **Session up** | Creates a practice (one region) or demo (two regions, needs approval) session |
| **Session down** | Destroys the session and fails if the subscription is not empty |
| **Expiry check** | Started by Session up. Waits until the session expires, then destroys it. Also runs hourly as a second chance |
| **Score the AI** | Runs 20 recorded incidents through the real model during a session. Fails below 16 correct causes or actions, or if any evidence is invented |
| **Load test** | Sends 200 alerts at once during a session and fails if one is lost |
| **Build images** | Publishes the app images when their code changes on `main` |
| **Checks** | Tests the Terraform, scripts and workflows on each pull request, without signing in to Azure |

To set it up for the first time, follow [docs/setup.md](docs/setup.md).

## Design choices

- **No stored Azure password.** GitHub signs in with a short-lived token, only from the `main` branch.
- **The AI cannot act.** The app that talks to the model cannot approve a fix or change the cluster. [Phase 5 explained](docs/phase-5-explained.md) shows who may do what.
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
kubectl exec deploy/worker --namespace assistant -- python main.py show ID
```

If kubectl asks you to sign in, run `kubelogin convert-kubeconfig -l azurecli` once.

## Layout

```
.github/workflows/  the seven workflows
apps/               the demo shop, the alert receiver, the worker, the approval page and the runner
scripts/            setup, session and cleanup scripts
infra/              Terraform modules, with settings for each size in infra/envs
runbooks/           what the assistant knows about each kind of failure
evals/              20 recorded incidents, and the script that scores the assistant
gitops/             Kubernetes files that Flux installs in the cluster
tests/              tests for the scripts and apps, using a fake Azure
docs/               setup guide and explanations
```
