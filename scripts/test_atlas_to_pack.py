"""Run with python3 -m unittest discover -s scripts -p 'test_atlas_to_pack.py'."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
import uuid
import zipfile

import atlas_to_pack as builder


def spec():
    return {
        "grid": {"x_edges": [0, 21, 40], "y_edges": [0, 30]},
        "size": 64, "padding": 4,
        "packs": [{"key": "test-pack", "name": "Test pack", "items": [
            {"key": "happy", "description": "Happy", "row": 0, "column": 0,
             "aliases": ["yay"], "tags": ["feeling"]},
            {"key": "sad", "description": "Sad", "row": 0, "column": 1}
        ]}]
    }


class PlanTests(unittest.TestCase):
    def test_stable_ids_and_rename(self):
        a = spec()
        plan, size, padding = builder.build_plan(a, 40, 30)
        first = json.loads(plan[0][1])
        a["packs"][0]["name"] = "Renamed"
        a["packs"][0]["items"][0]["name"] = "Renamed item"
        renamed = json.loads(builder.build_plan(a, 40, 30)[0][0][1])
        self.assertEqual(first["id"], "local-" + str(uuid.uuid5(uuid.NAMESPACE_URL,
                         "emojination-station/project-packs/v1/test-pack")))
        self.assertEqual(first["id"], renamed["id"])
        self.assertEqual(first["items"][0]["id"], renamed["items"][0]["id"])
        self.assertEqual(renamed["items"][0]["category"], "Renamed")
        self.assertEqual(plan[0][2][1][1:], (21, 0, 19, 30))
        self.assertEqual((size, padding), (64, 4))

    def test_reject_bad_edges(self):
        a = spec()
        a["grid"]["x_edges"] = [0, 40, 40]
        with self.assertRaisesRegex(ValueError, "strictly increase"):
            builder.build_plan(a, 40, 30)

    def test_reject_duplicate_cells(self):
        a = spec()
        a["packs"][0]["items"][1]["column"] = 0
        with self.assertRaisesRegex(ValueError, "assigned twice"):
            builder.build_plan(a, 40, 30)

    def test_reject_unsafe_key_and_unknown_metadata(self):
        a = spec()
        a["packs"][0]["key"] = "../pack"
        with self.assertRaises(ValueError):
            builder.build_plan(a, 40, 30)
        a = spec()
        a["packs"][0]["items"][0]["assetPath"] = "../../file"
        with self.assertRaises(ValueError):
            builder.build_plan(a, 40, 30)

    def test_equal_grid_and_nondivisible_pixels(self):
        self.assertEqual(builder.edges_for_grid({"rows": 2, "columns": 2}, 5, 5),
                         ([0, 2, 5], [0, 2, 5]))


@unittest.skipUnless(shutil.which("magick"), "ImageMagick 7 not installed")
class BuildTests(unittest.TestCase):
    def test_end_to_end_reproducible_and_no_overwrite(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            atlas, config = root/"atlas.png", root/"spec.json"
            subprocess.run(["magick", "-size", "40x30", "xc:red", "-fill", "blue",
                            "-draw", "rectangle 21,0 39,29", str(atlas)], check=True)
            config.write_text(json.dumps(spec()))
            self.assertEqual(builder.create_zip(atlas, config, root/"a.zip"), (1, 2))
            builder.create_zip(atlas, config, root/"b.zip")
            self.assertEqual((root/"a.zip").read_bytes(), (root/"b.zip").read_bytes())
            with zipfile.ZipFile(root/"a.zip") as z:
                manifest = json.loads(z.read("test-pack.popmojipack/manifest.json"))
                self.assertIsNone(z.testzip())
                self.assertEqual(len(z.namelist()), 3)
                for item in manifest["items"]:
                    data = z.read("test-pack.popmojipack/" + item["assetPath"])
                    output = root/"icon.png"
                    output.write_bytes(data)
                    self.assertEqual(builder.png_size(output), (64,64))
                    self.assertEqual(data[25], 6)  # PNG RGBA color type
            before = (root/"a.zip").read_bytes()
            with self.assertRaisesRegex(ValueError, "never replaced"):
                builder.create_zip(atlas, config, root/"a.zip")
            self.assertEqual(before, (root/"a.zip").read_bytes())

    def test_empty_crop_rollback(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            atlas, config = root/"atlas.png", root/"spec.json"
            subprocess.run(["magick", "-size", "40x30", "xc:none", str(atlas)], check=True)
            config.write_text(json.dumps(spec()))
            with self.assertRaisesRegex(ValueError, "Empty transparent crop"):
                builder.create_zip(atlas, config, root/"a.zip")
            self.assertFalse((root/"a.zip").exists())
            self.assertFalse(list(root.glob(".popmoji-atlas-*")))


if __name__ == "__main__":
    unittest.main()
