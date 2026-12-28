#!/usr/bin/env python3
"""Unit tests for scripts/check-anti-toy-gates.py Gate B1."""
import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import _swift_lex  # noqa: E402

SCRIPT = SCRIPTS_DIR / "check-anti-toy-gates.py"
SPEC = importlib.util.spec_from_file_location("check_anti_toy_gates", SCRIPT)
assert SPEC and SPEC.loader
MOD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MOD)

PARITY_SCRIPT = SCRIPTS_DIR / "check-parity-gates.py"
PARITY_SPEC = importlib.util.spec_from_file_location("check_parity_gates", PARITY_SCRIPT)
assert PARITY_SPEC and PARITY_SPEC.loader
PARITY_MOD = importlib.util.module_from_spec(PARITY_SPEC)
PARITY_SPEC.loader.exec_module(PARITY_MOD)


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

    def test_nested_block_comments_stripped_cleanly(self) -> None:
        violations = self._run_b11(
            """
            /* outer /* inner */ let x = setenv("A", "B", 1) */
            let ok = 1
            """
        )
        self.assertEqual(violations, [])

    def test_raw_and_multiline_strings_do_not_desync_lexer(self) -> None:
        violations = self._run_b11(
            '''
            let raw1 = #"... /* not comment ..."#
            let raw2 = ##"still raw \\" quote \\##" /* not comment */ setenv("A", "B", 1)"##
            let multi = """
                /* not comment
                "setenv(\\"A\\", \\"B\\", 1)"
                """
            let real = setenv("REAL", "1", 1)
            '''
        )
        self.assertEqual(len(violations), 1)
        self.assertIn(":8 ", violations[0])


class AntiToyGateB12Tests(unittest.TestCase):
    def _run_b12(self, swift_source: str) -> list[str]:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / "Tests" / "FaberCLITests" / "SampleCLITests.swift"
            target.parent.mkdir(parents=True)
            target.write_text(swift_source, encoding="utf-8")
            return MOD.check_b12_no_unisolated_faber_subprocess(root)

    def test_rejects_unisolated_faber_process(self) -> None:
        violations = self._run_b12(
            """
            struct SampleTests {
                func isolatedSibling() throws {
                    let p = Process()
                    p.executableURL = try currentBuildCLI()
                    p.environment = try TestFaberEnvironment.isolated(root: URL(fileURLWithPath: "/tmp/ok"))
                    try p.run()
                }
                func leaky() throws {
                    let proc = Process()
                    proc.executableURL = try currentBuildCLI()
                    proc.arguments = ["mcp"]
                    try proc.run()
                }
            }
            """
        )
        self.assertEqual(len(violations), 1)
        self.assertIn("[B12]", violations[0])
        self.assertIn("proc", violations[0])

    def test_accepts_test_faber_environment_isolated(self) -> None:
        violations = self._run_b12(
            """
            struct SampleTests {
                func safe() throws {
                    let env = try TestFaberEnvironment.isolated(root: URL(fileURLWithPath: "/tmp/ok"))
                    let proc = Process()
                    proc.executableURL = try currentBuildCLI()
                    proc.arguments = ["status", "--json"]
                    proc.environment = env
                    try proc.run()
                }
            }
            """
        )
        self.assertEqual(violations, [])

    def test_accepts_explicit_faber_home(self) -> None:
        violations = self._run_b12(
            """
            struct SampleTests {
                func safeExplicit() throws {
                    let proc = Process()
                    proc.executableURL = try Self.locateFaberBinary()
                    proc.arguments = ["status", "--json"]
                    proc.environment = ["FABER_HOME": "/tmp/custom", "FABER_CONTROL_MODE": "local"]
                    try proc.run()
                }
            }
            """
        )
        self.assertEqual(violations, [])

    def test_ignores_non_faber_process_helpers(self) -> None:
        violations = self._run_b12(
            """
            struct SampleTests {
                func nonFaber() throws {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
                    try p.run()
                    // let q = Process(); q.executableURL = try currentBuildCLI()
                    let s = "let r = Process(); r.executableURL = try currentBuildCLI()"
                    _ = s
                }
            }
            """
        )
        self.assertEqual(violations, [])

    def test_rejects_unisolated_safe_subprocess_and_direct_faberd_path(self) -> None:
        violations = self._run_b12(
            """
            struct SampleTests {
                func leakySafeSubprocess() throws {
                    let bin = URL(fileURLWithPath: "/tmp/bin").appendingPathComponent("faberd")
                    _ = try SafeSubprocess.run(executableURL: bin, arguments: ["--version"], timeout: 5)
                }
            }
            """
        )
        self.assertEqual(len(violations), 1)
        self.assertIn("SafeSubprocess.run", violations[0])


class SwiftLexTests(unittest.TestCase):
    def test_preserves_line_numbers_across_nested_comments_and_raw_strings(self) -> None:
        src = (
            "line1\n"
            "/* outer\n"
            "   /* inner */\n"
            "   still comment */\n"
            'let s = #"/* keep \\#" me */"#\n'
            "// trailing\n"
            "line7"
        )
        stripped = _swift_lex.strip_comments(src)
        self.assertEqual(stripped.count("\n"), src.count("\n"))
        self.assertIn('#"/* keep \\#" me */"#', stripped)
        self.assertNotIn("still comment", stripped)
        self.assertNotIn("trailing", stripped)

        no_str = _swift_lex.strip_comments_and_strings(src)
        self.assertEqual(no_str.count("\n"), src.count("\n"))
        self.assertNotIn("keep", no_str)
        self.assertTrue(no_str.splitlines()[-1].endswith("line7"))


class ParityGateA2ASTTests(unittest.TestCase):
    def test_catches_aliased_and_direct_subprocess_os_pty_asyncio_calls(self) -> None:
        samples = [
            "import subprocess as sp\nsp.run(['echo', 'hi'])\n",
            "from subprocess import Popen\nPopen(['echo'])\n",
            "from os import system\nsystem('ls')\n",
            "import os\nos.execvp('ls', ['ls'])\n",
            "import os\nos.posix_spawn('/bin/echo', ['/bin/echo'], {})\n",
            "import pty\npty.spawn('/bin/sh')\n",
            "import asyncio\nasync def f(): await asyncio.create_subprocess_exec('ls')\n",
            "from asyncio import create_subprocess_shell\nasync def f(): await create_subprocess_shell('ls')\n",
        ]
        for code in samples:
            with self.subTest(code=code):
                calls = PARITY_MOD.find_python_exec_calls(code)
                self.assertTrue(calls, f"Expected exec detection for:\n{code}")

    def test_ignores_subprocess_patterns_inside_strings_and_docstrings(self) -> None:
        code = '''
"""Example: subprocess.run(['ls']) and os.system('id')."""
MSG = "subprocess.run("
OTHER = 'os.execvp("x", [])'
'''
        self.assertEqual(PARITY_MOD.find_python_exec_calls(code), [])

    def test_syntax_error_fails_closed(self) -> None:
        with self.assertRaises(SyntaxError):
            PARITY_MOD.find_python_exec_calls("def broken(:\n    pass\n")


if __name__ == "__main__":
    unittest.main()
