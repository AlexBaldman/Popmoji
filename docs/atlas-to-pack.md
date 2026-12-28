# Atlas-to-pack builder

Turn one static PNG sprite atlas into one or more **portable local Pack Factory folders** without recreating UUIDs or manually cropping files. The CLI has no Python package dependencies; it uses Python 3.9+ and ImageMagick 7 (the `magick` command). It has no network or GitHub dependency and does not modify the source atlas or the local Popmoji library.

## Quick start

Use a static atlas that you own or have permission to use. Keep sprites centered, separated by transparent space, and arranged on an explicit grid. Save the metadata in a JSON file like this:

```json
{
  "grid": {"rows": 2, "columns": 2},
  "size": 384,
  "padding": 24,
  "packs": [
    {
      "key": "alexpressions",
      "name": "Alexpressions",
      "items": [
        {
          "key": "happy",
          "name": "Happy Alex",
          "description": "Alex celebrating",
          "row": 0,
          "column": 0,
          "aliases": ["yay", "celebrating"],
          "tags": ["alex", "happy"],
          "altText": "Alex smiling and celebrating"
        },
        {
          "key": "locked_in",
          "description": "Alex concentrating",
          "row": 0,
          "column": 1,
          "aliases": ["focus"]
        }
      ]
    }
  ]
}
```

Run:

```sh
python3 scripts/atlas_to_pack.py expressions.png expressions.json expressions.zip
```

Unzip the result. In the Pack Factory preview, choose **Restore Pack Folder…** and select each `.popmojipack` directory individually. The ZIP is transport only; in-app ZIP importing is not implemented. The CLI never overwrites an existing ZIP; select a new filename for a revised export. The running app also refuses duplicate pack IDs, so back up and move the old pack to Trash before restoring a revised copy under the same identity.

## Layout and metadata

- `grid`: either `rows` and `columns` (equal divisions, rounded to whole pixels), or explicit pixel boundaries, such as `{"x_edges":[0,326,625,915,1254],"y_edges":[0,330,650,925,1254]}`. Edge arrays must start at zero, strictly increase, and end at the exact atlas dimension. Rows and columns are zero-based. You may leave cells unused; each selected cell may be assigned only once across all packs.
- `size`: final square output resolution, 32–512 pixels (default 384). `padding`: transparent border added to the largest cell, in source pixels, 0–256 (default 24). All selected cells use the same square canvas before resizing, preserving aspect ratio and relative scale.
- `key`: immutable lower-case slug (letters/numbers/underscore/hyphen, max 64 characters, begins with a letter or number). Pack keys are unique per spec; item keys are unique within a pack. Use a new key for a new identity; keep the key when changing titles, alt text, or artwork. If you change a key, its old favorites will not automatically follow.
- Pack `name` is required (1–80 characters), item `description` is required (1–180), item `name` defaults to the key, and optional `altText` defaults to description. `aliases` and `tags` are optional arrays; aliases are searchable metadata, not currently inline shortcodes for custom images.
- Stable UUIDv5 identities use the existing project collection namespace `emojination-station/project-packs/v1/<pack-key>` and `.../<pack-key>/<item-key>`. This allows the original collection keys to keep the same IDs through future asset revisions.

## Validation and limits

The builder accepts one regular static PNG under 20 MB and no greater than 8192 px per dimension. It rejects animated PNG, duplicate JSON keys, unsafe slugs, repeated cells or identities, out-of-range coordinates, excessive metadata, invalid/empty crops, and existing output files. The limits are 40 images per pack and 200 images per build, matching the current preview. It checks decoded dimensions, outputs RGBA PNGs, strips image metadata, and ZIP-CRC checks the completed archive before atomic no-overwrite publication. On failure, temporary files are cleaned up and no partial output is published. The ZIP has fixed entry timestamps and sorted entries; builds are reproducible for identical inputs and the same ImageMagick version.

This is mechanical atlas extraction: it cannot recognize character likeness, distinguish stray pixels, or certify that a sprite is fully contained in a selected cell. Inspect each icon against light and dark backgrounds at 32 px and 96 px; revise the source atlas or explicit boundaries when needed. A fully opaque source stays opaque within the selected cell. The CLI creates a valid candidate pack, not a quality guarantee or an entitlement to upload it to a third-party service.

## Checks

```sh
python3 -m unittest discover -s scripts -p 'test_atlas_to_pack.py' -v
```

The unit tests require Python only; integration tests use ImageMagick and skip if it is absent. macOS restore, search, clipboard behavior, and actual in-host rendering remain separate acceptance gates in [local-pack-factory.md](local-pack-factory.md).
