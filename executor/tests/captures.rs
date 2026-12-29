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
    read(root().join(dir).join(file))
}

fn read(file: PathBuf) -> Capture {
    let mut all: Value = serde_json::from_slice(&fs::read(file).unwrap()).unwrap();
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

/// Captures of the STRK20 pool on mainnet (tools/strk20-capture) hold a viewing key, so they are
/// never published: these tests run where SNIP36_PRIVATE_CAPTURES names their directory.
fn private_captures() -> Vec<(Capture, String)> {
    let Some(dir) = std::env::var_os("SNIP36_PRIVATE_CAPTURES").map(PathBuf::from) else {
        eprintln!("SNIP36_PRIVATE_CAPTURES is not set: nothing tested");
        return vec![];
    };
    let pins: Value = serde_json::from_slice(&fs::read(dir.join("pins.json")).unwrap()).unwrap();
    let pins = pins.as_object().unwrap();
    assert!(!pins.is_empty());
    pins.values()
        .map(|pin| {
            let sha = pin["pie_sha256"].as_str().unwrap();
            (read(dir.join(pin["file"].as_str().unwrap())), sha.into())
        })
        .collect()
}

/// The pool's `__execute__` of one call: [1, pool, selector, length, user, viewing key, ...].
const VIEWING_KEY: usize = 5;

fn assert_hides_the_viewing_key(c: &Capture, e: &ExecutorError) {
    let key = c.request["transaction"]["calldata"][VIEWING_KEY]
        .as_str()
        .unwrap();
    assert!(key.len() > 50, "not a viewing key");
    assert!(!format!("{e} {e:?}").contains(&key[2..]));
}

#[test]
fn private_captures_give_the_browser_pie() {
    for (c, sha) in private_captures() {
        let done = run(&c).unwrap();
        assert_eq!(sha, format!("{:x}", Sha256::digest(&done.pie_zip)));
    }
}

#[test]
fn private_captures_with_a_wrong_signature_fail() {
    for (mut c, _) in private_captures() {
        c.request["transaction"]["signature"] = json!(["0x1", "0x2"]);
        let e = error(&c);
        assert!(
            matches!(e, ExecutorError::Rejected | ExecutorError::Reverted),
            "{e:?}"
        );
        assert_hides_the_viewing_key(&c, &e);
    }
}

#[test]
fn private_captures_with_changed_state_are_rejected() {
    // What a node would do to show a note that is not there.
    for (mut c, _) in private_captures() {
        let reads = c.proof_input["storage_reads"].as_array_mut().unwrap();
        reads.last_mut().unwrap()["value"] = json!("0x1234");
        let e = error(&c);
        assert_eq!(e, ExecutorError::Rejected);
        assert_hides_the_viewing_key(&c, &e);
    }
}

#[test]
fn private_captures_without_a_read_name_it() {
    for (mut c, _) in private_captures() {
        let reads = c.proof_input["storage_reads"].as_array_mut().unwrap();
        let gone = reads.pop().unwrap();
        // The reads and the query that proves them must agree, or the inputs are rejected first.
        let queries = c.proof_input["query"]["contracts_storage_keys"]
            .as_array_mut()
            .unwrap();
        for query in queries {
            if query["contract_address"] == gone["address"] {
                let keys = query["storage_keys"].as_array_mut().unwrap();
                keys.retain(|key| *key != gone["key"]);
            }
        }
        let e = error(&c);
        let ExecutorError::MissingState {
            read: StateRead::Storage { address, key },
        } = &e
        else {
            panic!("{e:?}")
        };
        assert_eq!(
            (&gone["address"], &gone["key"]),
            (&json!(address), &json!(key))
        );
        assert_hides_the_viewing_key(&c, &e);
    }
}
