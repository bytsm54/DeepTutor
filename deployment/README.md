# DeepTutor server deployment

The server checkout is `/home/ubuntu/deeptutor/source`. Its `origin` points
to the personal GitHub fork and `custom` is the deployed branch.
`upstream` points to the original project.

After committing and pushing changes to `origin/custom`, deploy on the server:

```bash
bash /home/ubuntu/deeptutor/source/deployment/deploy.sh
```

The command fetches and fast-forwards `custom`, then re-executes the fetched
deployment script. It checks that the checkout is clean and that the running
application is healthy. If the application source matches the running image,
it reports that no rebuild is necessary. Otherwise, it builds a revision-labelled
frontend from the committed Git tree, validates the deployment configuration,
backs up the stopped data volume and configuration, and switches the container.
It checks SQLite integrity and row counts after startup and restores the prior
Compose configuration if the switch fails.

Use `deploy.sh --prepare` to build the next image before switching the service.
The v1.7.4 base comes from the digest-pinned official image with Manim,
Chromium, and the server patches installed. The custom frontend is built from
the Git checkout. The model picker is now patched in the image. Upgrading
from the old model-picker mount creates a new volume from the stopped
production backup so the old container and volume remain available for rollback.
For future backend upgrades, verify the patches against the new release and
pin its image and matching source revision in `Dockerfile.base` and `deploy.sh`.

The reference `compose.example.yaml` documents the service, ports and mounts;
it is not applied automatically. The production `compose.yaml`, `.env`,
credentials, data, and backups stay in `/home/ubuntu/deeptutor`. To roll back
this version upgrade, restore the backed-up `compose.yaml` and run
`sudo docker compose up -d --no-build --wait deeptutor` from that directory.
Its volume contains the data from before the upgrade. The new volume retains
any data written after the upgrade. Releases deployed after that migration
reuse the current volume and archive its contents before switching images.
