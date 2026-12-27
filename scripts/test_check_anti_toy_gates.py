#!/usr/bin/env python3
"""Unit tests for scripts/check-anti-toy-gates.py Gate B1."""
import importlib.util
from pathlib import Path
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parent / "check-anti-toy-gates.py"
SPEC = importlib.util.spec_from_file_location("check_anti_toy_gates", SCRIPT)
assert SPEC and SPEC.loader
MOD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MOD)


class AntiToyGateB1Tests(unittest.TestCase):
    def _run_b1(self, swift_source: str) -> list[str]:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / "Sources" / "FaberApp" / "SampleView.swift"
            target.parent.mkdir(parents=True)
            target.write_text(swift_source, encoding="utf-8")
            return MOD.check_b1_dead_state(root)

    def test_self_assignment_is_not_counted_as_read(self) -> None:
        violations = self._run_b1(
            """
            struct SampleView {
                @State private var counter = 0
                mutating func bump() {
                    self.counter = 1
                    self.counter += 2
                }
            }
            """
        )
        self.assertEqual(len(violations), 1)
        self.assertIn("counter", violations[0])

    def test_bare_assignment_is_not_counted_as_read(self) -> None:
        violations = self._run_b1(
            """
            struct SampleView {
                @State private var flag = false
                mutating func setFlag() {
                    flag = true
                }
            }
            """
        )
        self.assertEqual(len(violations), 1)
        self.assertIn("flag", violations[0])

    def test_self_read_and_compound_rhs_pass(self) -> None:
        violations = self._run_b1(
            """
            struct SampleView {
                @State private var counter = 0
                @State private var shown = false
                mutating func update() {
                    self.counter = self.counter + 1
                    if self.shown == true { print("ok") }
                }
            }
            """
        )
        self.assertEqual(violations, [])


class AntiToyGateB11Tests(unittest.TestCase):
    def _run_b11(self, swift_source: str) -> list[str]:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / "Tests" / "FaberCLITests" / "SampleTests.swift"
            target.parent.mkdir(parents=True)
            target.write_text(swift_source, encoding="utf-8")
            return MOD.check_b11_no_test_setenv(root)

    def test_rejects_setenv_and_unsetenv_in_tests(self) -> None:
        violations = self._run_b11(
            """
            import Darwin
            func testRace() {
                setenv("FABER_HOME", "/tmp/x", 1)
                unsetenv("FABER_HOME")
            }
            """
        )
        self.assertEqual(len(violations), 2)
        self.assertIn("setenv", violations[0])
        self.assertIn("unsetenv", violations[1])

    def test_ignores_comments_and_string_literals(self) -> None:
        violations = self._run_b11(
            """
            // setenv("FABER_HOME", "/tmp/x", 1)
            /* unsetenv("FABER_HOME") */
            let snippet = "setenv(\\"FABER_HOME\\", \\"/tmp/x\\", 1)"
            """
        )
        self.assertEqual(violations, [])


if __name__ == "__main__":
    unittest.main()
