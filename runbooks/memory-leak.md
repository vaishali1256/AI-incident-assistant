# Pods run out of memory

## Signs

Pods restart again and again with the reason OOMKilled or exit code 137. The restart count grows. Memory use climbs steadily before each restart.

## Cause

The app keeps memory that it no longer needs, or its memory limit is too low for normal work.

## Fix

Restarting the deployment frees memory and buys time. If it started with a new version, roll that version back. Then find the leak, or raise the memory limit.
