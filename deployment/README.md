# DeepTutor server deployment

The server checkout is `/home/ubuntu/deeptutor/source`. Its `origin` points
to the personal GitHub fork and `custom` is the deployed branch.
`upstream` points to the original project.

Production runs published Git revisions. Build the image on a separate
machine before importing it to the server. After pushing application changes
to `origin/custom`, run from the matching Git checkout on a machine with
Docker and Python 3 with venv support:

```bash
revision=$(git rev-parse HEAD)
output=$(mktemp -d)
bash deployment/build-image.sh "$output"
archive="$output/deeptutor-$revision.tar"
cat "$archive.json" "$archive" |
  ssh -T product "bash /home/ubuntu/deeptutor/source/deployment/deploy.sh --load-image $revision"
ssh product 'bash /home/ubuntu/deeptutor/source/deployment/deploy.sh'
```

The builder exports one revision-labelled `linux/amd64` image and estimates
peak import space from the size of its archive and unpacked layers. The server
fetches and fast-forwards `custom`, checks the incoming revision against Git,
and checks free space before importing the image. Its estimate reuses the
matching layers of the running image and includes temporary image files and
a 3 GiB reserve for other services. The reserve is
also checked before the deployment backup and service stop. A failed check
leaves the running service online and reports the required and available bytes.

Use `deploy.sh --prepare` on the server to verify readiness. If the application
source matches the running image, the deploy command reports that the service
is already current. For changed application source it verifies the imported
image, validates the deployment configuration, backs up the data and
configuration, and switches the container. It checks SQLite integrity and row
counts after startup and restores the prior Compose configuration on failure.

The v1.7.4 base comes from the digest-pinned official image with Manim,
Chromium, and the server patches installed. The builder reuses the base for
frontend-only updates. For backend upgrades, verify the patches and update
the pin and matching source revision in `Dockerfile.base` and `image-source.sh`.
Retain the current deployment and its previous image for rollback. Free space
for new revisions by removing only unused, replaceable DeepTutor images.

The reference `compose.example.yaml` documents the service, ports and mounts;
it is not applied automatically. The production `compose.yaml`, `.env`,
credentials, data, and backups stay in `/home/ubuntu/deeptutor`. To roll back
this version upgrade, restore the backed-up `compose.yaml` and run
`sudo docker compose up -d --no-build --wait deeptutor` from that directory.
Its volume contains the data from before the upgrade. The new volume retains
any data written after the upgrade. Releases deployed after that migration
reuse the current volume and archive its contents before switching images.
