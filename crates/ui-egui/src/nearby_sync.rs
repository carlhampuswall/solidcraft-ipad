//! Native hosts synchronize saved revisions; model replacement stays on the UI thread.
use std::sync::mpsc::{Receiver, TryRecvError, channel};

use serde_json::json;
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
    done: Receiver<Result<Session, String>>,
    document: String,
    source: std::sync::Arc<solidcraft_engine::doc::Document>,
}

impl Reload {
    pub fn start(app: &SolveApp, source: String, destination: String) -> Result<Self, String> {
        if busy(app) || app.session.is_dirty() {
            return Err("ui.sync.checkpoint_failed".into());
        }
        let (tx, done) = channel();
        let validation = app.session.validation();
        std::thread::Builder::new()
            .name("sync-reload".into())
            .spawn(move || {
                let result = (|| {
                    let mut session = Session::default();
                    session.set_validation(validation);
                    session.execute("doc.open", &json!({"path":source})).map_err(|e| e.to_string())?;
                    if session.path.as_deref() != Some(destination.as_str()) {
                        session.execute("file.save_as", &json!({"path":destination})).map_err(|e| e.to_string())?;
                    }
                    Ok(session)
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
        Some(loaded.and_then(|session| {
            if app.session.document_id != self.document || !std::sync::Arc::ptr_eq(&app.session.doc, &self.source) || app.session.is_dirty() {
                return Err("ui.sync.reload_failed".into());
            }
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
