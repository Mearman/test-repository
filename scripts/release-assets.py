#!/usr/bin/env python3
"""List what a release still lacks, and publish it once it lacks nothing.

release-plz creates each release as a draft. The jobs of `.github/workflows/release-assets.yml` build its files, and the release becomes public only when every file in `ASSETS` is attached, each with a `.sha256` file beside it.

`plan <tag>` writes `missing`, a JSON list of the assets to build, to `GITHUB_OUTPUT`. An asset that is already attached stays as it is, because the Homebrew and Scoop manifests record its checksum.

`publish <tag>` fails and lists what is missing, or publishes the draft. It writes `latest` to `GITHUB_OUTPUT`: whether no published release has a newer version. A release that is already public is left alone.

Needs `gh`, `GITHUB_REPOSITORY` and a token with `contents: write`, without which GitHub hides drafts. `SIGNED_IOS=true` says that the signing secrets of the iOS IPA exist, without which nothing can build it.
"""

import json
import os
import re
import subprocess
import sys
from typing import TypedDict

ASSETS = (
    "cascade-aarch64-linux.tar.gz",
    "cascade-aarch64-macos.tar.gz",
    "cascade-android.apk",
    "cascade-ios-simulator.zip",
    "cascade-relay-aarch64-linux.tar.gz",
    "cascade-relay-aarch64-macos.tar.gz",
    "cascade-relay-x86_64-linux.tar.gz",
    "cascade-relay-x86_64-macos.tar.gz",
    "cascade-x86_64-linux.tar.gz",
    "cascade-x86_64-macos.tar.gz",
    "cascade-x86_64-windows.zip",
)
SIGNED_IOS_ASSET = "cascade-ios.ipa"

TAG = re.compile(r"cascade-v(\d+)\.(\d+)\.(\d+)")


class Asset(TypedDict):
    name: str
    state: str


class Release(TypedDict):
    id: int
    tag_name: str
    draft: bool
    assets: list[Asset]


def expected(signed_ios: bool) -> list[str]:
    return [*ASSETS, SIGNED_IOS_ASSET] if signed_ios else list(ASSETS)


def missing(release: Release, names: list[str]) -> list[str]:
    """The `names` of which `release` lacks the file or its checksum. An upload that broke off leaves an asset in another state than `uploaded`."""
    attached = {asset["name"] for asset in release["assets"] if asset["state"] == "uploaded"}
    return [name for name in names if not {name, f"{name}.sha256"} <= attached]


def version(tag: str) -> tuple[int, ...]:
    match = TAG.fullmatch(tag)
    if match is None:
        sys.exit(f"error: not a release tag: {tag}")
    return tuple(int(part) for part in match.groups())


def find(releases: list[Release], tag: str) -> Release:
    found = [release for release in releases if release["tag_name"] == tag]
    if len(found) != 1:
        sys.exit(f"error: {len(found)} releases have the tag {tag}")
    return found[0]


def is_latest(releases: list[Release], tag: str) -> bool:
    """Whether no public release has a newer version than `tag`. Other crates have had releases of their own, which do not count."""
    public = [version(r["tag_name"]) for r in releases if not r["draft"] and TAG.fullmatch(r["tag_name"])]
    return all(version(tag) >= other for other in public)


def gh_api(*arguments: str) -> str:
    return subprocess.run(["gh", "api", *arguments], check=True, stdout=subprocess.PIPE, text=True).stdout


def output(name: str, value: object) -> None:
    line = f"{name}={json.dumps(value)}"
    print(line)
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as file:
        file.write(f"{line}\n")


def main() -> None:
    if len(sys.argv) != 3 or sys.argv[1] not in ("plan", "publish"):
        sys.exit("usage: release-assets.py plan|publish <tag>")
    command, tag = sys.argv[1:]
    version(tag)
    repository = os.environ["GITHUB_REPOSITORY"]
    pages: list[list[Release]] = json.loads(gh_api("--paginate", "--slurp", f"repos/{repository}/releases?per_page=100"))
    releases = [release for page in pages for release in page]
    release = find(releases, tag)
    lacking = missing(release, expected(os.environ["SIGNED_IOS"] == "true"))

    if command == "plan":
        output("missing", lacking)
        return
    if lacking:
        sys.exit(f"error: {tag} still lacks {', '.join(lacking)}")
    latest = is_latest(releases, tag)
    if release["draft"]:
        gh_api("-X", "PATCH", f"repos/{repository}/releases/{release['id']}", "-F", "draft=false", "-f", f"make_latest={json.dumps(latest)}", "--silent")
        print(f"Published {tag}.")
    output("latest", latest)


if __name__ == "__main__":
    main()
