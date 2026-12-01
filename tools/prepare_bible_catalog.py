#!/usr/bin/env python3
"""Prepare immutable book downloads from your authorized local editions."""

import argparse
import hashlib
import json
import re
from pathlib import Path

from fetch_bible import JKEYS


def encode(data):
    return json.dumps(data, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")


def write_manifest(path, data):
    pending = path.with_suffix(".tmp")
    pending.write_bytes(encode(data))
    pending.replace(path)


def references(entries, maximum):
    if not isinstance(entries, dict) or not entries:
        raise ValueError("El libro contiene un capítulo o una lista de referencias vacía")
    for key, value in entries.items():
        if not re.fullmatch(r"[1-9][0-9]*", key) or int(key) > maximum:
            raise ValueError(f"Referencia inválida: {key}")
        yield key, value


def validate_verses(verses):
    if not isinstance(verses, dict) or not verses:
        raise ValueError("Capítulo vacío")
    occupied = set()
    for label, text in verses.items():
        if not re.fullmatch(r"[1-9][0-9]{0,2}(?:-[1-9][0-9]{0,2})?", label):
            raise ValueError(f"Referencia inválida: {label}")
        bounds = [int(n) for n in label.split("-")]
        if len(bounds) == 2 and bounds[0] >= bounds[1]:
            raise ValueError(f"Rango inválido: {label}")
        numbers = range(bounds[0], bounds[-1] + 1)
        if not occupied.isdisjoint(numbers) or not isinstance(text, str) or not text.strip():
            raise ValueError(f"Versículo inválido: {label}")
        occupied.update(numbers)


def package_edition(item, input_directory, output):
    edition_id = item["id"]
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,63}", edition_id) or edition_id == "bundled":
        raise ValueError(f"Identificador inválido: {edition_id}")
    name, credit = item["name"], item["credit"]
    if not name.strip() or len(name) > 120 or len(credit) > 2000:
        raise ValueError(f"Nombre o crédito inválido: {edition_id}")

    source = input_directory / item["source"]
    raw = source.read_bytes()
    books = json.loads(raw.decode("utf-8-sig"))
    numbered = [str(book) for book in range(1, len(JKEYS) + 1)]
    keys = numbered if set(books) == set(numbered) else JKEYS
    if set(books) != set(keys):
        raise ValueError(f"{edition_id} debe tener exactamente los 66 libros admitidos")

    files = []
    for index, key in enumerate(keys, start=1):
        chapters = {}
        for chapter, verses in references(books[key], 200):
            validate_verses(verses)
            chapters[chapter] = verses
        if set(chapters) != {str(n) for n in range(1, len(chapters) + 1)}:
            raise ValueError(f"Capítulos incompletos en {key}")
        payload = encode({"bookId": index, "chapters": chapters})
        digest = hashlib.sha256(payload).hexdigest()
        if len(payload) > 2 * 1024 * 1024:
            raise ValueError(f"Tamaño del libro fuera de rango: {key}")
        relative = f"books/{digest}.json"
        destination = output / relative
        if not destination.exists() or destination.read_bytes() != payload:
            destination.write_bytes(payload)
        files.append({"id": index, "path": relative, "bytes": len(payload), "sha256": digest})
    return {"id": edition_id, "name": name, "credit": credit, "books": files}


def bundle_edition(item, input_directory, assets):
    source = json.loads((input_directory / item["source"]).read_text(encoding="utf-8-sig"))
    if "1" in source:
        source = {name: source[str(index)] for index, name in enumerate(JKEYS, start=1)}
    payload = encode(source)
    (assets / "rv1960.json").write_bytes(payload)
    write_manifest(assets / "edition.json", {
        "id": item["id"], "name": item["name"], "credit": item["credit"],
        "sha256": hashlib.sha256(payload).hexdigest(),
    })


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("config", type=Path, help="JSON privado con la lista de ediciones")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--bundle", help="ID de la edición que se incluirá para lectura offline inicial")
    args = parser.parse_args()
    config = json.loads(args.config.read_text(encoding="utf-8-sig"))
    editions = config["editions"]
    if len({item["id"] for item in editions}) != len(editions):
        raise ValueError("Hay ediciones duplicadas")
    (args.out / "books").mkdir(parents=True, exist_ok=True)
    prepared = [package_edition(item, args.config.parent, args.out) for item in editions]
    if args.bundle:
        bundled = next((item for item in editions if item["id"] == args.bundle), None)
        if bundled is None:
            raise ValueError("La edición preinstalada debe figurar en el catálogo")
        bundle_edition(bundled, args.config.parent, Path(__file__).resolve().parents[1] / "assets/data")
    catalog = [item for item in prepared if item["id"] != args.bundle]
    write_manifest(args.out / "bibles.json", {"schema": 1, "editions": catalog})
    print(f"{len(catalog)} ediciones descargables en {args.out / 'bibles.json'}")


if __name__ == "__main__":
    main()
