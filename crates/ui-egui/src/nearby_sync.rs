//! Native hosts synchronize saved revisions; model replacement stays on the UI thread.
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{Receiver, TryRecvError, channel};

use solidcraft_engine::Session;

use crate::SolveApp;

/// Editing and file workers must settle before a checkpoint or remote replacement.
pub fn busy(app: &SolveApp) -> bool {
    app.file_picker_busy()
        || app.file_load.busy()
        || app.applying.is_some()
        || app.control_job.is_some()
        || !app.control_answering.is_empty()
        || app.dialog.is_some()
        || app.tool.is_some()
        || app.session.active_sketch.is_some()
}

/// An incoming revision evaluates on a worker, then replaces the active design in place.
pub struct Reload {
    done: Receiver<Result<PreparedReload, String>>,
    document: String,
    source: std::sync::Arc<solidcraft_engine::doc::Document>,
}

impl Reload {
    pub fn start(app: &SolveApp, source: String, destination: String) -> Result<Self, String> {
        if busy(app) || app.session.is_dirty() {
            return Err("ui.sync.checkpoint_failed".into());
        }
        let destination_stamp = solidcraft_engine::io::design_lock::stamp(&destination);
        let (tx, done) = channel();
        let validation = app.session.validation();
        let keep_print_faces = app.preferences.keep_print_faces;
        std::thread::Builder::new()
            .name("sync-reload".into())
            .spawn(move || {
                let result = (|| {
                    let staged = StagedPayload::prepare(&source, &destination, destination_stamp)?;
                    let path = staged.file.to_str().ok_or("ui.sync.path_unavailable")?;
                    let (document, saved) = solidcraft_engine::io::read_design_file(path, None::<fn(solidcraft_engine::io::DesignPreview)>)
                        .map_err(|error| error.to_string())?;
                    // Signed designs must evaluate their authoritative timeline, as doc.open does.
                    let saved = if solidcraft_engine::io::has_design_provenance(path) { None } else { saved };
                    let provenance = solidcraft_engine::io::read_design_provenance_chain_file(path);
                    // Resolve relative references against the final project, never the staging directory.
                    let mut session = Session::opened_at_validating(document, saved.as_ref(), Some(&destination), validation);
                    session.provenance_chain = provenance;
                    session.keep_print_faces = keep_print_faces;
                    if !keep_print_faces && !session.doc.print_faces.is_empty() {
                        session.doc_mut().print_faces.clear();
                        session.mark_saved();
                    }
                    Ok(PreparedReload { session, staged })
                })();
                let _ = tx.send(result);
            })
            .map_err(|e| e.to_string())?;
        Ok(Self { done, document: app.session.document_id.clone(), source: app.session.doc.clone() })
    }

    /// `None` while evaluation runs. Camera and the existing tab remain local.
    pub fn poll(&self, app: &mut SolveApp) -> Option<Result<(), String>> {
        let loaded = match self.done.try_recv() {
            Ok(result) => result,
            Err(TryRecvError::Empty) => return None,
            Err(TryRecvError::Disconnected) => return Some(Err("ui.sync.reload_failed".into())),
        };
        Some(loaded.and_then(|prepared| {
            if app.session.document_id != self.document || !std::sync::Arc::ptr_eq(&app.session.doc, &self.source) || app.session.is_dirty() {
                return Err("ui.sync.reload_failed".into());
            }
            // Only the metadata rename happens here: bytes were flushed on the worker.
            // Rejected or abandoned loads never touch the destination file.
            let session = prepared.install()?;
            crate::browser::discard_reveals(app);
            crate::semantic_content::leave_document(app);
            crate::dialogs::cancel(app);
            app.tool = None;
            app.bom = None;
            crate::design_properties::close_object(app);
            crate::sketch_attachment_ui::clear(app);
            let previous_revision = app.session.revision;
            app.session.replace_design(session);
            app.session.invalidate_view(previous_revision);
            app.home.open = false;
            crate::history_folds::load(app);
            crate::timeline_scope::reset(app);
            crate::render_workspace::reset_document(app);
            crate::open_meshing::start(app, None);
            Ok(())
        }))
    }
}

struct PreparedReload {
    session: Session,
    staged: StagedPayload,
}

impl PreparedReload {
    fn install(mut self) -> Result<Session, String> {
        self.staged.install()?;
        self.session.disk = solidcraft_engine::io::design_lock::stamp(&self.staged.destination);
        Ok(self.session)
    }
}

/// A private sibling staging directory reserves its name atomically. Its file is
/// written through the shared crash-safe writer and removed on every rejection.
struct StagedPayload {
    directory: PathBuf,
    file: PathBuf,
    destination: String,
    destination_stamp: Option<solidcraft_engine::io::design_lock::FileStamp>,
}

impl StagedPayload {
    fn prepare(source: &str, destination: &str, destination_stamp: Option<solidcraft_engine::io::design_lock::FileStamp>) -> Result<Self, String> {
        const MAX_BYTES: u64 = 128 * 1024 * 1024;
        static NEXT_STAGE: AtomicU64 = AtomicU64::new(1);
        let info = std::fs::symlink_metadata(source).map_err(|error| error.to_string())?;
        if !info.is_file() || info.file_type().is_symlink() || info.len() == 0 || info.len() > MAX_BYTES {
            return Err("ui.sync.reload_failed".into());
        }
        let mut bytes = Vec::new();
        std::fs::File::open(source)
            .map_err(|error| error.to_string())?
            .take(MAX_BYTES + 1)
            .read_to_end(&mut bytes)
            .map_err(|error| error.to_string())?;
        if bytes.is_empty() || bytes.len() as u64 > MAX_BYTES {
            return Err("ui.sync.reload_failed".into());
        }
        let target = Path::new(destination);
        let parent = target.parent().filter(|path| !path.as_os_str().is_empty()).unwrap_or_else(|| Path::new("."));
        let mut directory = None;
        for _ in 0..32 {
            let candidate = parent.join(format!(".solidcraft-sync-{}-{}", std::process::id(), NEXT_STAGE.fetch_add(1, Ordering::Relaxed)));
            let mut builder = std::fs::DirBuilder::new();
            #[cfg(unix)]
            {
                use std::os::unix::fs::DirBuilderExt;
                builder.mode(0o700);
            }
            match builder.create(&candidate) {
                Ok(()) => {
                    directory = Some(candidate);
                    break;
                }
                Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
                Err(error) => return Err(error.to_string()),
            }
        }
        let directory = directory.ok_or("ui.sync.reload_failed")?;
        let staged = Self { file: directory.join("payload.sc"), directory, destination: destination.into(), destination_stamp };
        solidcraft_engine::io::write_atomic(&staged.file, &bytes, false).map_err(|error| error.to_string())?;
        if let Ok(info) = std::fs::symlink_metadata(destination) {
            if !info.is_file() || info.file_type().is_symlink() || info.permissions().readonly() {
                return Err("ui.sync.reload_failed".into());
            }
            std::fs::set_permissions(&staged.file, info.permissions()).map_err(|error| error.to_string())?;
        }
        Ok(staged)
    }

    fn install(&self) -> Result<(), String> {
        if solidcraft_engine::io::design_lock::stamp(&self.destination) != self.destination_stamp {
            return Err("ui.sync.reload_failed".into());
        }
        if let Ok(info) = std::fs::symlink_metadata(&self.destination)
            && (!info.is_file() || info.file_type().is_symlink() || info.permissions().readonly())
        {
            return Err("ui.sync.reload_failed".into());
        }
        std::fs::rename(&self.file, &self.destination).map_err(|error| error.to_string())?;
        if let Some(parent) = Path::new(&self.destination).parent().filter(|path| !path.as_os_str().is_empty())
            && let Ok(directory) = std::fs::File::open(parent)
        {
            let _ = directory.sync_all();
        }
        Ok(())
    }
}

impl Drop for StagedPayload {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.file);
        let _ = std::fs::remove_dir(&self.directory);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::sync::Arc;
    use std::time::Duration;

    struct Fixture {
        directory: PathBuf,
        source: String,
        destination: String,
        payload: Vec<u8>,
        original: Vec<u8>,
        app: SolveApp,
    }

    impl Fixture {
        fn new() -> Self {
            static NEXT: AtomicU64 = AtomicU64::new(1);
            let directory =
                std::env::temp_dir().join(format!("solidcraft-sync-reload-test-{}-{}", std::process::id(), NEXT.fetch_add(1, Ordering::Relaxed)));
            std::fs::create_dir(&directory).unwrap();
            let source = directory.join("Incoming.sc").to_str().unwrap().to_owned();
            let destination = directory.join("Working.sc").to_str().unwrap().to_owned();
            let document = solidcraft_engine::doc::Document::new("Incoming");
            let payload = solidcraft_engine::io::write_design_container(&document).unwrap();
            // A valid ZIP comment is opaque metadata that a model re-save drops.
            // It makes this an exact-payload regression rather than a geometry comparison.
            let mut writer = zip::ZipWriter::new_append(std::io::Cursor::new(payload)).unwrap();
            writer.set_comment("Preserve the received revision bytes, including optional metadata.").unwrap();
            let payload = writer.finish().unwrap().into_inner();
            solidcraft_engine::io::write_atomic(Path::new(&source), &payload, false).unwrap();
            let original = solidcraft_engine::io::write_design_container(&solidcraft_engine::doc::Document::new("Original")).unwrap();
            solidcraft_engine::io::write_atomic(Path::new(&destination), &original, false).unwrap();
            let mut session = Session::default();
            session.execute("doc.open", &json!({"path":destination})).unwrap();
            session.set_sync_editing(false);
            let app = SolveApp::new(session, Default::default());
            Self { directory, source, destination, payload, original, app }
        }

        fn ready(&self) -> Reload {
            let reload = Reload::start(&self.app, self.source.clone(), self.destination.clone()).unwrap();
            // The timeout only bounds a broken worker; acceptance ordering is explicit.
            let prepared = reload.done.recv_timeout(Duration::from_secs(60)).unwrap();
            let (tx, done) = channel();
            assert!(tx.send(prepared).is_ok());
            Reload { done, document: reload.document, source: reload.source }
        }
    }

    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.directory);
        }
    }

    #[test]
    fn reload_installs_exact_received_bytes_and_reopens_without_a_false_stale_hash() {
        let mut fixture = Fixture::new();
        let reload = fixture.ready();
        assert_eq!(std::fs::read(&fixture.destination).unwrap(), fixture.original, "preparation cannot replace the working file");
        reload.poll(&mut fixture.app).unwrap().unwrap();
        assert_eq!(std::fs::read(&fixture.destination).unwrap(), fixture.payload);
        assert_eq!(fixture.app.session.path.as_deref(), Some(fixture.destination.as_str()));
        assert_eq!(fixture.app.session.disk, solidcraft_engine::io::design_lock::stamp(&fixture.destination));
        assert!(!fixture.app.session.is_dirty());
        assert!(!fixture.app.session.sync_editing(), "loading a revision cannot grant editing");
        let mut reopened = Session::default();
        reopened.execute("doc.open", &json!({"path":fixture.destination})).unwrap();
        assert_eq!(reopened.doc.name, "Incoming");
        assert_eq!(std::fs::read(&fixture.destination).unwrap(), fixture.payload, "a clean restart retains the archive payload hash");
    }

    #[test]
    fn reload_rejects_a_changed_document_before_replacing_the_working_file() {
        let mut fixture = Fixture::new();
        let reload = fixture.ready();
        fixture.app.session.doc_mut().name = "Edited while the worker prepared".into();
        let edited = fixture.app.session.doc.clone();
        assert!(reload.poll(&mut fixture.app).unwrap().is_err());
        assert!(Arc::ptr_eq(&fixture.app.session.doc, &edited));
        assert_eq!(std::fs::read(&fixture.destination).unwrap(), fixture.original);
    }

    #[test]
    fn reload_rejects_an_external_file_change_after_the_worker_prepared() {
        let mut fixture = Fixture::new();
        let reload = fixture.ready();
        let document = fixture.app.session.doc.clone();
        let external = b"another application replaced this file";
        solidcraft_engine::io::write_atomic(Path::new(&fixture.destination), external, false).unwrap();
        assert!(reload.poll(&mut fixture.app).unwrap().is_err());
        assert!(Arc::ptr_eq(&fixture.app.session.doc, &document));
        assert_eq!(std::fs::read(&fixture.destination).unwrap(), external);
    }

    #[test]
    fn reload_resolves_relative_design_links_against_the_destination_directory() {
        let mut fixture = Fixture::new();
        let child = fixture.directory.join("Child.sc");
        let mut part = Session::default();
        part.execute("solid.box", &json!({"length":2,"width":2,"height":2})).unwrap();
        part.execute("file.save_as", &json!({"path":child})).unwrap();
        let mut assembly = Session::default();
        assembly.execute("component.insert_design", &json!({"path":child})).unwrap();
        assembly.execute("file.save_as", &json!({"path":fixture.source})).unwrap();
        let source = solidcraft_engine::io::read_design_file(&fixture.source, None::<fn(solidcraft_engine::io::DesignPreview)>).unwrap().0;
        assert!(source.links.values().all(|link| !Path::new(&link.path).is_absolute()), "the fixture carries a relative source reference");
        let payload = std::fs::read(&fixture.source).unwrap();
        let reload = fixture.ready();
        reload.poll(&mut fixture.app).unwrap().unwrap();
        assert!(!fixture.app.session.doc.links.is_empty());
        assert!(fixture.app.session.doc.links.values().all(|link| Path::new(&link.path) == child));
        assert_eq!(std::fs::read(&fixture.destination).unwrap(), payload);
    }
}
