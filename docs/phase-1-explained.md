# Phase 1 explained

Phase 1 answers one question: can a session be created and completely removed, every time? Everything later depends on it.

## What happens in Session up

1. **Sign in.** GitHub gives the job a short-lived token that names this repository and the `azure` environment. Azure trusts that exact name, so no password is stored anywhere.
2. **Create the state storage.** Terraform keeps a record of what it built, called state. It goes into a new storage account whose expiry time is written on its resource group.
3. **Plan.** Terraform lists what it will create, and the plan is saved.
4. **Approve.** Only a demo session waits here, because it costs more.
5. **Apply.** Terraform builds exactly the saved plan, not a new one.

## What happens in Session down

1. The expiry time is set to now. If anything fails, the hourly check tries again.
2. Terraform destroys what is in its state and purges soft-deleted services.
3. A script checks the subscription, because Terraform only knows about things it created.
4. The state storage is deleted last.

## Questions an interviewer may ask

**Why is the state deleted last?** It is the only record of what to destroy. If it went first and the destroy then failed, the remaining resources would have to be found by hand.

**Why not keep state permanently, as most teams do?** A real team should: shared, permanent state with versioning. Here every resource is temporary, so its state can be too.

**What stops two runs from clashing?** The workflows share one concurrency group, so only one session job runs at a time. Azure storage also locks the state file.

**What is the weakest point?** The GitHub identity has the Contributor role on the whole subscription, because purging deleted services needs access at that level. A dedicated subscription limits what it can reach.

**Why does the demo approval not protect the Azure sign-in itself?** The approval is a step in the workflow, and the sign-in belongs to the `azure` environment, which only accepts the `main` branch. This lets a teardown run without waiting for a person. A team would use separate identities for creating and destroying.
