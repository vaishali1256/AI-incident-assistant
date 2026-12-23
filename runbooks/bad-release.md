# A new version is broken

## Signs

Errors begin within minutes of new pods from a new ReplicaSet. The log shows an error in the shop's own code, such as an unhandled exception, a missing setting or a missing attribute. Pods may show CrashLoopBackOff with an exit code other than 137.

## Cause

The newly released version contains a fault, or needs a setting that was not provided.

## Fix

Roll the deployment back to the previous version. Then fix the fault and release again.
