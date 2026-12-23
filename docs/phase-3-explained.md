# Phase 3 explained

Phase 3 turns a real failure into one incident record. It adds about $0.02 an hour to a session, mostly for the queue.

## What happens when the shop breaks

1. The demo shop logs `order_failed` for each failed order. A second pod plays the customers and places an order every second.
2. An alert rule counts those lines every minute. More than five within five minutes fires one alert.
3. Azure Monitor signs in with Entra ID and sends the alert to a small Azure Function.
4. The function checks the caller and the message, and puts the alert on a Service Bus queue.
5. A worker in the cluster takes it from the queue and creates an incident in Cosmos DB.
6. When the shop recovers, Azure Monitor sends a second message and the worker marks the incident as resolved.

## Why each part is there

| Part | Choice | Why |
|---|---|---|
| Alert | Based on failed orders, not on CPU or restarts | It measures what customers feel. The pods stay healthy while every order fails |
| Receiver | Azure Functions, Flex Consumption | Costs nothing while idle, and only has to pass the alert on quickly |
| Queue | Service Bus Standard | Keeps alerts safe while the worker is down, and sets aside messages that never work |
| Records | Cosmos DB, serverless | Pay per request, and creating the same ID twice is refused |
| Images | Built by GitHub, copied into the session's registry | The tag is a fingerprint of the code, so a tag never changes meaning |

## Why one alert creates one incident

Azure Monitor sends an alert again if the function answers slowly, for example on a cold start. Service Bus can also deliver a message twice. So "exactly once" is not something to rely on, and repeats must be harmless:

- **The queue** drops a message with the same ID within ten minutes.
- **The database** refuses a second record with the same ID. This is the real guarantee, because it still holds after ten minutes and with two workers running.

The ID is the alert's own GUID, which stays the same from firing to resolved.

## Who may do what

There are no passwords or keys. Key access is turned off on the queue, the database and the storage account.

- **Azure Monitor** may call the function, and nobody else may.
- **The function** may only add messages to this one queue.
- **The worker** may only read that queue and write to this one database. Azure trusts one Kubernetes service account for this.
- **The database** accepts connections only from the cluster's subnet, so its Data Explorer does not work in the portal. Use the worker's commands below.

## Try this

Run a practice session and connect with the commands in the README.

**1. Break the shop, and watch one incident appear.** Allow five to ten minutes, mostly for logs to reach Azure.

```bash
kubectl create configmap shop-fault --namespace shop --from-literal=mode=errors
kubectl logs deploy/shop --namespace shop --tail 5
kubectl exec deploy/worker --namespace assistant -- python main.py list
```

The fault reaches the shop within about a minute.

**2. Send the same alert twice.** Copy the ID from the list:

```bash
kubectl exec deploy/worker --namespace assistant -- python main.py replay ID
kubectl exec deploy/worker --namespace assistant -- python main.py list
```

The answer is `duplicate_ignored`, and there is still one incident. This is the "done when" test of phase 3.

**3. Repair the shop.** The incident should change to `resolved`. Azure waits until the problem has been gone for a while, so allow about 15 minutes.

```bash
kubectl delete configmap shop-fault --namespace shop
```

**4. Try to call the receiver yourself.** Find its address in the portal and send any message. It answers 401.

## Questions an interviewer may ask

**Why a queue between the function and the worker?** They can fail separately. If the worker or the database is down, alerts wait instead of getting lost, and a burst of alerts does not overload the worker.

**What happens to a message that can never be processed?** The worker moves a malformed one to the dead-letter queue at once. Anything else is tried ten times, with growing waits, and then moved there too. Permanent production would add an alert on that queue.

**Why does the health check not catch this failure?** The process is fine, and restarting it would not help. Health checks answer "should Kubernetes restart this pod?", while the alert answers "are customers affected?".

**How does the pod get access without a secret?** Kubernetes gives it a short-lived token. Entra ID trusts tokens from this cluster for one service account, and exchanges them for an Azure token.

**What is still weak here?** The function, the queue and the storage account have public addresses, protected by identity only. Phase 7 closes them off. The pipeline also runs in one region until phase 8.
