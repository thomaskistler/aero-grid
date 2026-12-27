# SPDX-License-Identifier: GPL-2.0-only
"""Build a deterministic, source-only AeroGrid installation archive."""
import argparse
import hashlib
from pathlib import Path
import re
import zipfile

ROOT = Path(__file__).resolve().parents[1]
VERSION = re.compile(r'(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)(?:-(?:beta|rc)\.[1-9]\d*)?')
LAYOUTS = {"Default.yaml", "Empty.yaml"}
ASSETS = {
    *(f"aerogrid-mark-{size}.png" for size in (36, 45, 62)),
    *(f"aerogrid-mark-light-{size}.png" for size in (36, 45, 62)),
    *(f"aerogrid-mark-edit-{size}.png" for size in (36, 45, 62)),
    *(f"aerogrid-mark-edit-light-{size}.png" for size in (36, 45, 62)),
    *(f"menu-{icon}-{color}-{size}.png"
      for icon in ("model", "notes", "stats", "theme") for color in ("black", "white") for size in (36, 45, 62)),
    "aerogrid.svg",
    "menu-title.svg",
    *(f"menu-title-{size}.png" for size in (36, 45, 62)),
    "editor-configure-light.png",
    "editor-configure-light.svg",
    "editor-configure.png",
    "editor-configure.svg",
    "LICENSE.txt",
    "material-symbols-LICENSE.txt",
    "satellite.png",
    "satellite.svg",
    "satellite-light.png",
    "satellite-light.svg",
}
THEMES = {"modern-dark.yml", "modern-light.yml"}


def version(source):
    text = (source / "lib/package.lua").read_text()
    matches = re.findall(r'\bversion\s*=\s*"([^"]+)"', text)
    if len(matches) != 1 or not VERSION.fullmatch(matches[0]):
        raise ValueError("Package version must be X.Y.Z, X.Y.Z-beta.N, or X.Y.Z-rc.N")
    return matches[0]


def branch_slug(branch):
    """Maps a Git branch name to the identifier used in its release tag, version, and archive name."""
    if branch == "main":
        raise ValueError("Branch builds are not available for main; use the developer release")
    slug = re.sub(r"[^a-z0-9]+", "-", branch.lower()).strip("-")[:40].rstrip("-")
    if not re.search(r"[a-z]", slug):
        raise ValueError("Branch name must contain a letter")
    return slug


def build_metadata(base, developer_build, branch=None):
    """Returns (tag, version, archive name) for a developer or branch build."""
    if not re.fullmatch(r"[1-9]\d*\.[a-f0-9]{40}", developer_build or ""):
        raise ValueError("Developer build must be RUN_NUMBER.COMMIT_SHA (40 lowercase hex digits)")
    run, commit = developer_build.split(".")
    base = base.split("-")[0]
    if branch is None:
        return "dev", f"{base}-dev.{run}+{commit[:8]}", "AeroGrid-dev.zip"
    slug = branch_slug(branch)
    return f"branch-{slug}", f"{base}-branch.{slug}.{run}+{commit[:8]}", f"AeroGrid-branch-{slug}.zip"


def package(source, output, developer_build=None, branch=None):
    release = version(source)
    archive_name = f"AeroGrid-{release}.zip"
    if developer_build is not None or branch is not None:
        _, release, archive_name = build_metadata(release, developer_build, branch)
    for name in LAYOUTS:
        if not (source / "layouts" / name).is_file():
            raise ValueError(f"Missing bundled layout: {name}")
    for name in ASSETS:
        if not (source / "assets" / name).is_file():
            raise ValueError(f"Missing bundled asset: {name}")
    for name in THEMES:
        if not (source / "themes" / name).is_file():
            raise ValueError(f"Missing bundled theme: {name}")
    files = []
    for path in sorted(source.rglob("*")):
        if path.is_symlink():
            raise ValueError(f"Package source must not contain symlinks: {path}")
        if not path.is_file():
            continue
        relative = path.relative_to(source)
        if relative.parts[0] == "layouts":
            if relative.as_posix() not in {f"layouts/{name}" for name in LAYOUTS}:
                continue
        elif relative.parts[0] == "themes":
            if path.suffix != ".yml":
                raise ValueError(f"Unexpected runtime theme file: {relative}")
        elif relative.parts[0] == "assets":
            if relative.as_posix() not in {f"assets/{name}" for name in ASSETS}:
                raise ValueError(f"Unexpected runtime asset: {relative}")
        elif path.suffix != ".lua":
            raise ValueError(f"Unexpected runtime file: {relative}")
        files.append((path, relative))
    if not (source / "main.lua").is_file():
        raise ValueError("Missing widget main.lua")
    output.mkdir(parents=True, exist_ok=True)
    archive = output / archive_name
    with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as bundle:
        for path, relative in files:
            entry = zipfile.ZipInfo("WIDGETS/AeroGrid/" + relative.as_posix(), (1980, 1, 1, 0, 0, 0))
            entry.compress_type = zipfile.ZIP_DEFLATED
            entry.external_attr = 0o100644 << 16
            data = path.read_bytes()
            if developer_build and relative.as_posix() == "lib/package.lua":
                data = re.sub(rb'\bversion\s*=\s*"[^"]+"', f'version = "{release}"'.encode(), data)
            bundle.writestr(entry, data)
        for name in ("LICENSE",):
            entry = zipfile.ZipInfo(name, (1980, 1, 1, 0, 0, 0))
            entry.compress_type = zipfile.ZIP_DEFLATED
            entry.external_attr = 0o100644 << 16
            bundle.writestr(entry, (ROOT / name).read_bytes())
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    (output / f"{archive.name}.sha256").write_text(f"{digest}  {archive.name}\n")
    return archive


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version-only", action="store_true")
    parser.add_argument("--output", type=Path, default=ROOT / "build/release")
    parser.add_argument("--developer-build", help="Stamp the archive with RUN_NUMBER.COMMIT_SHA")
    parser.add_argument("--branch", help="Build a branch release for this Git branch (needs --developer-build)")
    parser.add_argument("--metadata", action="store_true",
                        help="Print the build's release tag and version instead of packaging")
    args = parser.parse_args()
    try:
        source = ROOT / "src/WIDGETS/AeroGrid"
        if args.version_only:
            print(version(source))
        elif args.metadata:
            print(*build_metadata(version(source), args.developer_build, args.branch)[:2], sep="\t")
        else:
            print(package(source, args.output, args.developer_build, args.branch))
    except (ValueError, OSError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
