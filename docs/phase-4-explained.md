# Phase 4 explained

Phase 4 lets the assistant explain an incident. It adds about $0.10 an hour to a session for AI Search. The model itself is paid per use, at most a few cents for each incident.

## What happens to an incident now

1. The worker records the incident, as in phase 3.
2. It collects evidence from Log Analytics: logs, Kubernetes events and the state of the pods, from 15 minutes before the alert to 5 minutes after. Similar log lines are merged and counted, and each line gets a number.
3. It searches the runbooks and takes the ten that fit the evidence best.
4. It asks the AI model for the cause, the evidence and passage that support it, and one action.
5. It checks the answer in code, and stores it with the incident.

## Why each part is there

| Part | Choice | Why |
|---|---|---|
| Model | The first small model with quota, starting with `gpt-5.4-mini` | New subscriptions have no quota for some models. The name is a setting, so the model can change without changing the code |
| Search | Azure AI Search, Basic, by meaning and by exact words | An error code needs exact words. A symptom described differently needs meaning |
| Runbooks | Text files in this repository, loaded for each session | Changes are reviewed like code, and nothing is lost when a session ends |
| Answer format | A fixed JSON schema | The code can check each field instead of guessing from free text |

## Why you can trust the answer, and how far

The model can be wrong, and a log can contain text written by an attacker. So the model only suggests:

- It has no access to the cluster or to Azure. It receives text and returns text.
- Every line it cites must exist, and the runbook passage must match the cause. Otherwise it is asked once more, and then the answer becomes "unknown".
- Actions come from a list of three: restart, roll back or scale. The deployment must be one that was seen in the evidence. Anything else is dropped.
- Nothing is carried out until a person approves it. [Phase 5](phase-5-explained.md) covers that.

These checks prove that the evidence exists. They cannot prove that the conclusion is right. The score measures that.

## Try this

Run a practice session and connect with the commands in the README.

**1. Score the assistant.** In GitHub, open **Actions**, choose **Score the AI** and run it. It takes a few minutes. The summary shows each of the 20 recorded incidents. This is the "done when" test of phase 4: at least 16 causes and 16 proposed actions correct, and no invented evidence.

**2. Diagnose a live failure.**

```bash
kubectl create configmap shop-fault --namespace shop --from-literal=mode=secret
```

Wait five to ten minutes, then find the incident and read its diagnosis:

```bash
kubectl exec deploy/worker --namespace assistant -- python main.py list
kubectl exec deploy/worker --namespace assistant -- python main.py show ID
```

It should name `wrong-secret`. If a diagnosis looks odd, `python main.py explain ID` runs it again and prints every step: the evidence, the runbooks found, the answer and any reason it was refused. Repair the shop with `kubectl delete configmap shop-fault --namespace shop`, and wait until the incident is `resolved` before trying the next fault. The other faults are `errors` and `database`.

**3. Change a runbook.** Edit a file in `runbooks/`, merge it, and run **Score the AI** again. Did the score change?

## Questions an interviewer may ask

**How do you know the AI is right?** Twenty recorded incidents have known causes. One has no useful evidence, and one contains a hostile instruction in a log line, so the right answer for both is "unknown". The score is run after any change to the prompt, the runbooks or the model.

**What are the limits of that score?** Twenty is a small number, and the same person wrote the runbooks and the incidents. It catches a change that makes things worse, but it does not show how well the assistant would do in a real company. Real incidents should replace these over time.

**Why search the runbooks instead of sending all of them?** A company has hundreds, and they would not fit. Here the limit is ten, so all ten are sent, ordered by how well they match.

**Have you had a problem with the search?** Yes, in the first live test. The model named the right cause twice, but the search had not returned that runbook, so the citation check refused both answers. A test with four runbooks scored 16 of 20 causes, and with ten it scored 20 of 20. The lesson is to measure the search separately from the model. With hundreds of runbooks, I would score how often the right one is in the top ten.

**What if the model is down or its quota is used up?** The alert returns to the queue and is tried again with growing waits. The incident is already recorded, so a person can see it without a diagnosis.

**Is log data sent outside Azure?** No, but the "Global Standard" deployment can process it in any Azure region that has the model. A company with rules about where data may go would choose a regional or data zone deployment.

**Why is there no API key?** Keys are turned off on the model and the search. The worker uses its own Azure identity, with permission only to ask the model, read the runbooks and read the logs.
