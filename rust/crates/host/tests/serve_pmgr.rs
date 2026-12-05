mod common;

use common::{client_hello, Client, Item};
use serde_json::{json, Value};
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::process::{Child, ChildStdin, Command, Stdio};
use wire::{ErrorCode, WireError};

struct Host {
    client: Client<ChildStdin>,
    child: Child,
    home: tempfile::TempDir,
}

impl Drop for Host {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

impl Host {
    fn start(script: Option<&str>) -> Self {
        let home = tempfile::tempdir().expect("home");
        let bin = home.path().join(".local/bin");
        fs::create_dir_all(&bin).expect("bin");
        if let Some(script) = script {
            let path = bin.join("pmgr-redmine");
            fs::write(&path, script).expect("helper");
            fs::set_permissions(&path, fs::Permissions::from_mode(0o700)).expect("permissions");
        }
        let mut child = Command::new(env!("CARGO_BIN_EXE_herdr-host"))
            .arg("serve")
            .env("HOME", home.path())
            .env("PATH", "/usr/bin:/bin")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .expect("serve");
        let mut hello = client_hello(None);
        hello.herdr.session = "phone".into();
        let client = Client::connect(
            child.stdout.take().expect("output"),
            child.stdin.take().expect("input"),
            &hello,
        );
        Self {
            client,
            child,
            home,
        }
    }

    fn call(&mut self, method: &str, args: Value) -> Result<Value, WireError> {
        let id = self.client.open("pmgr", method, &args, false);
        match self.client.item(id) {
            Item::Msg(v) => {
                self.client.ended(id)?;
                Ok(v)
            }
            Item::End(v) => Err(WireError::from_end(&v).expect("wire error")),
            item => panic!("unexpected {item:?}"),
        }
    }
}

#[test]
fn named_helper_reads_json_and_open_uses_the_connected_session() {
    let mut host = Host::start(Some(
        r#"#!/bin/sh
if [ "$1" = --mobile-protocol ]; then echo 1; exit; fi
[ "$1" = mobile ] || exit 2
printf '%s\n' "$2" >> "$HOME/calls"
printf '{"ok":true,"result":'
cat
printf '}\n'
"#,
    ));
    let input = json!({"query":"项目 'a' & b"});
    assert_eq!(
        host.call("issues", input.clone()).expect("list")["result"],
        input
    );
    let response = host
        .call(
            "open",
            json!({"kind":"project","id":"two","herdr_session":"wrong"}),
        )
        .expect("open");
    assert_eq!(response["result"]["herdr_session"], "phone");
    assert_eq!(
        host.call("usage", json!({"force":"yes"}))
            .expect_err("wrong type")
            .code,
        ErrorCode::BadRequest
    );
    assert_eq!(
        host.call("other", json!({})).expect_err("unknown").code,
        ErrorCode::UnknownMethod
    );
    assert_eq!(
        fs::read_to_string(host.home.path().join("calls")).expect("calls"),
        "issues\nopen\n"
    );
}

#[test]
fn missing_or_old_install_keeps_the_rest_of_the_link_available() {
    let mut missing = Host::start(None);
    assert!(!missing.client.hello.services["pmgr"].available);
    assert!(missing.client.hello.services["fs"].available);
    assert_eq!(
        missing
            .call("capabilities", json!({}))
            .expect_err("missing")
            .code,
        ErrorCode::Unavailable
    );
    let mut old = Host::start(Some(
        "#!/bin/sh\nprintf '%s\\n' \"$1\" >> \"$HOME/calls\"\nexit 2\n",
    ));
    for method in ["usage", "capabilities"] {
        assert_eq!(
            old.call(method, json!({})).expect_err("old").code,
            ErrorCode::Unavailable
        );
    }
    assert_eq!(
        fs::read_to_string(old.home.path().join("calls")).expect("probe"),
        "--mobile-protocol\n"
    );
}
