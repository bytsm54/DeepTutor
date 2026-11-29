"""Measure the temporary and unpacked space a Docker archive may need."""

import gzip
import json
import sys
import tarfile
from pathlib import Path

BLOCK = 4096


def blocks(size: int) -> int:
    return (size + BLOCK - 1) // BLOCK * BLOCK


def expanded_layer_bytes(archive: tarfile.TarFile, path: str) -> int:
    with archive.extractfile(path) as blob:
        signature = blob.peek(4)[:4]
        if signature.startswith(b"\x1f\x8b"):
            with gzip.GzipFile(fileobj=blob) as layer:
                return extracted_tar_bytes(layer)
        if signature == b"\x28\xb5\x2f\xfd":
            raise ValueError(f"Cannot size zstd layer {path}; export the image with gzip layers.")
        return extracted_tar_bytes(blob)


def extracted_tar_bytes(layer) -> int:
    with tarfile.open(fileobj=layer, mode="r|") as contents:
        # Count one metadata block per entry plus block-rounded file contents.
        return sum(BLOCK + (blocks(entry.size) if entry.isfile() else 0) for entry in contents)


def main() -> None:
    path = Path(sys.argv[1])
    expected_tag = sys.argv[2]
    with tarfile.open(path, "r:") as archive:
        with archive.extractfile("manifest.json") as manifest:
            entries = json.load(manifest)
        if len(entries) != 1 or entries[0]["RepoTags"] != [expected_tag]:
            raise ValueError(f"Expected one saved image with tag {expected_tag}.")
        entry = entries[0]
        with archive.extractfile(entry["Config"]) as config:
            diff_ids = json.load(config)["rootfs"]["diff_ids"]
        layer_paths = entry["Layers"]
        if not layer_paths or len(layer_paths) != len(diff_ids):
            raise ValueError("Image config and archive disagree about the layers.")
        layers = [
            {"diff_id": diff_id, "bytes": expanded_layer_bytes(archive, layer_path)}
            for diff_id, layer_path in zip(diff_ids, layer_paths)
        ]
        extracted = sum(BLOCK + blocks(entry.size) for entry in archive if entry.isfile())
    print(json.dumps({"extracted_bytes": extracted, "layers": layers}, separators=(",", ":")))


if __name__ == "__main__":
    main()
