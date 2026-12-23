# Too few pods for the traffic

## Signs

Requests are slow or rejected with "server busy" or "queue is full" while the pods are healthy. CPU use is at its limit and traffic is higher than usual. Other services respond normally.

## Cause

There are not enough shop pods for the current traffic.

## Fix

Scale the deployment to more replicas. Later, set up automatic scaling so that it does not depend on a person.
