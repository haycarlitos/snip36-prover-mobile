//! The three transactions snip-36-prover-wasm recorded on Sepolia, executed natively: the PIEs
//! must be the browser's, byte for byte. Then the same inputs damaged in the ways a host can get
//! them wrong: every one must come back as a typed error that quotes nothing.
use std::{fs, path::PathBuf};

use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use snip36_executor::{Execution, ExecutorError, StateRead, execute};

struct Capture {
    proof_input: Value,
    class_input: Value,
    request: Value,
}

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("..")
}

fn pins() -> Value {
    serde_json::from_slice(&fs::read(root().join("executor/pins.json")).unwrap()).unwrap()
}

fn capture(name: &str) -> Capture {
    let pins = pins();
    let dir = pins["captures"]["path"].as_str().unwrap();
    let file = pins["captures"][name]["file"].as_str().unwrap();
    let mut all: Value =
        serde_json::from_slice(&fs::read(root().join(dir).join(file)).unwrap()).unwrap();
    Capture {
        proof_input: all["proof_input"].take(),
        class_input: all["class_input"].take(),
        request: all["request"].take(),
    }
}

fn run(c: &Capture) -> Result<Execution, ExecutorError> {
    execute(
        serde_json::to_vec(&c.proof_input).unwrap(),
        serde_json::to_vec(&c.class_input).unwrap(),
        serde_json::to_vec(&c.request).unwrap(),
    )
}

fn error(c: &Capture) -> ExecutorError {
    match run(c) {
        Ok(_) => panic!("the damaged capture executed"),
        Err(e) => e,
    }
}

fn assert_browser_pie(name: &str) {
    let done = run(&capture(name)).unwrap();
    let sha = format!("{:x}", Sha256::digest(&done.pie_zip));
    assert_eq!(pins()["captures"][name]["pie_sha256"], sha);
    assert!(done.output.iter().all(|felt| felt.starts_with("0x")));
}

#[test]
fn balance_gives_the_browser_pie() {
    assert_browser_pie("balance");
}

#[test]
fn heads_gives_the_browser_pie() {
    assert_browser_pie("heads");
}

#[test]
fn tails_gives_the_browser_pie() {
    assert_browser_pie("tails");
}

#[test]
fn malformed_json_is_invalid_input() {
    let c = capture("heads");
    let ok = |v: &Value| serde_json::to_vec(v).unwrap();
    for bad in [b"".to_vec(), b"{".to_vec(), b"null".to_vec()] {
        assert_eq!(
            execute(ok(&c.proof_input), ok(&c.class_input), bad).err(),
            Some(ExecutorError::InvalidInput)
        );
    }
}

#[test]
fn an_unsigned_transaction_is_rejected() {
    let mut c = capture("heads");
    c.request["transaction"]["signature"] = json!([]);
    assert_eq!(error(&c), ExecutorError::Rejected);
}

#[test]
fn a_wrong_signature_is_rejected() {
    let mut c = capture("heads");
    c.request["transaction"]["signature"] = json!(["0x1", "0x2"]);
    let e = error(&c);
    assert!(
        matches!(e, ExecutorError::Rejected | ExecutorError::Reverted),
        "{e:?}"
    );
}

#[test]
fn another_chain_is_rejected() {
    let mut c = capture("heads");
    c.request["captured_chain_id"] = json!("0x534e5f4d41494e");
    assert_eq!(error(&c), ExecutorError::Rejected);
}

#[test]
fn state_that_does_not_match_the_header_is_rejected() {
    let mut c = capture("heads");
    c.proof_input["header"]["block_hash"] = json!("0x1");
    assert_eq!(error(&c), ExecutorError::Rejected);
}

#[test]
fn missing_state_names_the_read() {
    // A call to a contract the capture never read.
    let mut c = capture("heads");
    c.request["transaction"]["sender_address"] = json!("0x1234");
    assert_eq!(
        error(&c),
        ExecutorError::MissingState {
            read: StateRead::Nonce {
                address: "0x1234".into()
            }
        }
    );
}

#[test]
fn errors_quote_nothing_from_the_transaction() {
    const SECRET: &str = "0x5ec2e75ec2e75ec2e7";
    let mut c = capture("heads");
    let calldata = c.request["transaction"]["calldata"].as_array_mut().unwrap();
    let last = calldata.len() - 1;
    calldata[last] = json!(SECRET);
    let e = error(&c);
    let shown = format!("{e} {e:?}");
    assert!(!shown.contains(&SECRET[2..]), "{shown}");
}
