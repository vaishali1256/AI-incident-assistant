# A certificate has expired

## Signs

The log shows "certificate has expired", "certificate verify failed" or a TLS handshake error. It starts at one exact moment, for all requests to one address, without any release.

## Cause

The certificate of the service being called passed its end date and was not renewed.

## Fix

Renew the certificate on the service that owns it, and turn on automatic renewal. Never switch off certificate checks.
