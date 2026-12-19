use std::io::Write;
use std::process::{Command, Output, Stdio};

fn run(mode: &str, input: &[u8]) -> Output {
    let mut child = Command::new(env!("CARGO_BIN_EXE_faber-review-core"))
        .arg(mode)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    child.stdin.take().unwrap().write_all(input).unwrap();
    child.wait_with_output().unwrap()
}

#[test]
fn batch_json_rows_are_independent() {
    let rows=b"0 0 0 1 10 1 0 0\n1 1 90010 2 11 1 1 0\n1 1 90011 3 11 1 1 0\n1 1 90011 4 11 1 1 0\n1 1 90011 5 11 0 0 1\n1 1 90011 6 11 2 1 0";
    let result = run("--json", rows);
    assert!(result.status.success());
    assert_eq!(result.stdout,b"[1,1,1,90010,0]\n[1,1,1,90011,0]\n[1,0,1,0,0]\n[1,1,1,90011,0]\n[1,1,1,90011,1]\n[0,1,1,90011,0]\n");
}

#[test]
fn invalid_rows_and_flags_fail_closed() {
    for input in [
        "\n",
        "0 0 0 1 0 0 0",
        "0 0 0 1 1 1 1 1 1",
        "0 0 0 7 1 1 1 1",
        "0 0 0 1 0 0 0 2",
        "0 0 0 1 -1 1 1 1",
        "0 0 0 1 18446744073709551616 1 1 1",
        &"1".repeat(1024),
    ] {
        let result = run("--json", input.as_bytes());
        assert!(!result.status.success());
        assert!(result.stdout.is_empty());
    }
    assert!(!run("--bogus", b"").status.success());
}

#[test]
fn numeric_protocol_preserves_rejected_state() {
    let result = run("--plain", b"7 1 100 2 100 7 1 0\n0 0 0 1 1 0 0 0\n");
    assert!(result.status.success());
    assert_eq!(result.stdout, b"0 7 1 100 0\n0 0 0 0 0\n");
}
