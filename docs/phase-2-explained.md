# Phase 2 explained

Phase 2 adds the platform that everything else runs on. A practice session costs roughly $0.50 an hour while it is up.

## What a session creates

| Part | Choice | Why |
|---|---|---|
| Network | One /16 virtual network per region, with subnets for nodes and private endpoints | Ranges do not overlap, so regions can be connected later |
| Cluster | AKS Standard tier, 3 nodes, one in each zone | Losing a zone leaves two nodes running |
| Pod network | Azure CNI overlay with Cilium | Pods do not use up network addresses, and network policies are enforced |
| Registry | Azure Container Registry, no admin password | Nodes pull images with their own identity |
| Key Vault | Azure roles, reachable only from the node subnet | Empty for now, because every app so far signs in with an identity |
| Monitoring | Container logs, Kubernetes events and the audit log, in Log Analytics | Phase 4 reads these logs to find causes |
| Delivery | Flux installs `gitops/` from the `main` branch | The pipeline never needs access to the cluster |

## How the identities fit together

- **GitHub** creates resources and can grant only a short list of roles, only to service identities. It cannot make itself an administrator.
- **The cluster** manages its network and attaches the node identity.
- **The nodes** can only pull images.
- **You** sign in to Kubernetes with your Azure account. Local admin accounts are off.

## Before anything is built

New subscriptions are often refused some machine sizes. Session up therefore tries a list of similar sizes and uses the first one allowed in all three zones. It keeps that size until the session ends.

The plan is checked first: does GitHub have the role it needs, is the machine size offered in all three zones, and are enough virtual CPUs left? Without this, a new subscription could fail halfway through.

## Try this

Run a practice session, connect with the commands in the README, then:

1. **Self-healing by Flux.** Run `kubectl delete service hello -n hello` and wait up to two minutes. Flux puts it back, because the repository still describes it.
2. **Network policy.** Run `kubectl get networkpolicy -n hello -o yaml` and explain why a pod in another namespace cannot reach this app.
3. **Zones.** Run `kubectl get nodes -L topology.kubernetes.io/zone` and check that each node is in a different zone.

## Questions an interviewer may ask

**Why GitOps instead of `kubectl apply` from the pipeline?** The cluster pulls its own configuration, so no outside system holds cluster credentials. Changes made by hand are corrected, and Git shows the history.

**Why does the sample app have a disruption budget of 2 with 3 replicas?** During an upgrade, Kubernetes may move only one pod at a time, so the app stays available.

**Why is the Kubernetes API public here?** Every request still needs an Entra ID sign-in and an Azure role. It keeps practice simple. Phase 7 makes it private for the demo.

**What would you change for permanent production?** Automatic upgrades, separate node pools for system and app pods, Key Vault purge protection, a private API, and controlled outbound traffic through a firewall.
