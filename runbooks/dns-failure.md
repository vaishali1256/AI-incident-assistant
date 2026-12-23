# Names cannot be looked up

## Signs

The log shows "name or service not known", "temporary failure in name resolution" or "no such host". Several unrelated destinations fail at the same time.

## Cause

The cluster's name service, CoreDNS, is unhealthy or cannot be reached from the pods.

## Fix

Check the CoreDNS pods in the kube-system namespace and any network policy for port 53. The shop's own deployment is not at fault.
