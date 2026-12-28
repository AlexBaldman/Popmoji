#!/usr/bin/env python3
"""Build portable Popmoji image packs from an explicitly laid-out PNG atlas."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile
import unicodedata
import uuid
import zipfile

MAX_BYTES = 20 * 1024 * 1024
MAX_DIMENSION = 8192
MAX_MANIFEST_BYTES = 512 * 1024
NAMESPACE_ROOT = "emojination-station/project-packs/v1/"
KEY_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")


def fail(message):
    raise ValueError(message)


def object_fields(obj, required, optional, label):
    if not isinstance(obj, dict):
        fail(f"{label} must be an object")
    missing = set(required) - obj.keys()
    unknown = obj.keys() - set(required) - set(optional)
    if missing or unknown:
        fail(f"{label}: missing {sorted(missing)}, unknown {sorted(unknown)}")


def integer(value, low, high, label):
    if type(value) is not int or not low <= value <= high:
        fail(f"{label} must be an integer from {low} to {high}")
    return value


def clean_text(value, label, limit):
    if not isinstance(value, str):
        fail(f"{label} must be text")
    value = value.strip()
    if not 1 <= len(value) <= limit or any(unicodedata.category(c) == "Cc" for c in value):
        fail(f"{label} must contain 1–{limit} characters without controls")
    return value


def safe_key(value, label):
    if not isinstance(value, str) or not KEY_RE.fullmatch(value):
        fail(f"{label} must be a lowercase slug, max 64 characters (letters, numbers, _, -)")
    return value


def text_list(value, label):
    if not isinstance(value, list) or len(value) > 40:
        fail(f"{label} must be an array of at most 40 strings")
    values = [clean_text(v, label, 100) for v in value]
    return list(dict.fromkeys(values))


def edges_for_grid(grid, width, height):
    if not isinstance(grid, dict):
        fail("grid must be an object")
    if set(grid) == {"rows", "columns"}:
        columns = integer(grid["columns"], 1, min(40, width), "columns")
        rows = integer(grid["rows"], 1, min(40, height), "rows")
        return ([round(width * i / columns) for i in range(columns + 1)],
                [round(height * i / rows) for i in range(rows + 1)])
    if set(grid) != {"x_edges", "y_edges"}:
        fail("grid requires either rows/columns or x_edges/y_edges")
    def check(edges, extent, label):
        if not isinstance(edges, list) or not 2 <= len(edges) <= 41:
            fail(f"{label} requires 2–41 boundaries")
        if any(type(e) is not int for e in edges) or edges[0] != 0 or edges[-1] != extent:
            fail(f"{label} must start at 0 and end at {extent}")
        if any(a >= b for a, b in zip(edges, edges[1:])):
            fail(f"{label} must strictly increase")
        return edges
    return check(grid["x_edges"], width, "x_edges"), check(grid["y_edges"], height, "y_edges")


def png_size(path):
    """Read dimensions without invoking decoders or trusting an extension."""
    if not path.is_file() or path.is_symlink() or not 0 < path.stat().st_size <= MAX_BYTES:
        fail(f"Expected regular PNG file, at most 20 MB: {path}")
    with path.open("rb") as fh:
        header = fh.read(29)
    if len(header) != 29 or header[:16] != b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR":
        fail(f"Not a PNG: {path}")
    width, height = struct.unpack(">II", header[16:24])
    if not 0 < width <= MAX_DIMENSION or not 0 < height <= MAX_DIMENSION:
        fail(f"PNG exceeds 8192 pixels per dimension: {path}")
    return width, height


def unique_json(pairs):
    result = {}
    for key, val in pairs:
        if key in result:
            fail(f"Duplicate JSON field: {key}")
        result[key] = val
    return result


def read_spec(path):
    if not path.is_file() or path.is_symlink() or path.stat().st_size > MAX_MANIFEST_BYTES:
        fail("Spec must be a regular JSON file, at most 512 KiB")
    return json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique_json)


def build_plan(spec, width, height):
    object_fields(spec, ["grid", "packs"], ["size", "padding"], "spec")
    xs, ys = edges_for_grid(spec["grid"], width, height)
    size = integer(spec.get("size", 384), 32, 512, "size")
    padding = integer(spec.get("padding", 24), 0, 256, "padding")
    packs = spec["packs"]
    if not isinstance(packs, list) or not 1 <= len(packs) <= 40:
        fail("packs must be an array of 1–40 packs")
    keys, cells, plan = set(), set(), []
    for pack in packs:
        object_fields(pack, ["key", "name", "items"], [], "pack")
        key = safe_key(pack["key"], "pack key")
        if key in keys:
            fail(f"Duplicate pack key: {key}")
        keys.add(key)
        title = clean_text(pack["name"], "pack name", 80)
        pack_id = "local-" + str(uuid.uuid5(uuid.NAMESPACE_URL, NAMESPACE_ROOT + key))
        if not isinstance(pack["items"], list) or not 1 <= len(pack["items"]) <= 40:
            fail(f"{key}: packs must have 1–40 items")
        seen_items, items, crops = set(), [], []
        for item in pack["items"]:
            object_fields(item, ["key", "description", "row", "column"],
                          ["name", "aliases", "tags", "altText"], "item")
            item_key = safe_key(item["key"], "item key")
            if item_key in seen_items:
                fail(f"Duplicate item key in {key}: {item_key}")
            seen_items.add(item_key)
            row = integer(item["row"], 0, len(ys)-2, "row")
            col = integer(item["column"], 0, len(xs)-2, "column")
            if (row, col) in cells:
                fail(f"Atlas cell is assigned twice: ({row}, {col})")
            cells.add((row, col))
            if len(cells) > 200:
                fail("Preview library supports at most 200 images")
            token = str(uuid.uuid5(uuid.NAMESPACE_URL, NAMESPACE_ROOT + key + "/" + item_key))
            desc = clean_text(item["description"], "description", 180)
            tags = text_list(item.get("tags", []), "tags")
            manifest_item = {
                "id": f"{pack_id}:{token}", "kind": "customEmoji",
                "name": clean_text(item.get("name", item_key), "item name", 120),
                "description": desc, "category": title,
                "aliases": text_list(item.get("aliases", []), "aliases"),
                "tags": list(dict.fromkeys([title] + tags)), "textValue": None,
                "assetPath": token + ".png", "altText": clean_text(item.get("altText", desc), "altText", 180),
                "source": pack_id,
            }
            crops.append((manifest_item["assetPath"], xs[col], ys[row],
                          xs[col+1]-xs[col], ys[row+1]-ys[row]))
            items.append(manifest_item)
        manifest = {"id": pack_id, "name": title, "version": 1, "items": items}
        payload = (json.dumps(manifest, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
        if len(payload) > MAX_MANIFEST_BYTES:
            fail(f"Manifest too large: {key}")
        plan.append((key, payload, crops))
    return plan, size, padding


def magick(args, data=None):
    exe = shutil.which("magick")
    if not exe:
        fail("ImageMagick 7 (magick executable) is required")
    return subprocess.run([exe, "-limit", "memory", "256MiB", "-limit", "map", "512MiB",
                           "-limit", "disk", "1GiB"] + args,
                          check=True, capture_output=True, input=data, timeout=90).stdout


def create_zip(atlas, spec, output):
    atlas, spec, output = Path(atlas), Path(spec), Path(output)
    if output.suffix.lower() != ".zip" or output.exists() or output.is_symlink():
        fail("Output must be a new .zip file; existing paths are never replaced")
    if not output.parent.is_dir():
        fail("Output parent directory must exist")
    width, height = png_size(atlas)
    plan, size, padding = build_plan(read_spec(spec), width, height)
    # Explicit PNG coder and pipe input prevent filenames from being interpreted as
    # ImageMagick scene selectors, URLs, or special image syntax.
    atlas_data = atlas.read_bytes()
    pos = 8
    while pos + 12 <= len(atlas_data):
        length = struct.unpack_from(">I", atlas_data, pos)[0]
        chunk = atlas_data[pos+4:pos+8]
        if chunk == b"acTL":
            fail("Animated PNG atlases are not supported")
        pos += length + 12
        if pos > len(atlas_data):
            fail("Truncated PNG chunk")
        if chunk == b"IEND":
            break
    else:
        fail("PNG has no IEND chunk")
    frames = magick(["PNG:-", "-format", "%w %h\\n", "info:"], atlas_data).decode().splitlines()
    if frames != [f"{width} {height}"]:
        fail("Atlas must decode as one static PNG frame with matching dimensions")
    with tempfile.TemporaryDirectory(prefix=".popmoji-atlas-", dir=output.parent) as tmp:
        stage = Path(tmp)
        # Fixed canvas per atlas keeps relative sizes comparable across cells.
        side = max(max(w, h) for _, _, crops in plan for _, _, _, w, h in crops) + 2*padding
        for key, payload, crops in plan:
            folder = stage / (key + ".popmojipack")
            folder.mkdir()
            (folder / "manifest.json").write_bytes(payload)
            for file_name, x, y, w, h in crops:
                destination = folder / file_name
                geometry = f"{w}x{h}+{x}+{y}"
                image = magick(["PNG:-", "-crop", geometry, "+repage", "-alpha", "on",
                                "-background", "none", "-gravity", "center",
                                "-extent", f"{side}x{side}", "-resize", f"{size}x{size}",
                                "-strip", "PNG32:-"], atlas_data)
                destination.write_bytes(image)
                if png_size(destination) != (size, size):
                    fail(f"Unexpected output dimensions for {key}/{file_name}")
                if float(magick(["PNG:-", "-alpha", "extract", "-format", "%[fx:maxima]", "info:"], image)) == 0:
                    fail(f"Empty transparent crop: {key}, {geometry}")
        archive = stage / "output.zip"
        with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as z:
            for p in sorted(stage.glob("*.popmojipack/*")):
                arc = p.relative_to(stage).as_posix()
                info = zipfile.ZipInfo(arc)
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = 0o100644 << 16
                z.writestr(info, p.read_bytes())
        with zipfile.ZipFile(archive) as z:
            if z.testzip() is not None:
                fail("ZIP CRC validation failed")
        # Same-directory hard link is atomic and refuses an existing destination.
        os.link(archive, output)
    return len(plan), sum(len(crops) for _, _, crops in plan)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("atlas", type=Path)
    parser.add_argument("spec", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    try:
        packs, items = create_zip(args.atlas, args.spec, args.output)
    except (ValueError, OSError, subprocess.SubprocessError) as exc:
        parser.exit(1, f"atlas_to_pack: {exc}\n")
    print(f"Built {packs} packs / {items} images: {args.output}")


if __name__ == "__main__":
    main()
