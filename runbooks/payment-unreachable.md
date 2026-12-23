# Payment service is unreachable

## Signs

Orders fail with messages such as "payment service refused the connection", "connection reset" or a timeout, and the log names the payment address. The shop pods stay healthy and do not restart. No new version was released shortly before.

## Cause

The payment provider is down, or its address in the settings is wrong. The shop itself works, so restarting it changes nothing.

## Fix

Check the provider's status page and the payment address in the shop's settings. Correct the address if it is wrong. Otherwise tell the provider and wait. No action on the cluster helps.
