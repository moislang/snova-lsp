"""Select the next release from VERSION and both legacy and v-prefixed tags."""
import re
import subprocess
import sys
from pathlib import Path


def key(version):
    number = r"(0|[1-9][0-9]*)"
    match = re.fullmatch(rf"{number}\.{number}\.{number}(?:-(alpha|beta|rc)\.{number})?", version)
    if not match:
        return None
    major, minor, patch, channel, serial = match.groups()
    return (int(major), int(minor), int(patch),
            ("alpha", "beta", "rc", None).index(channel), int(serial or 0))


def select_version(request, current, tags):
    baseline = key(current)
    if baseline is None:
        raise ValueError("Invalid VERSION")
    for tag in tags:
        candidate = key(tag[1:] if tag.startswith("v") else tag)
        if candidate:
            baseline = max(baseline, candidate)
    if request in ("major", "minor", "patch"):
        index = ("major", "minor", "patch").index(request)
        parts = list(baseline[:3])
        parts[index] += 1
        parts[index + 1:] = [0] * (2 - index)
        return ".".join(map(str, parts))
    version = request[1:] if request.startswith("v") else request
    requested = key(version)
    if requested is None or requested <= baseline:
        raise ValueError("Choose patch, minor, major or a version newer than VERSION and all release tags")
    return version


if __name__ == "__main__":
    tags = subprocess.check_output(["git", "tag", "--list"], text=True).splitlines()
    try:
        print(select_version(sys.argv[1], Path("VERSION").read_text().strip(), tags))
    except ValueError as error:
        sys.exit(str(error))
