# Phase 5 explained

Phase 5 lets a person approve a fix, and then carries it out. It adds no hourly cost, because the two new apps run on the cluster you already have.

## What happens to an incident now

1. The worker diagnoses the incident and proposes one action, as in phase 4.
2. You open the approval page, sign in, and read the evidence, the runbook passage and the proposal.
3. You approve or reject. The page writes down your decision, your name and the time.
4. The runner sees the approval within seconds, checks it again, and changes the shop.
5. It waits until all pods are healthy, and writes down the result. You see it on the page.

## Three apps, and what each may do

| App | Reads | Writes | Can change the cluster |
|---|---|---|---|
| Worker, which talks to the AI | Alerts, logs, runbooks | Incidents | No |
| Web page | Incidents, approvals | Approvals | No |
| Runner | Approvals | Results | Only the deployment named `shop` |

Each app has its own Azure identity, and Azure enforces the first two columns. Kubernetes enforces the last one. The AI worker cannot write an approval, so even a model that is fully tricked cannot approve its own idea.

## Safety checks

- **Sign-in.** The page accepts only tokens that Entra ID issued for this app. Only people with the role Approver can decide, and Viewers can only read. The setup script makes you an Approver.
- **You approve what you see.** If the proposal changed while you were reading, the approval is refused.
- **One decision, run once.** A second decision is refused, and the runner marks an approval before it starts. If the runner stops halfway, it does not try again, because a second rollback would bring the fault back.
- **Approvals expire** after 15 minutes. The situation may have changed.
- **Three actions only.** Restart, roll back, or scale to between 1 and 5 replicas.
- **The page is private.** It has no public address. You reach it through your own signed-in connection to the cluster.

## Prepare once

1. Run the setup script again, as described in [setup.md](setup.md), with no session running. It registers the page for sign-in.
2. The page opens on your own computer, not in Cloud Shell. Install the [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) there, then run:

   ```bash
   az login
   az aks install-cli
   ```

   On macOS and Linux, the last command may need `sudo`.

## Try this

Start a practice session. On your own computer, connect with the first two commands in the README, then run this and leave it running:

```bash
kubectl port-forward service/web 8080:80 --namespace assistant
```

Open <http://localhost:8080> and sign in. Use exactly this address, because Entra ID accepts no other.

**1. Release a bad version.** This is the "done when" test of phase 5. In a second terminal:

```bash
kubectl set env deployment/shop --namespace shop SHOP_VERSION=2.0.0
```

Release 2.0.0 starts normally, but every order fails. Wait five to ten minutes. The page should show an incident with the cause `bad-release` and a proposal to roll back. Read it, then choose **Approve and run**.

The result should say that the shop was rolled back and all pods are healthy. The incident becomes `resolved` a few minutes later. Check the version:

```bash
kubectl logs deployment/shop --namespace shop --tail 3
```

If the proposal is wrong, reject it, and repair the shop with `kubectl rollout undo deployment/shop --namespace shop`.

**2. See what the runner may not do.** Both answers should be `no`:

```bash
kubectl auth can-i delete deployment/shop --namespace shop --as system:serviceaccount:assistant:runner
kubectl auth can-i patch deployment/web --namespace assistant --as system:serviceaccount:assistant:runner
```

## Questions an interviewer may ask

**Why not let the AI fix things by itself?** It can be wrong, and logs can contain text from an attacker. A person takes seconds to approve, and a wrong rollback can make an outage worse. A company could later allow the safest action, a restart, without approval, once the records show it is reliable.

**Why is the runner a separate app?** The page takes input from browsers and the worker takes input from a model. Neither should hold the key to the cluster. The runner takes no requests at all.

**How do you know who approved what?** Every approval keeps the person's name, their permanent ID, the time, the exact action and the result.

**Does a rollback fight with GitOps?** It would, because Flux puts back what is in Git. Here Flux installs the shop once and then leaves it alone. In a company, the runner would open a pull request that reverts the release, or pause Flux for that app.

**What if the runner stops in the middle?** The approval stays marked as running, and a person has to look. That is safer than trying twice.

**Why does the page poll instead of getting live updates?** Asking every five seconds is simple, and it survives lost connections. A handful of users costs almost nothing.
