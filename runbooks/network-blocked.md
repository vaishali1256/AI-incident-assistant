# A network rule blocks traffic

## Signs

Connections time out instead of being refused, although the other service is healthy and its name is found. It begins right after a network policy, firewall or security group was changed. Events or logs may say "policy denied".

## Cause

A network policy, firewall rule or security group no longer allows this traffic.

## Fix

Find the rule that changed most recently and allow the destination and port that the shop needs. Restarting pods does not help.
