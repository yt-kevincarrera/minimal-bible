#!/usr/bin/env python3
"""Build partial updates from already-signed APKs, preserving every target byte."""

import argparse
import hashlib
import io
import json
import re
import struct
import zipfile
from pathlib import Path

from prepare_bible_catalog import write_manifest

ABIS = {"arm64-v8a", "armeabi-v7a", "x86_64", "universal"}
MAGIC = b"MBDELTA1"


def apk_entries(apk):
    """Locate the raw compressed data of each ZIP entry inside the APK."""
    with zipfile.ZipFile(io.BytesIO(apk)) as archive:
        if "AndroidManifest.xml" not in archive.namelist():
            raise ValueError("El archivo no contiene AndroidManifest.xml")
        for entry in sorted(archive.infolist(), key=lambda item: item.header_offset):
            name_size, extra_size = struct.unpack_from("<HH", apk, entry.header_offset + 26)
            offset = entry.header_offset + 30 + name_size + extra_size
            yield entry.filename, offset, entry.compress_size


def make_delta(base, target):
    old = {name: (offset, size) for name, offset, size in apk_entries(base)}
    out = io.BytesIO()
    out.write(MAGIC)
    written = 0

    def literal(end):
        if end > written:
            out.write(b"D" + struct.pack(">I", end - written))
            out.write(memoryview(target)[written:end])

    for name, offset, length in apk_entries(target):
        if name not in old or length < 16:
            continue
        previous, old_length = old[name]
        if length != old_length or memoryview(base)[previous:previous + length] != memoryview(target)[offset:offset + length]:
            continue
        literal(offset)
        out.write(b"C" + struct.pack(">II", previous, length))
        written = offset + length
    literal(len(target))
    out.write(b"E")
    return out.getvalue()


def asset(out, data, suffix, release_url=None, filename=None):
    digest = hashlib.sha256(data).hexdigest()
    relative = (filename or f"{digest}.{suffix}") if release_url else f"apk/{digest}.{suffix}"
    destination = out / relative
    if not destination.exists() or destination.read_bytes() != data:
        destination.write_bytes(data)
    path = f"{release_url}/{relative}" if release_url else relative
    return {"path": path, "bytes": len(data), "sha256": digest}


def package_target(item, version, input_directory, out, release_url=None):
    abi, version_code = item["abi"], item["versionCode"]
    if abi not in ABIS or type(version_code) is not int or not 0 < version_code <= 2100000000:
        raise ValueError(f"Arquitectura o código de versión inválido: {abi}, {version_code}")
    target = (input_directory / item["apk"]).read_bytes()
    entries = {name for name, _, _ in apk_entries(target)}
    if abi != "universal" and f"lib/{abi}/libflutter.so" not in entries:
        raise ValueError(f"El APK no contiene el motor Flutter para {abi}")
    apk = asset(out, target, "apk", release_url, f"LaBiblia-{version}-{abi}.apk")
    updates = {}
    for old_path in item.get("bases", []):
        base = (input_directory / old_path).read_bytes()
        base_digest = hashlib.sha256(base).hexdigest()
        if base_digest == apk["sha256"] or base_digest in updates:
            continue
        delta = make_delta(base, target)
        if len(delta) >= len(target):
            continue
        updates[base_digest] = {"fromSha256": base_digest, **asset(out, delta, "update", release_url)}
        print(f"{abi}: {len(delta):,} bytes desde {Path(old_path).name} ({len(target):,} bytes completos)")
    return {"version": version, "versionCode": version_code, "abi": abi,
            "apk": apk, "updates": list(updates.values())}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("config", type=Path, help="JSON privado con los APK firmados")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--github-release", help="Repositorio owner/repo para adjuntar los archivos al tag vVERSION")
    args = parser.parse_args()
    config = json.loads(args.config.read_text(encoding="utf-8-sig"))
    targets = config["targets"]
    version = config["version"]
    if not version.strip() or len(version) > 30:
        raise ValueError("Nombre de versión inválido")
    if len({item["abi"] for item in targets}) != len(targets):
        raise ValueError("Hay arquitecturas duplicadas")
    release_url = None
    if args.github_release:
        if not re.fullmatch(r"[\w.-]+/[\w.-]+", args.github_release) or not re.fullmatch(r"\d+\.\d+\.\d+", version):
            raise ValueError("El release de GitHub requiere un repositorio owner/repo y una versión X.Y.Z")
        release_url = f"https://github.com/{args.github_release}/releases/download/v{version}"
    (args.out if release_url else args.out / "apk").mkdir(parents=True, exist_ok=True)
    releases = [package_target(item, version, args.config.parent, args.out, release_url) for item in targets]
    write_manifest(args.out / "updates.json", {"schema": 1, "releases": releases})
    print(f"{len(releases)} paquetes listos en {args.out / 'updates.json'}")


if __name__ == "__main__":
    main()
