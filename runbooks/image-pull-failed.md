# The app image cannot be downloaded

## Signs

New pods stay in Pending or Waiting with the reason ErrImagePull or ImagePullBackOff. Events say "failed to pull image", "not found" or "unauthorized".

## Cause

The image name or tag does not exist in the registry, or the nodes may no longer read the registry.

## Fix

Roll the deployment back to the last version that has an image. Then check that the tag exists and that the nodes hold the AcrPull role.
