# First-time setup

This takes one script. It creates sign-in identities, their access to one subscription, a budget alert and the GitHub settings. None of these cost money.

## Before you start

1. **An empty Azure subscription.** Session down checks that the subscription is empty, so do not use one that holds other work. You need the Owner role on it.
2. **This code in a public GitHub repository**, on the `main` branch. Approval gates need a public repository on GitHub's Free, Pro and Team plans.

## Run the setup

1. Open [Azure Cloud Shell](https://shell.azure.com) and choose Bash. If it asks about storage, choose **No storage account required**, because a storage account would stay in your subscription.
2. Sign in to GitHub and get the code.

   ```bash
   gh auth login
   gh repo clone vaishali1256/AI-incident-assistant incident-assistant && cd incident-assistant
   ```

3. Check that this shows the right subscription:

   ```bash
   az account show --output table
   ```

4. Run the setup. The last number is the monthly budget in US dollars.

   ```bash
   ./scripts/bootstrap.sh vaishali1256/AI-incident-assistant you@example.com 100
   ```

The budget only sends email. It does not stop spending, and cost data can arrive hours late. The expiry time is what limits a forgotten session.

## Prove that it works

Phase 1 is done when this passes twice:

1. In GitHub, open **Actions**, choose **Session up**, and run it with `practice`.
2. In the Azure portal, look for a resource group whose name starts with `rg-aia-practice`.
3. Run **Session down**. It passes only if the subscription is empty.

## After an update that needs more access

Some phases need more access, so run the setup script once more after merging them. Phase 2 lets GitHub give the cluster its own roles. Phase 3 lets Azure Monitor sign in to the alert receiver. Phase 4 lets GitHub load the runbooks into the search. Phase 5 registers the approval page for sign-in. Phase 6 lets KEDA read the length of the alert queue. End any running session first. In Cloud Shell:

```bash
cd incident-assistant && git pull
./scripts/bootstrap.sh vaishali1256/AI-incident-assistant you@example.com 100
```

It keeps what already exists and adds what is missing.

## If something goes wrong

| Problem | What to do |
|---|---|
| Session down was cancelled | The session is already marked as expired, so the next check destroys it anyway. To keep it, run **Session up** again at once |
| Session down fails | Run it again. It is safe to repeat, and the hourly check also retries it |
| "Still there" names a group you do not recognise | Look at it in the portal. The scripts never delete a group without this project's tag |
| Sign-in fails with "no matching federated identity" | Run `bootstrap.sh` again. This can happen after the repository is renamed |
| Session up says no machine size works | The log lists the regions that would work. Change the region in `infra/envs`, or ask for a higher limit in the Azure portal under **Quotas**, then **Compute** |
| Session up says there is no usable AI quota | The log lists the models that have quota. Ask for more in the Azure portal under **Foundry**, then **Quota** |
| Session up waits for an image | Open **Actions**, then **Build images**, and check that it passed for the newest commit |
| Hourly checks have stopped | GitHub pauses scheduled workflows in public repositories after 60 days without activity. Turn it on again under **Actions** |

## When the project is finished

Run session down, then `./scripts/remove-bootstrap.sh vaishali1256/AI-incident-assistant`. It removes everything the setup created. You can then cancel the subscription.
