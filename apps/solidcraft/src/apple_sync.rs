//! Apple document transport is isolated in a native helper. CAD stays in Rust.
use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::path::PathBuf;
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::mpsc::{Receiver, sync_channel};
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use solidcraft_ui_egui::{SolveApp, nearby_sync, ui_kit};

const MAX_LINE: u64 = 1024 * 1024;
const HELPER: &[u8] = include_bytes!(env!("SOLIDCRAFT_SYNC_HELPER"));

struct Process {
    child: Child,
    input: ChildStdin,
    events: Receiver<Value>,
}

impl Process {
    fn start(ctx: egui::Context) -> Result<Self, String> {
        let mut hash = DefaultHasher::new();
        HELPER.hash(&mut hash);
        let root = std::env::var_os("HOME").map(PathBuf::from).ok_or("missing user home")?.join("Library/Application Support/SolidCraft/SyncHelpers");
        std::fs::DirBuilder::new().recursive(true).mode(0o700).create(&root).map_err(|e| e.to_string())?;
        let path = root.join(format!("sync-{:016x}", hash.finish()));
        if !path.exists() {
            let mut output = std::fs::OpenOptions::new().write(true).create_new(true).mode(0o700).open(&path).map_err(|e| e.to_string())?;
            output.write_all(HELPER).and_then(|_| output.sync_all()).map_err(|e| e.to_string())?;
        }
        let info = std::fs::symlink_metadata(&path).map_err(|e| e.to_string())?;
        if !info.is_file() || info.file_type().is_symlink() || info.permissions().mode() & 0o022 != 0 {
            return Err("invalid sync helper permissions".into());
        }
        let bundled = std::env::current_exe()
            .ok()
            .and_then(|exe| exe.parent().map(|folder| folder.join("solidcraft-sync-helper")))
            .filter(|helper| helper.is_file());
        let mut child = Command::new(bundled.unwrap_or(path))
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| e.to_string())?;
        let input = child.stdin.take().ok_or("sync helper input unavailable")?;
        let output = child.stdout.take().ok_or("sync helper output unavailable")?;
        let (tx, events) = sync_channel(64);
        std::thread::Builder::new()
            .name("apple-sync-events".into())
            .spawn(move || {
                let mut reader = BufReader::new(output);
                loop {
                    let mut line = Vec::new();
                    let result = reader.by_ref().take(MAX_LINE + 1).read_until(b'\n', &mut line);
                    if !matches!(result, Ok(n) if n > 0 && n as u64 <= MAX_LINE && line.last() == Some(&b'\n')) {
                        break;
                    }
                    if let Ok(value) = serde_json::from_slice(&line) {
                        if tx.send(value).is_err() {
                            break;
                        }
                        ctx.request_repaint();
                    }
                }
                let _ = tx.send(json!({"event":"failed","message":"ui.sync.disconnected"}));
                ctx.request_repaint();
            })
            .map_err(|e| e.to_string())?;
        Ok(Self { child, input, events })
    }

    fn send(&mut self, value: Value) -> Result<(), String> {
        let bytes = serde_json::to_vec(&value).map_err(|e| e.to_string())?;
        if bytes.len() as u64 > MAX_LINE {
            return Err("sync control message too large".into());
        }
        self.input.write_all(&bytes).and_then(|_| self.input.write_all(b"\n")).and_then(|_| self.input.flush()).map_err(|e| e.to_string())
    }
}

impl Drop for Process {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

struct Checkpoint {
    token: String,
    publish_sent: bool,
    save_attempted: bool,
    was_editing: bool,
    started: Instant,
}
struct Incoming {
    token: String,
    project: String,
    path: String,
    reload: nearby_sync::Reload,
    was_editing: bool,
}

#[derive(Default)]
pub struct AppleSync {
    process: Option<Process>,
    initialized: bool,
    pub visible: bool,
    pairing: String,
    automatic_pairing_disabled: bool,
    cloud: String,
    peers: Vec<(String, String)>,
    history: Vec<Value>,
    projects: Vec<Value>,
    opening: Option<(String, Receiver<Value>)>,
    project: Option<String>,
    project_path: Option<String>,
    attached_path: Option<String>,
    attaching: Option<(String, bool, Instant)>,
    stale_copy: bool,
    status: String,
    checkpoint: Option<Checkpoint>,
    incoming: Option<Incoming>,
    pending_receive: Option<Value>,
    last_published: Option<(String, u64)>,
    publishing: Option<(String, u64)>,
    last_change: Option<(u64, Instant)>,
    picker: Option<Receiver<Option<PathBuf>>>,
}

impl AppleSync {
    fn send(&mut self, message: Value) {
        if let Some(process) = &mut self.process
            && let Err(error) = process.send(message)
        {
            self.status = error;
        }
    }

    fn enable(&mut self, ctx: &egui::Context) {
        if self.process.is_none() {
            match Process::start(ctx.clone()) {
                Ok(process) => self.process = Some(process),
                Err(error) => {
                    self.status = error;
                    return;
                }
            }
        }
        if let Some(marker) = Self::enabled_marker() {
            if let Some(parent) = marker.parent() {
                let _ = std::fs::create_dir_all(parent);
            }
            if let Err(error) = std::fs::write(marker, b"enabled\n") {
                self.status = error.to_string();
            }
        }
        self.send(json!({"command":"enable"}));
    }

    fn attach(&mut self, app: &mut SolveApp, command: &str, path: String) {
        // Keep the session's path spelling for engine/link identity, but the
        // independently launched helper can only interpret absolute paths.
        let helper_path = match absolute_project_path(&path) {
            Ok(path) => path,
            Err(error) => {
                self.status = error;
                return;
            }
        };
        let was_editing = app.session.sync_editing();
        app.session.set_sync_editing(false);
        self.attached_path = Some(path.clone());
        self.attaching = Some((path.clone(), was_editing, Instant::now()));
        self.send(json!({"command":command,"path":helper_path}));
    }

    fn enabled_marker() -> Option<PathBuf> {
        std::env::var_os("HOME").map(PathBuf::from).map(|home| home.join("Library/Application Support/SolidCraft/ProjectSync/enabled"))
    }

    pub fn tick(&mut self, app: &mut SolveApp, ctx: &egui::Context) {
        if !self.initialized {
            self.initialized = true;
            if Self::enabled_marker().is_some_and(|file| file.is_file()) {
                self.enable(ctx);
            }
        }
        if let Some(picker) = &self.picker
            && let Ok(path) = picker.try_recv()
        {
            if let Some(path) = path {
                self.send(json!({"command":"cloud","path":path}));
            }
            self.picker = None;
        }
        if let Some((path, reply)) = &self.opening
            && let Ok(result) = reply.try_recv()
        {
            if result["ok"].as_bool() == Some(true) {
                let path = path.clone();
                self.attach(app, "open", path);
            } else {
                self.status = "ui.sync.reload_failed".into();
            }
            self.opening = None;
        }
        if self.process.is_some() && !nearby_sync::busy(app) && self.attached_path != app.session.path {
            self.attached_path = app.session.path.clone();
            if let Some(path) = &app.session.path {
                self.attach(app, "attach", path.clone());
            }
        }
        if self.attaching.as_ref().is_some_and(|(_, _, at)| at.elapsed() > Duration::from_secs(30)) {
            self.attaching = None;
            self.stale_copy = true;
            self.status = "ui.sync.stale_copy".into();
        }
        let events: Vec<Value> = self.process.as_ref().map(|p| p.events.try_iter().take(64).collect()).unwrap_or_default();
        for event in events {
            self.event(event, app);
        }
        if let Some(incoming) = &self.incoming
            && let Some(result) = incoming.reload.poll(app)
        {
            let Some(incoming) = self.incoming.take() else { return };
            let ok = result.is_ok();
            if let Err(error) = result {
                app.session.set_sync_editing(incoming.was_editing);
                self.status = error;
            } else {
                self.project = Some(incoming.project);
                self.project_path = Some(incoming.path);
                self.last_published = Some((app.session.document_id.clone(), app.session.design_revision()));
            }
            self.send(json!({"command":"ack","token":incoming.token,"ok":ok}));
        }
        if self.incoming.is_none()
            && self.checkpoint.is_none()
            && let Some(event) = self.pending_receive.take()
        {
            self.receive(event, app);
        }
        self.checkpoint_tick(app);
        if self.process.is_some()
            && self.project.is_some()
            && self.incoming.is_none()
            && self.checkpoint.is_none()
            && !self.stale_copy
            && self.attaching.is_none()
            && self.project_path == app.session.path
            && app.session.sync_editing()
            && !nearby_sync::busy(app)
        {
            let revision = app.session.design_revision();
            let now = Instant::now();
            match self.last_change {
                Some((seen, _)) if seen == revision => {}
                _ => self.last_change = Some((revision, now)),
            }
            if self.last_change.is_some_and(|(_, at)| now.duration_since(at) >= Duration::from_millis(350)) {
                if app.session.is_dirty() {
                    solidcraft_ui_egui::save_job::start(app, "file.save", json!({}));
                } else if self.publishing.is_none()
                    && self.last_published.as_ref() != Some(&(app.session.document_id.clone(), revision))
                    && let Err(error) = self.publish(app, "")
                {
                    self.status = error;
                }
            }
        }
        if self.process.is_some() {
            ctx.request_repaint_after(Duration::from_millis(100));
        }
    }

    fn publish(&mut self, app: &mut SolveApp, token: &str) -> Result<(), String> {
        if self.stale_copy || self.attaching.is_some() {
            return Ok(());
        }
        let revision = app.session.design_revision();
        if let (Some(project), Some(path)) = (&self.project, &app.session.path) {
            let path = absolute_project_path(path)?;
            self.publishing = Some((app.session.document_id.clone(), revision));
            self.send(json!({"command":"publish","project":project,"path":path,"name":app.session.doc.name,"token":token}));
        }
        Ok(())
    }

    fn checkpoint_tick(&mut self, app: &mut SolveApp) {
        let Some(checkpoint) = &self.checkpoint else { return };
        if checkpoint.started.elapsed() > Duration::from_secs(30) {
            if let Some(checkpoint) = self.checkpoint.take() {
                app.session.set_sync_editing(checkpoint.was_editing);
                self.send(json!({"command":"ack","token":checkpoint.token,"ok":false}));
                self.status = "ui.sync.checkpoint_failed".into();
            }
            return;
        }
        if checkpoint.publish_sent || nearby_sync::busy(app) {
            return;
        }
        if app.session.is_dirty() {
            if checkpoint.save_attempted {
                if let Some(checkpoint) = self.checkpoint.take() {
                    app.session.set_sync_editing(checkpoint.was_editing);
                    self.send(json!({"command":"ack","token":checkpoint.token,"ok":false}));
                }
                self.status = "ui.sync.checkpoint_failed".into();
                return;
            }
            if let Some(checkpoint) = &mut self.checkpoint {
                checkpoint.save_attempted = true;
            }
            solidcraft_ui_egui::save_job::start(app, "file.save", json!({}));
            return;
        }
        let token = checkpoint.token.clone();
        if self.project.is_none() || app.session.path.is_none() {
            self.send(json!({"command":"ack","token":token,"ok":false}));
            if let Some(checkpoint) = self.checkpoint.take() {
                app.session.set_sync_editing(checkpoint.was_editing);
            }
            return;
        }
        if let Some(checkpoint) = &mut self.checkpoint {
            checkpoint.publish_sent = true;
        }
        if let Err(error) = self.publish(app, &token) {
            self.status = error;
            if let Some(checkpoint) = self.checkpoint.take() {
                app.session.set_sync_editing(checkpoint.was_editing);
                self.send(json!({"command":"ack","token":checkpoint.token,"ok":false}));
            }
        }
    }

    fn receive(&mut self, event: Value, app: &mut SolveApp) {
        let token = string(&event, "token");
        let project = string(&event, "project");
        let path = string(&event, "path");
        if self.stale_copy {
            self.send(json!({"command":"ack","token":token,"ok":false}));
            return;
        }
        if self.project.as_deref() != Some(project) {
            self.send(json!({"command":"ack","token":token,"ok":true}));
            self.send(json!({"command":"history"}));
            return;
        }
        if nearby_sync::busy(app) || app.session.is_dirty() {
            self.send(json!({"command":"ack","token":token,"ok":false}));
            self.status = "ui.sync.checkpoint_failed".into();
            return;
        }
        let target = if self.project.as_deref() == Some(project) { app.session.path.clone().unwrap_or_else(|| path.into()) } else { path.into() };
        let was_editing = app.session.sync_editing();
        app.session.set_sync_editing(false);
        match nearby_sync::Reload::start(app, path.into(), target.clone()) {
            Ok(reload) => self.incoming = Some(Incoming { token: token.into(), project: project.into(), path: target, reload, was_editing }),
            Err(error) => {
                self.status = error;
                app.session.set_sync_editing(was_editing);
                self.send(json!({"command":"ack","token":token,"ok":false}));
            }
        }
    }

    fn event(&mut self, event: Value, app: &mut SolveApp) {
        match string(&event, "event") {
            "ready" => {}
            "pairing" => self.pairing = string(&event, "code").into(),
            "automatic_pairing" => self.automatic_pairing_disabled = event["enabled"].as_bool() != Some(true),
            "cloud" => self.cloud = string(&event, "path").into(),
            "unmanaged" => {
                if helper_path_matches_session(string(&event, "path"), app.session.path.as_deref())
                    && let Some((path, was_editing, _)) = self.attaching.take()
                {
                    let independent_copy = self.stale_copy
                        && self.project_path.as_deref() != Some(path.as_str())
                        && self.last_published.as_ref().is_some_and(|(document, _)| document == &app.session.document_id);
                    app.session.set_sync_editing(was_editing || independent_copy);
                    self.stale_copy = false;
                    self.project = None;
                    self.project_path = None;
                }
            }
            "stale" => {
                if helper_path_matches_session(string(&event, "path"), app.session.path.as_deref()) {
                    self.attaching = None;
                    self.stale_copy = true;
                    self.project = Some(string(&event, "project").into());
                    self.project_path = app.session.path.clone();
                    self.last_published = Some((app.session.document_id.clone(), app.session.design_revision()));
                    app.session.set_sync_editing(false);
                    self.status = "ui.sync.stale_copy".into();
                }
            }
            "opened" => {
                if !helper_path_matches_session(string(&event, "path"), app.session.path.as_deref()) {
                    return;
                }
                self.attaching = None;
                self.stale_copy = false;
                self.project = Some(string(&event, "project").into());
                self.project_path = app.session.path.clone();
                self.last_published =
                    if app.session.is_dirty() { None } else { Some((app.session.document_id.clone(), app.session.design_revision())) };
            }
            "peers" => {
                self.peers =
                    event["peers"].as_array().into_iter().flatten().take(64).map(|p| (string(p, "id").into(), string(p, "name").into())).collect()
            }
            "projects" => self.projects = event["projects"].as_array().cloned().unwrap_or_default(),
            "history" => self.history = event["revisions"].as_array().cloned().unwrap_or_default(),
            "status" | "failed" => self.status = string(&event, "message").into(),
            "access" => {
                if self.project_path == app.session.path || self.incoming.is_some() {
                    let editing = event["editing"].as_bool() == Some(true);
                    if !editing || (!self.stale_copy && self.attaching.is_none()) {
                        app.session.set_sync_editing(editing);
                    }
                }
            }
            "handoff" | "checkpoint" => {
                if string(&event, "event") == "checkpoint" && (self.project.is_none() || self.project_path != app.session.path) {
                    self.send(json!({"command":"ack","token":event["token"],"ok":true}));
                    return;
                }
                if self.stale_copy
                    || self.attaching.is_some()
                    || self.checkpoint.is_some()
                    || self.incoming.is_some()
                    || self.project_path != app.session.path
                    || nearby_sync::busy(app)
                {
                    self.send(json!({"command":"ack","token":event["token"],"ok":false}));
                } else {
                    let was_editing = app.session.sync_editing();
                    app.session.set_sync_editing(false);
                    self.checkpoint = Some(Checkpoint {
                        token: string(&event, "token").into(),
                        publish_sent: false,
                        save_attempted: false,
                        was_editing,
                        started: Instant::now(),
                    });
                }
            }
            "published" => {
                let published = self.publishing.take();
                if event["ok"].as_bool() == Some(true) {
                    self.last_published = published;
                } else {
                    self.status = string(&event, "message").into();
                    self.last_change = Some((app.session.revision, Instant::now()));
                }
                if self.checkpoint.as_ref().is_some_and(|c| c.token == string(&event, "token"))
                    && let Some(checkpoint) = self.checkpoint.take()
                {
                    let ok = event["ok"].as_bool() == Some(true);
                    if !ok {
                        app.session.set_sync_editing(checkpoint.was_editing);
                    }
                    self.send(json!({"command":"ack","token":checkpoint.token,"ok":ok}));
                }
            }
            "received" => {
                if self.pending_receive.is_none() {
                    self.pending_receive = Some(event);
                } else {
                    self.send(json!({"command":"ack","token":event["token"],"ok":false}));
                }
            }
            _ => {}
        }
    }

    pub fn ui(&mut self, app: &mut SolveApp, ctx: &egui::Context) {
        if !self.visible {
            return;
        }
        let title = app.tr("ui.sync.title").to_owned();
        let (closed, action) = ui_kit::Window::new(egui::Id::unique("solidcraft_project_sync"), "settings", &title)
            .fields()
            .actions("", app.tr("ui.sync.close"), None)
            .show(ctx, true, |ui| {
                if self.process.is_none() {
                    if ui.button(app.tr("ui.sync.enable")).clicked() {
                        self.enable(ctx);
                    }
                    return;
                }
                let mut automatic_pairing = !self.automatic_pairing_disabled;
                if ui.checkbox(&mut automatic_pairing, app.tr("ui.sync.automatic_pairing")).changed() {
                    self.automatic_pairing_disabled = !automatic_pairing;
                    self.send(json!({"command":"automatic_pairing","enabled":automatic_pairing}));
                }
                ui.label(app.tr("ui.sync.automatic_pairing_help"));
                if self.automatic_pairing_disabled {
                    ui.label(app.tr("ui.sync.pairing_help"));
                    ui.label(app.tr("ui.sync.pairing_key"));
                    ui.add(egui::TextEdit::singleline(&mut self.pairing).char_limit(64).password(true));
                    ui.horizontal(|ui| {
                        if ui.button(app.tr("ui.sync.copy")).clicked() {
                            ctx.copy_text(self.pairing.clone());
                        }
                        if ui.button(app.tr("ui.sync.apply_pairing_key")).clicked() {
                            self.send(json!({"command":"pair","code":self.pairing}));
                        }
                    });
                }
                if ui.button(app.tr("ui.sync.choose_cloud")).clicked() && self.picker.is_none() {
                    let (tx, rx) = std::sync::mpsc::channel();
                    let repaint = ctx.clone();
                    if std::thread::Builder::new()
                        .name("sync-folder".into())
                        .spawn(move || {
                            let _ = tx.send(rfd::FileDialog::new().pick_folder());
                            repaint.request_repaint();
                        })
                        .is_ok()
                    {
                        self.picker = Some(rx);
                    }
                }
                if !self.cloud.is_empty() {
                    ui.label(&self.cloud);
                }
                if ui
                    .add_enabled(app.session.path.is_some() && app.session.sync_editing(), egui::Button::new(app.tr("ui.sync.share_current")))
                    .clicked()
                    && let Some(path) = &app.session.path
                {
                    self.attach(app, "open", path.clone());
                }
                if self.peers.is_empty() {
                    ui.label(app.tr("ui.sync.no_peers"));
                }
                for (id, name) in self.peers.clone() {
                    if ui.button(name).clicked() {
                        self.send(json!({"command":"connect","peer":id}));
                    }
                }
                ui.horizontal(|ui| {
                    if ui.add_enabled(!self.stale_copy && self.attaching.is_none(), egui::Button::new(app.tr("ui.sync.edit_here"))).clicked() {
                        self.send(json!({"command":"edit"}));
                    }
                    if ui.add_enabled(!self.stale_copy && self.attaching.is_none(), egui::Button::new(app.tr("ui.sync.work_offline"))).clicked() {
                        self.send(json!({"command":"offline"}));
                    }
                });
                ui.label(app.tr("ui.sync.projects"));
                for project in self.projects.clone().into_iter().take(200) {
                    ui.horizontal(|ui| {
                        ui.label(string(&project, "name"));
                        if ui.add_enabled(self.opening.is_none() && !nearby_sync::busy(app), egui::Button::new(app.tr("ui.sync.open"))).clicked() {
                            let path = string(&project, "path").to_owned();
                            self.opening = Some((path.clone(), app.open_path_answered(&path)));
                        }
                    });
                }
                if ui.button(app.tr("ui.sync.history")).clicked() {
                    self.send(json!({"command":"history"}));
                }
                for revision in self.history.clone().into_iter().take(200) {
                    ui.horizontal(|ui| {
                        ui.label(format!("{} {}", string(&revision, "name"), string(&revision, "date")));
                        if ui.button(app.tr("ui.sync.restore")).clicked() {
                            self.send(json!({"command":"restore","project":revision["project"],"revision":revision["revision"]}));
                        }
                    });
                }
                if self.stale_copy {
                    // Connection status may change while the working copy remains blocked.
                    ui.label(app.tr("ui.sync.stale_copy"));
                }
                if !self.status.is_empty() && (!self.stale_copy || self.status != "ui.sync.stale_copy") {
                    ui.label(app.tr(&self.status));
                }
                if ui.button(app.tr("ui.sync.disable")).clicked() {
                    self.send(json!({"command":"stop"}));
                    self.process = None;
                    self.attached_path = None;
                    if let Some(marker) = Self::enabled_marker() {
                        let _ = std::fs::remove_file(marker);
                    }
                    // Retain viewer authority until explicitly choosing offline work.
                    self.status = "ui.sync.disabled".into();
                }
            });
        if closed || action == ui_kit::Action::Cancel {
            self.visible = false;
        }
    }
}

fn string<'a>(value: &'a Value, key: &str) -> &'a str {
    value.get(key).and_then(Value::as_str).unwrap_or("")
}

/// Resolve relative CLI paths without dereferencing symlinks or changing the
/// session's path. Helper requests and replies use this one transport spelling.
fn absolute_project_path(path: &str) -> Result<String, String> {
    if path.is_empty() {
        return Err("ui.sync.path_unavailable".into());
    }
    let absolute = std::path::absolute(path).map_err(|error| error.to_string())?;
    let absolute = absolute.into_os_string().into_string().map_err(|_| "ui.sync.path_unavailable".to_owned())?;
    if absolute.len() >= 4096 {
        return Err("ui.sync.path_unavailable".into());
    }
    Ok(absolute)
}

fn helper_path_matches_session(helper_path: &str, session_path: Option<&str>) -> bool {
    if !std::path::Path::new(helper_path).is_absolute() {
        return false;
    }
    session_path.and_then(|path| absolute_project_path(path).ok()).as_deref() == Some(helper_path)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_relative_cli_project_accepts_absolute_helper_replies_without_rebinding_the_engine_path() {
        let relative = "target/relative-sync-project.sc";
        let absolute = std::env::current_dir().unwrap().join(relative).into_os_string().into_string().unwrap();
        assert_eq!(absolute_project_path(relative).unwrap(), absolute);
        let mut app = SolveApp::new(solidcraft_engine::Session::default(), Default::default());
        app.session.path = Some(relative.into());
        let mut sync = AppleSync::default();
        sync.attach(&mut app, "attach", relative.into());
        assert!(!app.session.sync_editing());
        sync.event(json!({"event":"opened", "project":"test-project", "path":absolute}), &mut app);
        sync.event(json!({"event":"access", "editing":true}), &mut app);
        assert!(app.session.sync_editing());
        assert_eq!(app.session.path.as_deref(), Some(relative));
        assert_eq!(sync.project_path.as_deref(), Some(relative));
        assert_eq!(sync.attached_path.as_deref(), Some(relative));
        assert!(sync.attaching.is_none());
    }

    #[test]
    fn absolute_helper_paths_preserve_stale_copy_checks_for_relative_projects() {
        let relative = "target/relative-sync-project.sc";
        let absolute = absolute_project_path(relative).unwrap();
        let mut app = SolveApp::new(solidcraft_engine::Session::default(), Default::default());
        app.session.path = Some(relative.into());
        let mut sync = AppleSync::default();
        sync.attach(&mut app, "attach", relative.into());
        let unrelated = absolute_project_path("target/another-sync-project.sc").unwrap();
        sync.event(json!({"event":"opened", "project":"other-project", "path":unrelated}), &mut app);
        assert!(sync.project.is_none());
        assert!(sync.attaching.is_some());
        sync.event(json!({"event":"stale", "project":"test-project", "path":absolute}), &mut app);
        sync.event(json!({"event":"access", "editing":true}), &mut app);
        assert!(sync.stale_copy);
        assert!(!app.session.sync_editing());
        assert!(!helper_path_matches_session(relative, Some(relative)));
    }

    #[test]
    fn an_unmanaged_relative_project_unlocks_and_invalid_paths_never_freeze_editing() {
        let relative = "target/private-relative-project.sc";
        let mut app = SolveApp::new(solidcraft_engine::Session::default(), Default::default());
        app.session.path = Some(relative.into());
        let mut sync = AppleSync::default();
        sync.attach(&mut app, "attach", relative.into());
        sync.event(json!({"event":"unmanaged", "path":absolute_project_path(relative).unwrap()}), &mut app);
        assert!(app.session.sync_editing());
        assert!(sync.attaching.is_none());
        sync.attach(&mut app, "attach", String::new());
        assert!(app.session.sync_editing());
        assert!(sync.attaching.is_none());
        assert!(absolute_project_path(&"a".repeat(4096)).is_err());
    }
}
