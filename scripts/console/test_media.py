import json
import tempfile
import unittest
from pathlib import Path
from media import generate, outputs


class MediaTest(unittest.TestCase):
    def test_submit(self):
        for kind in ("image", "video"):
            with tempfile.TemporaryDirectory() as d:
                path = Path(d) / "flow.json"
                path.write_text(json.dumps({"1":{"inputs":{"text":"{{prompt}}"}}}))
                def send(route, data):
                    self.assertEqual(route, "/prompt")
                    self.assertEqual(data["prompt"]["1"]["inputs"]["text"], 'texto "útil"')
                    return {"prompt_id":"abc"}
                self.assertEqual(generate(kind, 'texto "útil"', path, send), "abc")
                path.write_text("{}")
                with self.assertRaises(ValueError):
                    generate(kind, "oi", path, send)

    def test_outputs(self):
        self.assertIn("clipe.mp4", outputs("abc", lambda route: {"abc":{"outputs":{
            "1":{"videos":[{"filename":"clipe.mp4","type":"output","subfolder":""}]}}}}))
        with self.assertRaises(ValueError):
            outputs("../x", lambda path: {})
