//! The phone workbench calls the signed-in user's local pmgr helper over this session.

use crate::backend::herdr::{is_safe_session, socket_path};
use crate::{Class, MethodKind, MethodSpec, Service, StreamCtx};
use serde_json::{json, Map, Value};
use std::io::{Read, Write};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitStatus, Stdio};
use std::sync::{mpsc, Mutex};
use std::thread;
use std::time::{Duration, Instant, SystemTime};
use wire::{ClientHello, ErrorCode, HerdrHello, ServiceStatus, WireError};

const HELPER: &str = "pmgr-redmine";
const NEED_HELPER: &str = "Install pmgr-redmine with mobile workbench protocol 1 on this machine.";
const MAX_INPUT: usize = 4096;

const fn call(
    name: &'static str,
    summary: &'static str,
    args: &'static str,
    result: &'static str,
) -> MethodSpec {
    MethodSpec {
        name,
        kind: MethodKind::Call,
        class: Class::Interactive,
        summary,
        args_example: args,
        result_example: result,
    }
}

const LIST: &str = r#"{"ok":true,"result":{"items":[],"count":0}}"#;
static METHODS: &[MethodSpec] = &[
    call(
        "capabilities",
        "Workbench protocol and known Herdr target bindings",
        "{}",
        r#"{"ok":true,"result":{"protocol":1,"herdr_session":"pmgr","bindings":[]}}"#,
    ),
    call(
        "issues",
        "Open Redmine issues assigned to the current user",
        r#"{"query":"login"}"#,
        LIST,
    ),
    call(
        "issue",
        "Issue detail, effective project binding and workspace",
        r#"{"redmine_id":"office","id":"42"}"#,
        r#"{"ok":true,"result":{"issue_id":"42","project_binding":{"source":"none"}}}"#,
    ),
    call(
        "projects",
        "Registered projects on this machine",
        "{}",
        LIST,
    ),
    call(
        "workspaces",
        "Registered workspaces on this machine",
        "{}",
        LIST,
    ),
    call(
        "bind",
        "Set a missing main project for one issue",
        r#"{"redmine_id":"office","id":"42","project_id":"game"}"#,
        r#"{"ok":true,"result":{"main_project":{"id":"game"}}}"#,
    ),
    call(
        "open",
        "Reopen a target in the connected Herdr session without desktop focus",
        r#"{"kind":"project","id":"game"}"#,
        r#"{"ok":true,"result":{"session":"pmgr","workspace_id":"w1","tab_id":"w1:t1","pane_id":"w1:p1","terminal_id":"term_example"}}"#,
    ),
    call(
        "usage",
        "Desktop usage for this machine's current accounts",
        r#"{"cached_only":true}"#,
        r#"{"ok":false,"code":"USAGE_NO_CACHE","message":"No matching usage snapshot"}"#,
    ),
];

#[derive(PartialEq, Eq)]
struct Installed {
    path: PathBuf,
    device: u64,
    inode: u64,
    size: u64,
    changed: Option<SystemTime>,
}

fn helper() -> Option<PathBuf> {
    let mut dirs = Vec::new();
    if let Some(home) = std::env::var_os("HOME") {
        dirs.push(PathBuf::from(home).join(".local/bin"));
    }
    if let Some(path) = std::env::var_os("PATH") {
        dirs.extend(std::env::split_paths(&path));
    }
    dirs.retain(|p| p.is_absolute());
    keeper::search::which(HELPER, &dirs)
}

#[derive(Default)]
pub struct PmgrService {
    protocol: Mutex<Option<(Installed, bool)>>,
}

impl PmgrService {
    fn compatible(&self, path: &Path, cancelled: &dyn Fn() -> bool) -> Result<bool, WireError> {
        let meta = std::fs::metadata(path)
            .map_err(|_| WireError::new(ErrorCode::Unavailable, NEED_HELPER))?;
        let installed = Installed {
            path: path.to_owned(),
            device: meta.dev(),
            inode: meta.ino(),
            size: meta.len(),
            changed: meta.modified().ok(),
        };
        {
            let cache = self.protocol.lock().unwrap_or_else(|e| e.into_inner());
            if let Some((binary, enabled)) = cache.as_ref() {
                if *binary == installed {
                    return Ok(*enabled);
                }
            }
        }
        let (status, version) = invoke(
            path,
            &["--mobile-protocol"],
            &[],
            128,
            Duration::from_secs(3),
            cancelled,
        )?;
        let enabled = status.success() && version.trim_ascii() == b"1";
        *self.protocol.lock().unwrap_or_else(|e| e.into_inner()) = Some((installed, enabled));
        Ok(enabled)
    }
}

impl Service for PmgrService {
    fn name(&self) -> &'static str {
        "pmgr"
    }

    fn methods(&self) -> &'static [MethodSpec] {
        METHODS
    }

    fn availability(&self, _: &ClientHello) -> ServiceStatus {
        if helper().is_some() {
            ServiceStatus::available()
        } else {
            ServiceStatus::unavailable(NEED_HELPER)
        }
    }

    fn open(&self, method: &str, ctx: &StreamCtx) -> Result<Value, WireError> {
        let input = request(method, ctx.args(), &ctx.hello().herdr, ctx.home())?;
        let path = helper().ok_or_else(|| WireError::new(ErrorCode::Unavailable, NEED_HELPER))?;
        let cancelled = || ctx.cancelled();
        if !self.compatible(&path, &cancelled)? {
            return Err(WireError::new(ErrorCode::Unavailable, NEED_HELPER));
        }
        let (status, bytes) = invoke(
            &path,
            &["mobile", method],
            &input,
            wire::MAX_PAYLOAD,
            Duration::from_secs(90),
            &cancelled,
        )?;
        let reply: Value = serde_json::from_slice(&bytes).map_err(|_| {
            WireError::new(ErrorCode::Failed, "Invalid response from pmgr-redmine.")
        })?;
        match reply["ok"].as_bool() {
            Some(true) if status.success() && reply["result"].is_object() => Ok(reply),
            Some(false) if reply["code"].is_string() && reply["message"].is_string() => Ok(reply),
            _ => Err(WireError::new(
                ErrorCode::Failed,
                "Incomplete response from pmgr-redmine.",
            )),
        }
    }
}

fn request(
    method: &str,
    value: &Value,
    herdr: &HerdrHello,
    home: &Path,
) -> Result<Vec<u8>, WireError> {
    let bad = || WireError::new(ErrorCode::BadRequest, "Invalid workbench arguments.");
    let args = value.as_object().ok_or_else(bad)?;
    let allowed: &[&str] = match method {
        "capabilities" => &[],
        "projects" | "workspaces" | "issues" => &["query"],
        "issue" => &["redmine_id", "id"],
        "bind" => &["redmine_id", "id", "project_id"],
        "open" => &["kind", "id", "redmine_id", "herdr_session"],
        "usage" => &["force", "cached_only"],
        _ => {
            return Err(WireError::new(
                ErrorCode::UnknownMethod,
                "Unknown workbench method.",
            ))
        }
    };
    if args.keys().any(|key| !allowed.contains(&key.as_str())) {
        return Err(bad());
    }
    let required = |key: &str| {
        args.get(key)
            .and_then(Value::as_str)
            .is_some_and(|s| !s.trim().is_empty())
    };
    let mut input: Map<String, Value> = args.clone();
    match method {
        "projects" | "workspaces" | "issues"
            if args.get("query").is_some_and(|v| !v.is_string()) =>
        {
            return Err(bad())
        }
        "usage" if args.values().any(|v| !v.is_boolean()) => return Err(bad()),
        "issue" | "bind"
            if !required("id")
                || !required("redmine_id")
                || (method == "bind" && !required("project_id")) =>
        {
            return Err(bad())
        }
        "open" => {
            if !required("id")
                || !matches!(
                    value["kind"].as_str(),
                    Some("project" | "workspace" | "issue")
                )
                || (value["kind"] == "issue" && !required("redmine_id"))
            {
                return Err(bad());
            }
            if !is_safe_session(&herdr.session) || !same_socket(herdr, home) {
                return Err(WireError::new(
                    ErrorCode::BadRequest,
                    "This connection does not use the named Herdr session's socket.",
                ));
            }
            input.insert("herdr_session".into(), json!(herdr.session));
        }
        _ => {}
    }
    let bytes = serde_json::to_vec(&input).map_err(|_| bad())?;
    if bytes.len() > MAX_INPUT {
        return Err(WireError::new(
            ErrorCode::TooLarge,
            "Workbench request is too large.",
        ));
    }
    Ok(bytes)
}

fn same_socket(herdr: &HerdrHello, home: &Path) -> bool {
    let Some(custom) = herdr.socket.as_deref().filter(|s| !s.is_empty()) else {
        return true;
    };
    let xdg = std::env::var_os("XDG_CONFIG_HOME").map(PathBuf::from);
    let Ok(expected) = socket_path(None, &herdr.session, xdg.as_deref(), Some(home)) else {
        return false;
    };
    let custom = Path::new(custom);
    custom == expected
        || custom
            .canonicalize()
            .ok()
            .zip(expected.canonicalize().ok())
            .is_some_and(|(a, b)| a == b)
}

fn invoke(
    path: &Path,
    args: &[&str],
    input: &[u8],
    limit: usize,
    timeout: Duration,
    cancelled: &dyn Fn() -> bool,
) -> Result<(ExitStatus, Vec<u8>), WireError> {
    if cancelled() {
        return Err(WireError::new(
            ErrorCode::Cancelled,
            "Workbench request cancelled.",
        ));
    }
    let mut child = Command::new(path)
        .args(args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|_| WireError::new(ErrorCode::Unavailable, NEED_HELPER))?;
    let start = Instant::now();
    let outcome = (|| {
        let stdout = child
            .stdout
            .take()
            .ok_or_else(|| WireError::new(ErrorCode::Failed, "Cannot read helper output."))?;
        let (tx, rx) = mpsc::sync_channel(1);
        thread::spawn(move || {
            let mut out = Vec::new();
            let read = stdout.take(limit as u64 + 1).read_to_end(&mut out);
            let _ = tx.send(read.map(|_| out));
        });
        if let Some(mut stdin) = child.stdin.take() {
            stdin
                .write_all(input)
                .map_err(|_| WireError::new(ErrorCode::Failed, "Cannot write helper input."))?;
        }
        let mut output = None;
        loop {
            if cancelled() {
                return Err(WireError::new(
                    ErrorCode::Cancelled,
                    "Workbench request cancelled.",
                ));
            }
            if start.elapsed() >= timeout {
                return Err(WireError::new(
                    ErrorCode::Stalled,
                    "Workbench request timed out. Refresh the workspace list to check its state.",
                ));
            }
            if output.is_none() {
                match rx.recv_timeout(Duration::from_millis(30)) {
                    Ok(Ok(v)) if v.len() <= limit => output = Some(v),
                    Ok(Ok(_)) => {
                        return Err(WireError::new(
                            ErrorCode::TooLarge,
                            "Workbench reply is too large.",
                        ))
                    }
                    Err(mpsc::RecvTimeoutError::Timeout) => continue,
                    _ => {
                        return Err(WireError::new(
                            ErrorCode::Failed,
                            "Cannot read helper output.",
                        ))
                    }
                }
            }
            if let Some(status) = child
                .try_wait()
                .map_err(|_| WireError::new(ErrorCode::Failed, "Cannot wait for helper."))?
            {
                return Ok((status, output.take().unwrap_or_default()));
            }
            thread::sleep(Duration::from_millis(15));
        }
    })();
    if outcome.is_err() {
        let _ = child.kill();
        let _ = child.wait();
    }
    outcome
}
