# Database refuses requests because it is over its limit

## Signs

The log shows status 429, "request rate is large" or "too many requests" from the database. Failures grow with traffic and some requests still succeed.

## Cause

The shop sends more requests than the database's configured throughput allows. More shop pods would make it worse.

## Fix

Raise the database's throughput limit, or reduce the load. Look for a query that recently became more expensive. Do not add shop replicas.
