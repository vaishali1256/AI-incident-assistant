# A password or key is wrong or was changed

## Signs

The log shows status 401 or 403, "invalid api key", "authentication failed" or "password authentication failed". Every request to that service fails, not only some. It often starts right after a planned key rotation.

## Cause

The key or password that the shop uses is no longer valid, usually because it was rotated in one place only.

## Fix

Put the current key in the secret store. Then restart the deployment, because pods read the key when they start.
