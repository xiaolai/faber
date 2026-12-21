"""Exercise the coverage gate without a Rattle toolchain."""
from copy import deepcopy
import json
import unittest

import run


class CoverageTests(unittest.TestCase):
    def test_truncated_success_reports_are_rejected(self):
        atlas = json.loads(run.ATLAS.read_text())
        hashes = dict(modelSha256="a"*64, rustSha256="b"*64)
        ux = dict(models=atlas["models"], sweeps=atlas["sweeps"], rejected=list(atlas["models"]),
                  cases={k: run.preflight.prod(map(len, v)) for k, v in run.preflight.VECTORS.items()},
                  rustSha256=hashes["rustSha256"])
        assurance = run.assurance
        source = assurance.SOURCE.read_bytes()
        mutants = {k: dict(sourceSha256=assurance.digest(source.replace(a.encode(), b.encode())),
                           binarySha256="d"*64, differences=1, firstDifference=0)
                   for k,(a,b) in assurance.MUTATIONS.items()}
        replay_source = (assurance.HERE / "replay.rs").read_bytes()
        console = dict(sourceSha256=assurance.digest(source), vectorsSha256=assurance.VECTOR_SHA,
                       replaySha256=assurance.digest(replay_source), modelSha256="e"*64,
                       binarySha256="a"*64, transitionCases=4096, regionCases=40, geometryCases=24,
                       divergences=0, rejected=mutants)
        report = dict(console=console, **hashes, uxAtlas=ux, rattleCommit=atlas["rattle_commit"], depth=8,
                      comparison=dict(ok=True, transitions=5031, searchStates=50, traceSha256="c"*64),
                      domains={k: dict(ok=True, **counts, **hashes) for k, counts in run.DOMAINS.items()})
        run.check_coverage(report)
        for path, value in [
            ("console.binarySha256", ""), ("console.replaySha256", "f"*64),
            ("console.modelSha256", ""), ("console.rejected.staleSave.binarySha256", "xyz"),
            ("console.rejected.staleSave.firstDifference", 4160), ("console.rejected.staleSave.differences", True),
            ("console.divergences", False), ("console.geometryCases", 24.0), ("console.extra", 1),
            ("console.rejected.staleSave.extra", 1),
            ("console.divergences", 1), ("console.rejected", {}),
            ("console.rejected.staleSave.differences", 0), ("console.sourceSha256", "f"*64),
            ("comparison.transitions", 1), ("uxAtlas.models", {}), ("uxAtlas.sweeps", {}),
            ("uxAtlas.rejected", []), ("uxAtlas.cases", {}), ("modelSha256", ""),
            ("domains.workbench.rustSha256", "missing"),
            *((f"domains.{domain}", {"ok": True}) for domain in run.DOMAINS),
        ]:
            with self.subTest(path=path):
                broken = deepcopy(report)
                node = broken
                *keys, field = path.split(".")
                for key in keys:
                    node = node[key]
                node[field] = value
                with self.assertRaises(ValueError):
                    run.check_coverage(broken)


if __name__ == "__main__":
    unittest.main()
