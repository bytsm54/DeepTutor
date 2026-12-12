# DeepTutor server deployment

The server checkout is `/home/ubuntu/deeptutor/source`. Its `origin` points
to the personal GitHub fork and `custom` is the deployed branch.
`upstream` points to the original project.

After committing and pushing changes to `origin/custom`, update on the server:

```bash
bash /home/ubuntu/deeptutor/source/deployment/deploy.sh
```

The script fetches and fast-forwards `custom`, then re-executes the fetched
script. It skips the build when the committed application already matches the
running image. To prepare a changed revision without switching the service,
use `deploy.sh --prepare`.

Before a build, it removes retired DeepTutor image tags from the deployment
history and unused build bases, keeping the running and preceding deployment
images. Docker can retain shared layers and builder cache after an image is
removed, so the script checks actual filesystem space. It requires 6 GiB free
for the frontend build or 11 GiB before constructing a new base. It polls disk
space during builds and cancels as free space falls below 3.5 GiB, leaving
space for other services and cleanup.

The server uses systemd, cgroup v2 and the local BuildKit builder. Each build
runs in a transient `deeptutor-build.service`. Its client and Dockerfile
`RUN` processes share a 1920 MiB memory throttle, a 2 GiB hard memory limit
and a 384 MiB swap limit. The frontend uses one worker and releases the
Webpack process before TypeScript checking. The shared Docker daemon handles
image export outside the build cgroup, so the host checks cover export too.

The guard requires 2432 MiB of available RAM and 512 MiB of free swap to
start. During a build it checks about once per second and stops the unit
below 512 MiB available RAM or 256 MiB free swap. Swap checks apply when
swap is configured. Linux memory pressure (PSI) also blocks or cancels a
build if the 10-second average reaches 15% for `some` or 10% for `full`.
Missing counters or unenforced limits fail the build before cutover.
Inspect `free -m`, `/proc/pressure/memory` and the build log before retrying.

After the build, the script verifies the image and deployment configuration.
It checks space for a data backup plus a 3 GiB reserve before stopping the
application. It validates SQLite integrity and row counts after startup and
restores the prior Compose configuration on failure.

The v1.7.6 base comes from the digest-pinned official image with Manim,
Chromium, and the server patches installed. The builder reuses the base for
frontend-only updates. For backend upgrades, verify the patches and update
the pin and matching source revision in `Dockerfile.base` and `image-source.sh`.
Review unused DeepTutor images and build cache if the disk check declines a
build. The deployment history and data backups remain available.

The reference `compose.example.yaml` documents the service, ports and mounts;
it is not applied automatically. The production `compose.yaml`, `.env`,
credentials, data, and backups stay in `/home/ubuntu/deeptutor`. To roll back
an upgrade, restore the backed-up `compose.yaml` and run
`sudo docker compose up -d --no-build --wait deeptutor` from that directory.
Version changes use a new volume restored from the deployment backup. The old
volume remains available for rollback and the new volume holds subsequent writes.
Deployments built against the same upstream version reuse the current volume.
