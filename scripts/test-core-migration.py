import hashlib
from pathlib import Path
import runpy
import tempfile
import unittest

audit = runpy.run_path(str(Path(__file__).with_name("audit-core-migration.py")))["audit"]


class MigrationGate(unittest.TestCase):
    def test_review_is_bound_to_content_and_inventory(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / "Sources/View.swift"
            path.parent.mkdir()
            path.write_text("import SwiftUI")
            entry = dict(role="presentation", reason="Test view", sha256=hashlib.sha256(path.read_bytes()).hexdigest())
            review = {"Sources/View.swift": entry}
            self.assertFalse(audit(root, {})["hostReviewComplete"])
            self.assertTrue(audit(root, review)["hostReviewComplete"])
            entry["role"] = "business"
            self.assertFalse(audit(root, review)["hostReviewComplete"])
            entry["role"] = "presentation"
            code = root / "conformance/rule.py"
            code.parent.mkdir()
            code.write_text("def decide(): return True")
            self.assertFalse(audit(root, review)["hostReviewComplete"])
            code.unlink()
            path.write_text("func decide() -> Bool { true }")
            self.assertEqual(audit(root, review)["counts"], {"changed": 1})
            path.unlink()
            self.assertFalse(audit(root, review)["hostReviewComplete"])


if __name__ == "__main__":
    unittest.main()
