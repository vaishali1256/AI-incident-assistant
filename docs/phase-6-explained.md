# Phase 6 explained

Phase 6 lets the assistant handle a burst of alerts without losing one, and measures it. It adds almost no hourly cost: KEDA is part of AKS and is free. If the pods no longer fit, one extra machine of about $0.10 an hour can start.

## What happens in a burst

1. 200 alerts reach the queue within seconds. The queue holds them safely for up to a day.
2. KEDA reads the queue length every ten seconds, and asks for one worker for every five waiting alerts, up to ten.
3. Each worker takes one alert at a time and keeps its lock until it is finished. If the worker dies, the lock runs out and another worker gets the alert.
4. When the model says it is too busy, the worker waits as long as the model asks, then tries again.
5. When the queue is empty, the number of workers goes back to two.

## Why each part is there

| Part | Choice | Why |
|---|---|---|
| Scaling signal | Queue length, not processor use | A worker that waits for the model uses almost no processor, so the usual autoscaler would never react |
| Fewest workers | Two | One can fail or move to another machine while the other continues |
| Most workers | Ten | After that, the model's quota is the limit. More workers would only wait |
| If KEDA cannot read the queue | Four workers | Guessing a little too high is better than being stuck |
| Cluster autoscaler | One machine more than normal | For pods that no longer fit. The workers are small, so it normally does nothing |
| A failed alert | Set aside after ten tries, and an alert rule shows it | Nothing disappears silently |

## The targets

- **None lost.** Every alert becomes exactly one incident.
- **95% of alerts diagnosed within two minutes**, for a normal number of alerts.

The second target does not hold when 200 alerts each need the model. The quota is 100,000 tokens a minute, so if a diagnosis counts as about 5,000 tokens, 20 can finish each minute and 200 take ten minutes. The load test shows the real numbers.

## Prepare once

Run the setup script again, as described in [setup.md](setup.md), with no session running. KEDA's identity needs one more role.

## Try this

Start a practice session.

**1. Test the pipeline.** This is the "done when" test of phase 6. In GitHub, open **Actions**, choose **Load test** and run it as it is. It sends 200 alerts and 20 repeats. These alerts name no logs, so the model is not asked. The summary appears after a few minutes.

While it runs, watch the workers appear in Cloud Shell:

```bash
kubectl get pods --namespace assistant --selector app=worker --watch
```

**2. Break it while it works.** Run the load test again, with the box for the AI model ticked. This costs about $1 to $2 and can take 10 to 30 minutes. When several workers are running, delete all of them:

```bash
kubectl delete pods --namespace assistant --selector app=worker --force
```

Kubernetes starts new ones. The test should still pass. The alerts that the deleted workers held come back when their locks run out, after at most five minutes.

**3. Open the dashboard.** In the Azure portal, open the resource group that starts with `rg-aia-practice`, and then the workbook **Incident assistant**. It shows the queue, the workers, how fast alerts are processed, and the causes found.

## If KEDA does not start scaling

```bash
kubectl get scaledobject worker --namespace assistant
kubectl describe scaledobject worker --namespace assistant
```

`READY` should be `True`. If it reports a sign-in problem, KEDA may have started before Azure's sign-in helper. Restart it once:

```bash
kubectl rollout restart deployment keda-operator --namespace kube-system
```

## Questions an interviewer may ask

**How do you know that no alert was lost?** The test gives each alert an ID, counts the IDs that the workers finished, and checks that the queue is empty and that nothing was set aside. Twenty alerts are sent twice to prove that a repeat does not create a second incident.

**Does the queue deliver each message exactly once?** No, at least once. A worker can finish an alert and die before it tells the queue. So processing the same alert twice must be harmless: the database refuses a second incident with the same ID, and a finished diagnosis is not repeated.

**What is the bottleneck?** The model's quota, not the cluster. To go faster, I would first ask for more quota. After that, I would group similar alerts, because 200 alerts at once usually have one cause.

**Why not scale to zero?** It would save nothing here, because the machines run anyway, and the first alert would wait for a pod to start.

**Why does KEDA have the Data Owner role?** Reading the queue length counts as managing the queue, and no smaller built-in role allows it. KEDA therefore has its own identity, which nothing else can use. A custom role would be the next step.

**Who watches the assistant?** Alerts that were set aside raise an alert rule in Azure. It does not go through the assistant itself, because that may be what is broken. In a company, it would page a person.
