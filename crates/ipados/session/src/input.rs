//! Source-aware interaction ownership. UIKit sends values, never retained touches.
//! All camera changes delegate to the existing engine navigation implementation.
use solidcore_record::{Plane, Vec3};
use solidcraft_engine::geom::prelude::*;
use std::collections::BTreeMap;
use std::sync::Arc;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use solidcraft_engine::Sel;
use solidcraft_viewport::Camera;

use crate::{
    AdapterError, PreparedTool, RadiusHandle, SceneSnapshot, ToolEvent, ToolOperation, ToolPhase, ToolWork, Viewport, error, modelling::ModelHandle,
    move_handles::MoveGrip,
};

impl Viewport {
    fn model_drag_plane(&self, handle: &ModelHandle, drag: Option<MoveDrag>) -> Option<Plane> {
        match drag {
            Some(MoveDrag::Axis(plane)) => Some(plane),
            Some(MoveDrag::Translate { plane: Some(plane), .. }) => Some(Plane { origin: handle.point(), ..plane }),
            Some(_) => {
                let (x, y, _) = self.camera.basis();
                Some(Plane { origin: handle.point(), x, y })
            }
            None => handle.interaction_plane(&self.camera),
        }
    }
    fn move_axis_drag_plane(&self, handle: &ModelHandle) -> Option<Plane> {
        self.move_handles().and_then(|arrows| arrows.depth_drag_plane(handle)).or_else(|| handle.interaction_plane(&self.camera))
    }
}

fn quantize(value: f64, step: f64) -> f64 {
    if step > 0. {
        let scale = 1. / step;
        (value * scale).round() / scale
    } else {
        value
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum InputSource {
    Pencil,
    Finger,
    Indirect,
    Unknown,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum InputPhase {
    Began,
    Moved,
    Ended,
    Cancelled,
    Hover,
    Scroll,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct InputEvent {
    pub source: InputSource,
    pub phase: InputPhase,
    pub id: u64,
    pub x_points: f64,
    pub y_points: f64,
    pub x_pixels: f64,
    pub y_pixels: f64,
    pub scale: f64,
    pub timestamp: f64,
    pub pressure: Option<f64>,
    pub altitude: Option<f64>,
    #[serde(default)]
    pub azimuth: Option<f64>,
    #[serde(default)]
    pub predicted: bool,
    #[serde(default)]
    pub display_preview: bool,
    /// Host sequence breaks equal-timestamp ties. Zero is reserved for legacy replay.
    #[serde(default)]
    pub sequence: u64,
    #[serde(default)]
    pub viewport_epoch: Option<u64>,
    #[serde(default)]
    pub camera_epoch: Option<u64>,
    #[serde(default)]
    pub document_id: Option<String>,
    #[serde(default)]
    pub geometry_revision: Option<u64>,
    #[serde(default)]
    pub consumed: bool,
    /// Native label bounds can exceed the fallback point-based hit target.
    #[serde(default)]
    pub sketch_annotation: Option<String>,
    #[serde(default)]
    pub shift: bool,
    /// UIKit click/tap count; zero preserves legacy single-pick replay.
    #[serde(default)]
    pub tap_count: u32,
    /// UIKit recognised the second tap with the body Move shortcut enabled.
    /// Independent of the preference for expanding connected edges.
    #[serde(default)]
    pub body_move_tap: bool,
    /// 0 primary, 1 secondary orbit, 2 middle pan.
    #[serde(default)]
    pub button: u8,
    #[serde(default)]
    pub scroll: f64,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Owner {
    Ui,
    Navigation,
    PencilCandidate,
    Tool,
    SketchTool,
    Pointer,
    ModelDismiss,
    Suppressed,
}
struct Contact {
    source: InputSource,
    owner: Owner,
    start: [f64; 2],
    current: [f64; 2],
    began: f64,
    timestamp: f64,
    moved: bool,
    button: u8,
    revision: Option<u64>,
    model_token: Option<u64>,
    empty_tap_camera: Option<u64>,
    body_tap_camera: Option<u64>,
}

/// One viewport selection handed to the asynchronous native modelling form.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct BodyMoveRequest {
    sequence: u64,
    document_id: String,
    geometry_revision: u64,
    body: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum EditState {
    Candidate,
    Dragging,
    Suspended,
    Rebase,
    Committing,
}
#[derive(Clone, Copy)]
enum MoveDrag {
    Axis(Plane),
    Translate { base: Vec3, plane: Option<Plane> },
    Rotate { grip: &'static str, previous: [f64; 2], radius: Option<Vec3> },
}

struct Drag {
    contact: u64,
    work: ToolWork,
    state: EditState,
    anchor: Vec3,
    anchor_radius: f64,
    move_drag: Option<MoveDrag>,
    preview_version: Option<u64>,
}

#[derive(Default)]
pub(crate) struct Contacts {
    items: BTreeMap<u64, Contact>,
    pub(crate) navigating: bool,
    orbit_pivot: Option<Vec3>,
    orbit_camera: Option<Camera>,
    twist_snap_offset: f64,
    twist_snapped: bool,
    sequence: u64,
    pub(crate) next_interaction: u64,
    drag: Option<Drag>,
    pub(crate) pending: Option<ToolWork>,
    pub(crate) sketch: crate::sketch_input::SketchInput,
    pub(crate) previous_sketch_tool: String,
    pub preview: Option<Arc<SceneSnapshot>>,
    pub tool_event: Option<ToolEvent>,
    pub tool_revision: u64,
    pub radius_tool: bool,
    active_move_parameter: Option<(u64, String)>,
    pub(crate) move_half_axis: Option<Vec3>,
    dismissed_model_token: Option<u64>,
    // Token and tap sequence allow native code to consume each request once.
    requested_model_apply: Option<[u64; 2]>,
    pub(crate) requested_body_move: Option<BodyMoveRequest>,
}

impl Contacts {
    pub(crate) fn is_idle(&self) -> bool {
        self.items.is_empty() && self.pending.is_none() && self.drag.is_none() && !self.navigating
    }

    fn fingers(&self) -> Vec<(u64, [f64; 2])> {
        self.items.iter().filter(|(_, c)| c.owner == Owner::Navigation).map(|(id, c)| (*id, c.current)).collect()
    }
    fn event(&mut self, phase: ToolPhase, point: Option<Vec3>) {
        if let Some(d) = &self.drag {
            self.tool_event = Some(ToolEvent { interaction: d.work.interaction, phase, point });
            self.tool_revision = self.tool_revision.saturating_add(1);
        }
    }
    fn cancel_edit(&mut self) {
        self.event(ToolPhase::Cancel, None);
        self.drag = None;
        self.pending = None;
        self.preview = None;
        self.sketch.cancel();
    }
    pub fn clear(&mut self) {
        self.cancel_edit();
        self.requested_body_move = None;
        self.items.clear();
        self.navigating = false;
        self.orbit_pivot = None;
        self.orbit_camera = None;
        self.twist_snap_offset = 0.0;
        self.twist_snapped = false;
    }
    fn rebase_fingers(&mut self) {
        // Count transitions have no camera delta; subsequent movement starts here.
        self.orbit_pivot = None;
        self.orbit_camera = None;
        self.twist_snap_offset = 0.0;
        self.twist_snapped = false;
        for c in self.items.values_mut().filter(|c| c.owner == Owner::Navigation) {
            c.start = c.current;
        }
    }
    fn suspend(&mut self) {
        self.sketch.cancel();
        self.pending = None;
        self.preview = None;
        // Camera movement invalidates a stationary selection candidate as well:
        // lifting later must not pick whatever the camera moved underneath it.
        for c in self.items.values_mut() {
            c.model_token = None;
            if matches!(c.owner, Owner::PencilCandidate | Owner::ModelDismiss) {
                c.moved = true;
            }
        }
        if let Some(d) = &mut self.drag {
            if d.state == EditState::Committing {
                self.cancel_edit();
                return;
            }
            d.state = EditState::Suspended;
            d.work.version = d.work.version.saturating_add(1);
            d.preview_version = Some(d.work.version);
            self.pending = None;
            self.event(ToolPhase::Suspend, None);
        }
    }
    fn finish_navigation(&mut self) {
        if self.navigating {
            self.navigating = false;
            if let Some(d) = &mut self.drag
                && d.state == EditState::Suspended
            {
                d.state = EditState::Rebase;
            }
        }
    }
    pub fn diagnostic(&self) -> Value {
        json!({"contacts":self.items.len(),"ui_owned":self.items.values().filter(|c|c.owner==Owner::Ui).count(),
            "navigation":self.navigating,"edit":self.drag.as_ref().map(|d|d.state),
            "radius":self.drag.as_ref().and_then(|d|match &d.work.operation {ToolOperation::Radius{radius,..}=>Some(*radius),_=>None}),"tool_pending":self.pending.is_some(),
            "tool":if self.sketch.active() {self.sketch.tool.as_str()} else if self.radius_tool {"post_radius"} else {"select"},"tool_event":self.tool_event,
            "sketch":self.sketch.diagnostic(),"dismissed_model_token":self.dismissed_model_token,"requested_model_apply":self.requested_model_apply,
            "requested_body_move":self.requested_body_move})
    }
}

impl Viewport {
    fn body_move_available(&self) -> bool {
        !self.updating
            && self.model.as_ref().is_some_and(|m| m.sketch.is_none())
            && self.contacts.sketch.tool == "select"
            && !self.contacts.radius_tool
            && self.modelling.as_ref().is_none_or(|edit| {
                edit.move_shortcut_face.is_some() && edit.selection_field.is_none() && edit.preview.is_none() && edit.last_preview.is_none()
            })
            && self.numeric.is_none()
            && !self.origin.choosing
            && self.plane_preview.is_none()
            && self.projection.is_none()
    }

    pub fn body_move_contact_active(&self) -> bool {
        self.contacts.items.values().any(|contact| contact.body_tap_camera.is_some())
    }

    /// The display and engine lanes can run independently between the tap and
    /// opening the inspector. Bind the form to exactly the selection that issued it.
    pub fn body_move_requested(&self, request: &BodyMoveRequest) -> bool {
        self.contacts.requested_body_move.as_ref() == Some(request)
            && self.modelling.is_none()
            && self.body_move_available()
            && self.model.as_ref().is_some_and(|m| m.document_id == request.document_id && m.geometry_revision == request.geometry_revision)
            && matches!(self.selection.as_slice(), [Sel::Body { name }] if name == &request.body)
    }

    fn request_body_move(&mut self, point: [f64; 2], revision: Option<u64>) -> bool {
        if !self.body_move_available() {
            return false;
        }
        let hit = self.pick(point, revision);
        if let Some(edit) = &self.modelling {
            let Some(Sel::Face { body, index, .. }) = &hit else { return false };
            if !edit.move_shortcut_face.as_ref().is_some_and(|(source, face)| source == body && face == index) {
                return false;
            }
        }
        let body = match hit {
            Some(Sel::Body { name }) => name,
            Some(Sel::Face { body, .. } | Sel::Edge { body, .. } | Sel::Vertex { body, .. }) if !body.is_empty() => body,
            _ => return false,
        };
        let Some(model) = &self.model else { return false };
        let Some(sequence) = self.contacts.next_interaction.checked_add(1) else { return false };
        let request =
            BodyMoveRequest { sequence, body: body.clone(), document_id: model.document_id.clone(), geometry_revision: model.geometry_revision };
        if let Some(token) = self.model_token() {
            self.cancel_model();
            self.contacts.dismissed_model_token = Some(token);
        }
        self.select(Some(Sel::Body { name: body }), false);
        self.contacts.next_interaction = sequence;
        self.contacts.requested_body_move = Some(request);
        true
    }

    fn empty_selection_space(&self, point: [f64; 2]) -> bool {
        let (Some(pixel), Some(model)) = (self.metrics.pixel(point), self.display_model()) else {
            return false;
        };
        // A selection filter can miss visible geometry. Only actual empty space
        // may clear selection when a finger releases its navigation contact.
        let vp = self.vp();
        let size = self.metrics.pixels();
        let on_line = model.scene.lines.iter().filter(|line| line.alpha > 0.0 && line.width > 0.0).any(|line| {
            line.points.windows(2).any(|segment| {
                let [a, b] = segment else { return false };
                let (Some(a), Some(b)) = (crate::picking::project(vp, *a, size), crate::picking::project(vp, *b, size)) else {
                    return false;
                };
                let dx = b[0] - a[0];
                let dy = b[1] - a[1];
                let length = dx * dx + dy * dy;
                let t = if length > 0.0 { (((pixel[0] - a[0]) * dx + (pixel[1] - a[1]) * dy) / length).clamp(0.0, 1.0) } else { 0.0 };
                (pixel[0] - a[0] - t * dx).hypot(pixel[1] - a[1] - t * dy) <= 8.0 * self.metrics.scale
            })
        });
        !on_line
            && model.picks.pick(&self.camera, vp, self.metrics, pixel, crate::PickFilter::Auto).is_none()
            && model.picks.pick_profile(&self.camera, vp, self.metrics, pixel).is_none()
            && self.pick_sketch_unfiltered(point).is_none()
            && self.pick_reference(point).is_none()
    }

    fn snapped_twist(&mut self, angle: f64) -> f64 {
        let plane = self.plane_preview.or_else(|| self.model.as_ref().and_then(|model| model.sketch_plane));
        let Some(plane) = plane.filter(|_| self.planar && self.sketch_rotation_snap) else {
            self.contacts.twist_snap_offset = 0.0;
            self.contacts.twist_snapped = false;
            return angle;
        };
        if angle.abs() < 1e-12 {
            return angle;
        }
        let (right, up, _) = self.camera.basis();
        // Measure clockwise screen rotation from the sketch's own X axis, not
        // world yaw/roll: face-attached and rotated planes need the same detents.
        let current = -plane.x.dot(up).atan2(plane.x.dot(right));
        let raw = current + self.contacts.twist_snap_offset + angle;
        let nearest = (raw / std::f64::consts::FRAC_PI_4).round() * std::f64::consts::FRAC_PI_4;
        // A wider release band prevents jitter. Retain the unsnapped remainder
        // so many small samples can leave a detent and reverse without drift.
        let tolerance = if self.contacts.twist_snapped { 5.0_f64 } else { 3.0_f64 }.to_radians();
        self.contacts.twist_snapped = (raw - nearest).abs() <= tolerance;
        let target = if self.contacts.twist_snapped { nearest } else { raw };
        self.contacts.twist_snap_offset = raw - target;
        let difference = target - current;
        difference.sin().atan2(difference.cos())
    }
}

impl InputEvent {
    pub fn validate(&self) -> Result<(), AdapterError> {
        if ![self.x_points, self.y_points, self.x_pixels, self.y_pixels, self.scale, self.timestamp, self.scroll].iter().all(|v| v.is_finite())
            || !(0.1..=8.0).contains(&self.scale)
            || self.timestamp < 0.0
            || self.x_points.abs() > 1e6
            || self.y_points.abs() > 1e6
            || self.scroll.abs() > 1e4
            || self.pressure.is_some_and(|p| !p.is_finite() || !(0.0..=1.0).contains(&p))
            || self.altitude.is_some_and(|a| !a.is_finite() || !(0.0..=std::f64::consts::FRAC_PI_2).contains(&a))
            || self.azimuth.is_some_and(|a| !a.is_finite() || a.abs() > std::f64::consts::TAU)
            || self.document_id.as_ref().is_some_and(|id| id.len() > 128)
            || self.sketch_annotation.as_ref().is_some_and(|id| id.len() > 256)
            || (self.x_points * self.scale - self.x_pixels).abs() > 0.01
            || (self.y_points * self.scale - self.y_pixels).abs() > 0.01
            || (self.id == 0 && matches!(self.phase, InputPhase::Began | InputPhase::Moved | InputPhase::Ended))
            || self.button > 2
        {
            return Err(error("input", "invalid input coordinates or device values"));
        }
        Ok(())
    }
}

impl Viewport {
    fn orbit_finger(&mut self, start: [f64; 2], point: [f64; 2]) -> Result<(), AdapterError> {
        let pivot = self.contacts.orbit_pivot.unwrap_or_else(|| self.finger_orbit_pivot(start));
        self.contacts.orbit_pivot = Some(pivot);
        // Use shared yaw/pitch orbit so one finger never adds image roll.
        // Recompute from touch-down so closed paths restore the starting view.
        let camera = *self.contacts.orbit_camera.get_or_insert(self.camera);
        if point == start {
            // Named top/bottom views sit just beyond the shared orbit limit.
            // Returning to touch-down restores that exact saved orientation.
            self.camera = camera;
            return Ok(());
        }
        self.navigate_from(
            camera,
            &json!({"motion":"orbit","delta":[point[0]-start[0],point[1]-start[1]],
            "viewport":[self.metrics.width_points,self.metrics.height_points],"pivot":pivot}),
        )
    }

    /// Choose an object centre once per one-finger gesture, independent of the
    /// panned camera target and selection filter. Camera maths remains shared.
    fn finger_orbit_pivot(&self, start: [f64; 2]) -> Vec3 {
        let Some(model) = self.display_model() else { return self.camera.target };
        let vp = self.vp();
        if let Some(pixel) = self.metrics.pixel(start)
            && let Some(Sel::Body { name }) = model.picks.pick(&self.camera, vp, self.metrics, pixel, crate::PickFilter::Body)
            && let Some(body) = model.picks.bodies.iter().find(|body| body.name == name)
        {
            return body.mesh.bounds().center();
        }
        // Empty-space drags use the bodies in view, excluding distant offscreen
        // geometry that could otherwise make the visible object circle its pivot.
        let [width, height] = self.metrics.pixels();
        let bounds = model
            .picks
            .bodies
            .iter()
            .map(|body| body.mesh.bounds())
            .filter(|bounds| {
                crate::picking::project(vp, bounds.center(), [width, height])
                    .is_some_and(|p| (0.0..width).contains(&p[0]) && (0.0..height).contains(&p[1]))
            })
            .fold(solidcraft_engine::geom::Aabb3::EMPTY, |bounds, body| bounds.union(&body));
        if !bounds.is_empty() {
            bounds.center()
        } else if !model.bounds.is_empty() {
            model.bounds.center()
        } else {
            self.camera.target
        }
    }

    pub fn input(&mut self, e: InputEvent) -> Result<Value, AdapterError> {
        self.input_batch(std::iter::once(e))
    }

    /// Route every actual sample in order, then describe the final viewport once.
    pub fn input_batch(&mut self, events: impl IntoIterator<Item = InputEvent>) -> Result<Value, AdapterError> {
        let mut last = None;
        for e in events {
            if let Err(failure) = e.validate() {
                self.cancel_interactions();
                return Err(failure);
            }
            let source = e.source;
            let phase = e.phase;
            last = Some((source, phase, self.route(e)?));
        }
        let mut reply = self.diagnostic();
        if let Some((source, phase, handled)) = last {
            reply["source"] = json!(source);
            reply["phase"] = json!(phase);
            reply["handled"] = json!(handled);
        }
        Ok(reply)
    }

    pub fn cancel_interactions(&mut self) {
        self.contacts.clear();
        self.hover = None;
        self.changed();
    }

    pub fn model_handle_held(&self) -> bool {
        self.contacts
            .drag
            .as_ref()
            .is_some_and(|drag| matches!(drag.work.operation, ToolOperation::Modelling { .. }) && self.contacts.items.contains_key(&drag.contact))
    }

    pub(crate) fn active_move_parameter(&self) -> Option<&str> {
        let (token, parameter) = self.contacts.active_move_parameter.as_ref()?;
        (Some(*token) == self.model_token()).then_some(parameter.as_str())
    }

    pub fn model_token(&self) -> Option<u64> {
        self.modelling.as_ref().map(|edit| edit.token)
    }

    /// Only a held, straight extrusion with drawable source geometry can defer
    /// its exact Boolean. A lift leaves its final proposal immediately runnable.
    pub fn extrusion_drag_version(&self) -> Option<u64> {
        let (edit, _) = self.extrusion_drag_outline()?;
        self.model_handle_held().then_some(edit.version)
    }

    pub(crate) fn extrusion_drag_outline(&self) -> Option<(&crate::ModelEdit, &crate::modelling_profiles::ExtrusionOutline)> {
        if !self.show_extrusion_drag_outline {
            return None;
        }
        let drag = self.contacts.drag.as_ref()?;
        let edit = self.modelling.as_ref()?;
        let outline = edit.extrusion_outline.as_deref()?;
        let p = &edit.params;
        let extent = p.get("extent").unwrap_or(p);
        (drag.state == EditState::Dragging
            && drag.preview_version != Some(drag.work.version)
            && edit.preview.is_none()
            && edit.handle.is_some()
            && p["profile"] == outline.source
            && (p["operation"] == "cut" || p["operation"] == "new" && p["_auto_subtract"] == true)
            && p["thin"].is_null()
            && extent["taper"].is_null()
            && extent["direction"] != "symmetric")
            .then_some((edit, outline))
    }

    pub fn take_tool_work(&mut self) -> Option<ToolWork> {
        self.contacts.pending.take()
    }

    /// Release can report the same snapped depth already evaluated during a
    /// pause. Retire the contact and keep that exact scene and its inferred form.
    pub fn settle_validated_handle(&mut self, work: &ToolWork) -> bool {
        if matches!(work.operation, ToolOperation::Modelling { .. })
            && !self.model_handle_held()
            && self.tool_is_current(work)
            && self.modelling.as_ref().is_some_and(|edit| edit.preview.is_some())
        {
            self.contacts.drag = None;
            self.changed();
            return true;
        }
        false
    }
    pub fn tool_is_current(&self, work: &ToolWork) -> bool {
        !self.updating
            && self.model.as_ref().is_some_and(|m| m.document_id == work.document_id && m.geometry_revision == work.geometry_revision)
            && match &work.operation {
                ToolOperation::Modelling { token, params, .. } => self.modelling.as_ref().is_some_and(|e| e.token == *token && e.params == *params),
                _ => true,
            }
            && (self.contacts.sketch.current(work)
                || self.contacts.drag.as_ref().is_some_and(|d| {
                    d.work.interaction == work.interaction
                        && d.work.version == work.version
                        && matches!(d.state, EditState::Dragging | EditState::Committing)
                        && (d.state == EditState::Committing) == work.commit
                }))
    }
    pub fn publish_preview(&mut self, work: &ToolWork, model: Arc<SceneSnapshot>) -> bool {
        if !self.tool_is_current(work) || work.commit {
            return false;
        }
        if let ToolOperation::Modelling { params, .. } = &work.operation {
            if let Some(edit) = &mut self.modelling {
                edit.params = params.clone();
                edit.preview = Some(model);
                edit.last_preview = None;
            }
            if let Some(drag) = &mut self.contacts.drag {
                drag.preview_version = Some(work.version);
            }
            if self.contacts.drag.as_ref().is_some_and(|d| !self.contacts.items.contains_key(&d.contact)) {
                self.contacts.drag = None;
            }
        } else {
            self.contacts.preview = Some(model);
        }
        self.changed();
        true
    }
    /// Show completed geometry during continuous movement without validating an
    /// older proposal or moving the handle back from the latest actual sample.
    pub fn publish_model_progress(&mut self, work: &ToolWork, model: Arc<SceneSnapshot>) -> bool {
        let ToolOperation::Modelling { token, .. } = &work.operation else { return false };
        let Some(drag) = &mut self.contacts.drag else { return false };
        if self.updating
            || work.commit
            || drag.state != EditState::Dragging
            || drag.work.interaction != work.interaction
            || work.version >= drag.work.version
            || drag.preview_version.is_some_and(|version| work.version <= version)
            || !self.contacts.items.contains_key(&drag.contact)
            || !self.model.as_ref().is_some_and(|m| m.document_id == work.document_id && m.geometry_revision == work.geometry_revision)
        {
            return false;
        }
        let Some(edit) = self.modelling.as_mut().filter(|edit| edit.token == *token && edit.preview.is_none()) else { return false };
        edit.last_preview = Some(model);
        drag.preview_version = Some(work.version);
        self.changed();
        true
    }
    pub fn publish_model_tool_details(
        &mut self,
        work: &ToolWork,
        reply: Value,
        feedback: Vec<String>,
        handle: Option<crate::modelling::ModelHandle>,
    ) {
        if !self.tool_is_current(work) {
            return;
        }
        if matches!(work.operation, ToolOperation::Modelling { .. })
            && let Some(edit) = &mut self.modelling
        {
            edit.reply = reply;
            edit.feedback = feedback;
            if handle.is_some() {
                edit.handle = handle;
            }
        }
    }
    /// Publish one evaluated proposal, including inferred form values, before
    /// returning to the host. A final preview retires its drag, so its parameters
    /// must not be checked against that retired work a second time.
    pub fn publish_tool_preview(&mut self, prepared: PreparedTool) -> bool {
        let work = &prepared.work;
        if !self.tool_is_current(work) || work.commit {
            return false;
        }
        self.publish_model_tool_details(work, prepared.reply, prepared.feedback, prepared.handle);
        if !self.publish_preview(work, prepared.model) {
            return false;
        }
        if let Some(params) = prepared.model_params {
            if let Some(edit) = &mut self.modelling {
                edit.params = params.clone();
            }
            if let Some(drag) = &mut self.contacts.drag
                && let ToolOperation::Modelling { params: current, .. } = &mut drag.work.operation
            {
                *current = params;
            }
        }
        true
    }
    pub fn complete_tool(&mut self, work: &ToolWork, model: Arc<SceneSnapshot>) -> bool {
        if !self.tool_is_current(work) || !work.commit {
            return false;
        }
        let created_dimension = match &work.operation {
            ToolOperation::Sketch { commands, .. } if commands.iter().any(|(id, _)| id == "sketch.dimension") => {
                model.sketch.as_ref().and_then(|new| {
                    new.sketch
                        .constraints
                        .iter()
                        .find(|c| {
                            c.kind.is_dimension()
                                && self
                                    .model
                                    .as_ref()
                                    .and_then(|m| m.sketch.as_ref())
                                    .is_none_or(|old| !old.sketch.constraints.iter().any(|a| a.id == c.id))
                        })
                        .map(|c| c.id.clone())
                })
            }
            _ => None,
        };
        self.contacts.preview = None;
        self.contacts.drag = None;
        self.contacts.pending = None;
        self.contacts.sketch.complete(work, &model);
        self.selection.clear();
        if let Some(id) = created_dimension {
            self.selection.push(Sel::SketchConstraint { id });
        }
        self.hover = None;
        self.model = Some(model);
        self.changed();
        true
    }
    pub fn fail_tool(&mut self, work: &ToolWork) {
        if self.tool_is_current(work) {
            if let Some(drag) = &mut self.contacts.drag {
                drag.preview_version = Some(work.version);
            }
            if let ToolOperation::Modelling { .. } = &work.operation
                && let Some(edit) = &mut self.modelling
            {
                edit.preview = None;
                if !self.model_handle_held() {
                    self.contacts.drag = None;
                }
            }
            // A failed preview is still provisional. Preserve the last valid display
            // and contact anchors so the next actual sample can recover normally.
            if work.commit {
                self.contacts.cancel_edit();
            }
            self.changed();
        }
    }
    pub(crate) fn handle(&self) -> Option<&RadiusHandle> {
        self.model.as_ref()?.radius_handle.as_ref().filter(|_| self.contacts.radius_tool)
    }
    pub(crate) fn handle_point(&self) -> Option<Vec3> {
        if let Some(h) = self.modelling.as_ref().and_then(|e| e.handle.as_ref()) {
            return (self.direct_handles || h.translation.is_none()).then(|| h.point());
        }
        let h = self.handle()?;
        Some(h.point(self.numeric.as_ref().map_or_else(
            || {
                self.contacts.drag.as_ref().map_or(h.radius, |d| match &d.work.operation {
                    ToolOperation::Radius { radius, .. } => *radius,
                    _ => h.radius,
                })
            },
            |e| e.value,
        )))
    }
    pub(crate) fn plane_point(&self, point: [f64; 2], plane: solidcore_record::Plane) -> Option<Vec3> {
        let p = self.metrics.pixel(point)?;
        let [w, h] = self.metrics.pixels();
        let (o, d) = self.camera.ray(p[0], p[1], w, h);
        if d.dot(plane.normal()).abs() < 1e-5 {
            return None;
        }
        plane.intersect_ray(o, d).filter(|p| p.is_finite() && p.len() < 1e9)
    }
    fn begin_tool(&mut self, e: &InputEvent, point: [f64; 2]) -> bool {
        if self
            .contacts
            .drag
            .as_ref()
            .is_some_and(|d| self.contacts.items.contains_key(&d.contact) || !matches!(d.work.operation, ToolOperation::Modelling { .. }))
        {
            return false;
        }
        if let Some(edit) = self.modelling.as_ref()
            && let Some(handle) = &edit.handle
        {
            let Some(q) = self.metrics.pixel(point) else {
                return false;
            };
            let mut h = handle.clone();
            let mut move_drag = None;
            let mut half_axis = None;
            if let Some(translation) = h.translation {
                let local = q.map(|v| v / self.metrics.scale);
                let Some(arrows) = self.move_handles() else { return false };
                let Some(grip) = arrows.hit(local) else { return false };
                match grip {
                    MoveGrip::Free => move_drag = Some(MoveDrag::Translate { base: translation, plane: None }),
                    MoveGrip::Plane(plane) => move_drag = Some(MoveDrag::Translate { base: translation, plane: Some(plane) }),
                    MoveGrip::Axis(normal, parameter) => {
                        half_axis = arrows.grabbed_half_axis(normal, local);
                        h.normal = normal;
                        h.parameter = parameter.into();
                        h.distance = translation.dot(normal);
                        h.angular = false;
                        h.units = "mm".into();
                        let Some(plane) = self.move_axis_drag_plane(&h) else { return false };
                        move_drag = Some(MoveDrag::Axis(plane));
                    }
                    MoveGrip::Rotate(normal, key) => {
                        h.normal = normal;
                        h.parameter = "angle".into();
                        h.distance = if key.strip_prefix("rotate_") == edit.params["rotation_axis"].as_str() {
                            h.move_angle_degrees.unwrap_or_default()
                        } else {
                            0.
                        };
                        h.angular = true;
                        h.units = "deg".into();
                        move_drag = Some(MoveDrag::Rotate { grip: key, previous: local, radius: None });
                    }
                }
            } else {
                let Some(p) = crate::picking::project(self.vp(), handle.point(), self.metrics.pixels()) else { return false };
                if (p[0] - q[0]).hypot(p[1] - q[1]) / self.metrics.scale > if self.direct_handles { 24. } else { 16. } {
                    return false;
                }
            }
            let Some(mut plane) = self.model_drag_plane(&h, move_drag) else {
                return false;
            };
            if h.translation.is_some() {
                plane.origin = h.point();
            }
            let Some(anchor) = self.plane_point(point, plane) else {
                return false;
            };
            let Some(model) = &self.model else {
                return false;
            };
            let Some(interaction) = self.contacts.next_interaction.checked_add(1) else {
                return false;
            };
            self.contacts.next_interaction = interaction;
            let work = ToolWork {
                interaction,
                version: 0,
                document_id: model.document_id.clone(),
                geometry_revision: model.geometry_revision,
                operation: ToolOperation::Modelling {
                    token: edit.token,
                    operation: edit.operation.clone(),
                    feature: edit.feature,
                    params: edit.params.clone(),
                },
                commit: false,
            };
            // A completed modelling contact may still have a preview in flight.
            // The new interaction supersedes that ticket without waiting for CAD.
            self.contacts.pending = None;
            self.contacts.drag =
                Some(Drag { contact: e.id, anchor, anchor_radius: h.distance, move_drag, work, state: EditState::Candidate, preview_version: None });
            if h.translation.is_some()
                && let Some(edit) = &mut self.modelling
            {
                if !matches!(move_drag, Some(MoveDrag::Axis(_)))
                    || self.contacts.active_move_parameter.as_ref().is_some_and(|(_, parameter)| parameter != &h.parameter)
                {
                    self.contacts.active_move_parameter = None;
                }
                edit.handle = Some(h);
                self.contacts.move_half_axis = half_axis;
            }
            self.contacts.event(ToolPhase::Begin, Some(anchor));
            return true;
        }
        let Some(h) = self.handle().cloned() else { return false };
        let Some(p) = crate::picking::project(self.vp(), h.point(h.radius), self.metrics.pixels()) else { return false };
        let Some(q) = self.metrics.pixel(point) else { return false };
        if (p[0] - q[0]).hypot(p[1] - q[1]) / self.metrics.scale > 12.0 {
            return false;
        }
        let Some(anchor) = self.plane_point(point, h.plane) else { return false };
        let Some(model) = &self.model else { return false };
        let Some(interaction) = self.contacts.next_interaction.checked_add(1) else { return false };
        self.contacts.next_interaction = interaction;
        let work = ToolWork {
            interaction,
            version: 0,
            document_id: model.document_id.clone(),
            geometry_revision: model.geometry_revision,
            operation: ToolOperation::Radius { radius: h.radius, handle: h.clone() },
            commit: false,
        };
        self.select(Some(Sel::Body { name: h.body.clone() }), false);
        self.contacts.drag =
            Some(Drag { contact: e.id, anchor, anchor_radius: h.radius, move_drag: None, work, state: EditState::Candidate, preview_version: None });
        self.contacts.event(ToolPhase::Begin, Some(anchor));
        if self.contacts.navigating {
            self.contacts.suspend();
        }
        true
    }
    fn update_tool(&mut self, e: &InputEvent, point: [f64; 2], moved: bool) {
        let Some(d) = &self.contacts.drag else { return };
        if d.contact != e.id {
            return;
        }
        if e.geometry_revision != Some(d.work.geometry_revision) {
            self.contacts.cancel_edit();
            return;
        }
        let Some(pixel) = self.metrics.pixel(point).filter(|_| !self.updating) else {
            self.contacts.cancel_edit();
            return;
        };
        let local = pixel.map(|v| v / self.metrics.scale);
        let state = d.state;
        if e.camera_epoch.is_some_and(|epoch| epoch != self.camera_epoch) {
            return;
        }
        if state == EditState::Suspended || state == EditState::Committing {
            return;
        }
        let (plane, factor) = match &d.work.operation {
            ToolOperation::Radius { handle, .. } => (handle.plane, 1.),
            ToolOperation::Modelling { .. } => {
                let Some(h) = self.modelling.as_ref().and_then(|e| e.handle.as_ref()) else {
                    return;
                };
                // Keep the picked drag mapping until navigation rebases the
                // contact, even when a long depth drag moves the pivot across
                // the perspective camera's depth-cone boundary.
                let drag_plane = if state == EditState::Rebase && matches!(d.move_drag, Some(MoveDrag::Axis(_))) {
                    self.move_axis_drag_plane(h)
                } else {
                    self.model_drag_plane(h, d.move_drag)
                };
                let Some(mut plane) = drag_plane else {
                    return;
                };
                if h.translation.is_some() {
                    plane.origin = if state == EditState::Rebase { h.point() } else { d.anchor };
                }
                (plane, h.factor)
            }
            _ => return,
        };
        let Some(world) = self.plane_point(point, plane) else {
            self.contacts.cancel_edit();
            return;
        };
        let turn = if let Some(MoveDrag::Rotate { grip, previous, radius }) = d.move_drag {
            self.move_handles().and_then(|handles| handles.rotation_delta(grip, previous, local, radius))
        } else {
            None
        };
        if let Some(d) = &mut self.contacts.drag {
            if state == EditState::Rebase {
                d.anchor = world;
                if let ToolOperation::Radius { radius, .. } = &d.work.operation {
                    d.anchor_radius = *radius;
                }
                if let ToolOperation::Modelling { .. } = &d.work.operation
                    && let Some(h) = self.modelling.as_ref().and_then(|e| e.handle.as_ref())
                {
                    d.anchor_radius = h.distance;
                    match &mut d.move_drag {
                        Some(MoveDrag::Axis(current)) => *current = plane,
                        Some(MoveDrag::Translate { base, .. }) => {
                            if let Some(translation) = h.translation {
                                *base = translation;
                            }
                        }
                        Some(MoveDrag::Rotate { previous, radius, .. }) => {
                            *previous = local;
                            *radius = None;
                        }
                        None => {}
                    }
                }
                d.state = EditState::Dragging;
                self.contacts.event(ToolPhase::Resume, Some(world));
                return;
            }
            if !moved {
                return;
            }
            let radius = if let Some(MoveDrag::Rotate { previous, radius, .. }) = &mut d.move_drag {
                // Use consecutive actual samples around the displayed pivot. A trip
                // through the center starts a new arc without adding a half-turn.
                *previous = local;
                *radius = turn.map(|(_, r)| r);
                let Some((delta, _)) = turn else { return };
                d.anchor_radius + delta
            } else {
                self.modelling.as_ref().and_then(|e| e.handle.as_ref()).map_or_else(
                    || d.anchor_radius + (world - d.anchor).dot(plane.x) / factor,
                    |h| h.proposal(d.anchor, world, d.anchor_radius, plane.x),
                )
            };
            // Quantise the proposed parameter, never the contact position. Keep
            // the original anchor so sub-step motion accumulates without drift.
            let linear = self.modelling.as_ref().and_then(|edit| edit.handle.as_ref()).is_none_or(|handle| !handle.angular && handle.units == "mm");
            let radius = if linear { quantize(radius, self.drag_step_mm) } else { radius };
            match &mut d.work.operation {
                ToolOperation::Radius { radius: current, .. } => {
                    let radius = radius.clamp(0.5, 50.);
                    if (radius - *current).abs() < 1e-6 {
                        return;
                    }
                    *current = radius;
                }
                ToolOperation::Modelling { params, .. } => {
                    let Some(edit) = &mut self.modelling else { return };
                    let Some(handle) = &mut edit.handle else { return };
                    if let Some(MoveDrag::Translate { base, .. }) = d.move_drag {
                        let delta = world - d.anchor;
                        let translation = base
                            + plane.x * quantize(delta.dot(plane.x), self.drag_step_mm)
                            + plane.y * quantize(delta.dot(plane.y), self.drag_step_mm);
                        if !handle.set_free_translation(params, translation) {
                            return;
                        }
                    } else {
                        if !radius.is_finite() || (radius - handle.distance).abs() < 1e-6 {
                            return;
                        }
                        if let Some(MoveDrag::Rotate { grip, .. }) = d.move_drag {
                            let Some(axis) = grip.strip_prefix("rotate_") else { return };
                            if !crate::modelling::change_move_rotation_axis(params, axis) {
                                return;
                            }
                            handle.move_angle_degrees = Some(radius);
                        }
                        handle.set_parameter(params, radius);
                        if self.automatic_subtract && params.get("_auto_subtract").is_none() && params["operation"] == "new" {
                            params["_auto_subtract"] = json!(true);
                        }
                        if handle.angular {
                            d.anchor = world;
                            d.anchor_radius = radius;
                        }
                        if let Some(translation) = &mut handle.translation {
                            if !handle.angular {
                                *translation += handle.normal * (radius - handle.distance);
                            }
                            self.contacts.active_move_parameter = Some((edit.token, handle.parameter.clone()));
                        }
                        handle.distance = radius;
                    }
                    edit.params = params.clone();
                    edit.version = edit.version.saturating_add(1);
                    // The previous geometry remains display-only while the worker is evaluating.
                    if let Some(previous) = edit.preview.take() {
                        edit.last_preview = Some(previous);
                    }
                }
                _ => return,
            }
            d.work.version = d.work.version.saturating_add(1);
            d.state = EditState::Dragging;
            self.contacts.pending = Some(d.work.clone());
            self.contacts.event(ToolPhase::Update, Some(world));
        }
    }
    fn end_tool(&mut self, e: &InputEvent) {
        let Some(d) = &mut self.contacts.drag else { return };
        if d.contact != e.id {
            return;
        }
        if matches!(d.work.operation, ToolOperation::Modelling { .. }) {
            if e.phase == InputPhase::Cancelled || matches!(d.state, EditState::Suspended | EditState::Rebase) {
                if let Some(edit) = &mut self.modelling {
                    edit.preview = None;
                    edit.last_preview = None;
                }
                self.contacts.cancel_edit();
            } else if d.state == EditState::Dragging {
                // Ending a handle only finalises its proposal. Apply still requires
                // the validated form and accepts one authoritative transaction.
                d.work.version = d.work.version.saturating_add(1);
                self.contacts.pending = Some(d.work.clone());
            } else {
                // Tapping the handle creates no proposal and must release capture.
                self.contacts.cancel_edit();
            }
            return;
        }
        let unchanged = match &d.work.operation {
            ToolOperation::Radius { handle, radius } => (radius - handle.radius).abs() < 1e-6,
            _ => true,
        };
        if e.phase == InputPhase::Cancelled || matches!(d.state, EditState::Suspended | EditState::Rebase) || unchanged {
            self.contacts.cancel_edit();
            return;
        }
        if d.state == EditState::Dragging {
            d.state = EditState::Committing;
            d.work.commit = true;
            d.work.version = d.work.version.saturating_add(1);
            self.contacts.pending = Some(d.work.clone());
            self.contacts.event(ToolPhase::Commit, None);
        } else {
            self.contacts.cancel_edit();
        }
    }

    fn route(&mut self, e: InputEvent) -> Result<bool, AdapterError> {
        // Prediction is optional visual data only. This host deliberately does not request
        // it: no prediction can advance contact anchors, intent, work tickets or history.
        if e.predicted {
            return Ok(false);
        }
        if e.sequence != 0 {
            if e.sequence <= self.contacts.sequence {
                return Ok(false);
            }
            self.contacts.sequence = e.sequence;
        }
        if e.phase == InputPhase::Cancelled && e.id == 0 {
            self.hover = None;
            self.changed();
            return Ok(true);
        }
        let point = [e.x_points, e.y_points];
        let context_ok = (e.scale - self.metrics.scale).abs() < 1e-6
            && e.viewport_epoch.is_none_or(|v| v == self.metrics_epoch)
            && e.document_id.as_ref().is_none_or(|id| self.model.as_ref().is_some_and(|m| &m.document_id == id));
        if !context_ok {
            self.cancel_interactions();
            return Ok(false);
        }
        let camera_current = e.camera_epoch.is_none_or(|epoch| epoch == self.camera_epoch);
        if e.phase == InputPhase::Hover {
            if !camera_current || e.display_preview {
                return Ok(false);
            }
            if self.contacts.drag.is_none() && !self.contacts.navigating && matches!(e.source, InputSource::Pencil | InputSource::Indirect) {
                if self.projection.is_some() {
                    if e.geometry_revision == self.model.as_ref().map(|m| m.geometry_revision) {
                        self.projection_hover(point);
                    }
                } else {
                    self.hover = e.geometry_revision.and_then(|r| self.pick(point, Some(r)));
                }
                self.changed();
                return Ok(true);
            }
            return Ok(false);
        }
        if e.phase == InputPhase::Scroll && e.source == InputSource::Indirect && self.metrics.pixel(point).is_some() {
            self.contacts.cancel_edit();
            self.navigate(&json!({"motion":"zoom","factor":(-e.scroll*0.01).exp().clamp(0.05,20.0)}))?;
            self.changed();
            return Ok(true);
        }
        if e.phase == InputPhase::Began {
            self.contacts.requested_body_move = None;
            if self.contacts.items.contains_key(&e.id) {
                return Ok(false);
            }
            if self.contacts.items.len() >= 16 {
                self.cancel_interactions();
                return Ok(false);
            }
            let valid = !self.numeric_active()
                && (!e.display_preview || self.contacts.sketch.active() || self.modelling.is_some())
                && camera_current
                && !self.updating
                && e.geometry_revision.is_some()
                && self.model.as_ref().is_some_and(|m| Some(m.geometry_revision) == e.geometry_revision);
            let allow_dismissal = self.cancel_tools_on_dismiss || self.modelling.as_ref().is_some_and(|edit| edit.apply_on_tap_away);
            let mut owner = if e.consumed || self.metrics.pixel(point).is_none() {
                Owner::Ui
            } else {
                match e.source {
                    InputSource::Finger => Owner::Navigation,
                    InputSource::Pencil if valid => Owner::PencilCandidate,
                    InputSource::Indirect
                        if (!self.numeric_active()
                            && (!e.display_preview
                                || valid
                                    && self.modelling.is_some()
                                    && (self.direct_handles
                                        || allow_dismissal
                                        || self.modelling.as_ref().is_some_and(|edit| edit.live_profile_picking()))))
                            || e.button != 0 =>
                    {
                        Owner::Pointer
                    }
                    _ => Owner::Suppressed,
                }
            };
            if owner == Owner::PencilCandidate && self.contacts.items.values().any(|c| c.source == InputSource::Pencil && c.owner != Owner::Ui) {
                owner = Owner::Suppressed;
            }
            let direct = self.direct_handles
                && valid
                && self.modelling.as_ref().is_some_and(|edit| edit.handle.is_some())
                && (owner == Owner::Navigation && self.contacts.items.is_empty() || owner == Owner::Pointer && e.button == 0);
            if (owner == Owner::PencilCandidate || direct) && self.begin_tool(&e, point) {
                owner = Owner::Tool;
            }
            // Live source pickers retain their original input geometry while
            // the result preview is displayed.
            if matches!(owner, Owner::PencilCandidate | Owner::Pointer)
                && e.display_preview
                && self.modelling.as_ref().is_some_and(|e| e.preview.is_some() || e.last_preview.is_some())
                && self.modelling.as_ref().is_none_or(|edit| !edit.live_edge_picking() && !edit.live_profile_picking())
            {
                owner = if allow_dismissal { Owner::ModelDismiss } else { Owner::Suppressed };
            }
            // A second finger turns a direct geometry grab into ordinary two-finger
            // navigation. Reject any in-flight sketch preview before rebasing both.
            if owner == Owner::Navigation
                && let Some(contact) = self.contacts.sketch.geometry_contact()
                && self.contacts.items.get(&contact).is_some_and(|c| c.source == InputSource::Finger && c.owner == Owner::SketchTool)
            {
                self.cancel_sketch_input();
                if let Some(contact) = self.contacts.items.get_mut(&contact) {
                    contact.owner = Owner::Navigation;
                }
            }
            if valid
                && e.button == 0
                && self.contacts.items.is_empty()
                && matches!(owner, Owner::PencilCandidate | Owner::Navigation | Owner::Pointer)
                && self.projection.is_none()
                && self.begin_dimension_drag(&e, point)
            {
                owner = Owner::SketchTool;
            }
            if (owner == Owner::PencilCandidate
                || valid
                    && e.button == 0
                    && self.contacts.items.is_empty()
                    && matches!(owner, Owner::Navigation | Owner::Pointer)
                    && (self.contacts.sketch.tool == "sketch.delete" || self.contacts.sketch.tool == "select" && self.direct_handles))
                && self.begin_sketch_input(&e, point)
            {
                owner = Owner::SketchTool;
            }
            let empty_tap_camera = (valid
                && owner == Owner::Navigation
                && self.contacts.items.is_empty()
                && !self.selection.is_empty()
                && !self.contacts.radius_tool
                && !self.contacts.sketch.active()
                && !self.origin.choosing
                && self.modelling.is_none()
                && self.projection.is_none()
                && self.empty_selection_space(point))
            .then_some(self.camera_epoch);
            let body_tap_camera = (valid
                && !e.shift
                && !e.display_preview
                && self.contacts.items.is_empty()
                && matches!(owner, Owner::Navigation | Owner::Pointer | Owner::PencilCandidate | Owner::Tool)
                && self.body_move_available())
            .then_some(self.camera_epoch);
            // Any overlapping contact makes this a combined interaction, even
            // if the second contact ends before this finger releases.
            for contact in self.contacts.items.values_mut() {
                contact.empty_tap_camera = None;
                contact.body_tap_camera = None;
            }
            self.contacts.items.insert(
                e.id,
                Contact {
                    source: e.source,
                    owner,
                    start: point,
                    current: point,
                    began: e.timestamp,
                    timestamp: e.timestamp,
                    moved: owner == Owner::PencilCandidate && self.contacts.navigating,
                    button: e.button,
                    revision: e.geometry_revision,
                    model_token: if valid { self.modelling.as_ref().map(|edit| edit.token) } else { None },
                    empty_tap_camera,
                    body_tap_camera,
                },
            );
            if owner == Owner::Navigation {
                self.contacts.rebase_fingers();
                if self.contacts.fingers().len() > 1 {
                    for contact in self.contacts.items.values_mut().filter(|c| c.owner == Owner::Navigation) {
                        contact.moved = true;
                    }
                }
            }
            self.hover = None;
            self.changed();
            return Ok(!matches!(owner, Owner::Ui | Owner::Suppressed));
        }
        let Some(c) = self.contacts.items.get(&e.id) else { return Ok(false) };
        if c.source != e.source || e.timestamp < c.timestamp {
            self.cancel_interactions();
            return Err(error("input", "contact source changed or time reversed"));
        }
        let owner = c.owner;
        let old = c.current;
        let start = c.start;
        let button = c.button;
        let revision = c.revision;
        let model_token = c.model_token;
        let empty_tap_camera = c.empty_tap_camera;
        let body_tap_camera = c.body_tap_camera;
        let distance = (point[0] - c.start[0]).hypot(point[1] - c.start[1]);
        // Selection has no drag action. Tolerate small Pencil lift motion and
        // retain the target touched down on, as sketch selection already does.
        // Actual tool/sketch drags keep their more precise movement threshold.
        let pencil_tap = e.source == InputSource::Pencil && matches!(owner, Owner::PencilCandidate | Owner::ModelDismiss);
        let moved = c.moved || distance > if pencil_tap { 10.0 } else { 5.0 };
        let tap_point = if pencil_tap { start } else { point };
        let elapsed = e.timestamp - c.began;
        if matches!(owner, Owner::Tool | Owner::SketchTool) && self.metrics.pixel(point).is_none() {
            self.contacts.cancel_edit();
        }
        if let Some(c) = self.contacts.items.get_mut(&e.id) {
            c.current = point;
            c.timestamp = e.timestamp;
            c.moved = moved;
        }
        if matches!(e.phase, InputPhase::Ended | InputPhase::Cancelled) {
            if e.phase == InputPhase::Ended
                && owner == Owner::Navigation
                && self.contacts.orbit_camera.is_some()
                && self.contacts.fingers().len() == 1
            {
                // The lift position is an actual sample too; UIKit need not
                // deliver a separate Moved callback at that final position.
                self.orbit_finger(start, point)?;
            }
            // A handle gets first refusal for dragging, but a stationary Pencil
            // or pointer tap still selects the visible source underneath it.
            // Live edge tools resolve the visible preview back to source inputs.
            let handle_tap = owner == Owner::Tool
                && !moved
                && (!e.display_preview || self.modelling.as_ref().is_some_and(|edit| edit.live_edge_picking() || edit.live_profile_picking()))
                && matches!(e.source, InputSource::Pencil | InputSource::Indirect)
                && self.modelling.as_ref().is_some_and(|edit| {
                    edit.operation != "solid.move"
                        && (edit.live_edge_picking() || edit.live_profile_picking() || edit.preview.is_none() && edit.last_preview.is_none())
                })
                && self
                    .contacts
                    .drag
                    .as_ref()
                    .is_some_and(|drag| drag.state == EditState::Candidate && matches!(drag.work.operation, ToolOperation::Modelling { .. }));
            // End coordinates are actual samples too; never commit the last prediction.
            if owner == Owner::Tool {
                if !camera_current {
                    self.contacts.cancel_edit();
                }
                if e.phase == InputPhase::Ended
                    && self.contacts.drag.as_ref().is_some_and(|d| !matches!(d.state, EditState::Suspended | EditState::Rebase))
                {
                    self.update_tool(&e, point, moved);
                }
                self.end_tool(&e);
            }
            if owner == Owner::SketchTool {
                if !camera_current || revision != e.geometry_revision {
                    self.cancel_sketch_input();
                } else {
                    if e.phase == InputPhase::Ended {
                        self.update_sketch_input(&e, point, moved);
                    }
                    self.end_sketch_input(&e, moved);
                }
            }
            self.contacts.items.remove(&e.id);
            if owner == Owner::Navigation {
                self.contacts.rebase_fingers();
                if self.contacts.fingers().is_empty() {
                    self.contacts.finish_navigation();
                }
            }
            if e.body_move_tap
                && e.phase == InputPhase::Ended
                && !moved
                && button == 0
                && !e.consumed
                && !e.shift
                && !e.display_preview
                && camera_current
                && body_tap_camera == Some(self.camera_epoch)
                && revision.is_some()
                && revision == e.geometry_revision
                && self.metrics.pixel(point).is_some()
                && self.request_body_move(start, revision)
            {
                return Ok(true);
            }
            // A stationary primary tap on empty *displayed* space dismisses the
            // provisional form. Use body picking independent of the selection
            // filter, and the visible preview rather than hidden source faces.
            // Stale/consumed contacts and navigation never dismiss an edit.
            if let Some(edit) = self.modelling.as_ref()
                && (self.cancel_tools_on_dismiss || edit.apply_on_tap_away)
                && (!edit.apply_on_tap_away || edit.selection_field.is_none() || edit.live_profile_picking())
                && edit.body_pick_field().is_none()
                && model_token == Some(edit.token)
                && e.phase == InputPhase::Ended
                && !e.consumed
                && !moved
                && button == 0
                && (matches!(owner, Owner::Navigation | Owner::PencilCandidate | Owner::Pointer | Owner::ModelDismiss) || handle_tap)
                && camera_current
                && revision == e.geometry_revision
                && revision.is_some()
                && self.model.as_ref().is_some_and(|m| Some(m.geometry_revision) == revision)
                && !self.updating
                && !self.contacts.navigating
                && self.metrics.pixel(point).is_some()
                && let Some(pixel) = self.metrics.pixel(tap_point)
                && let Some(model) = self.display_model()
                && model.picks.pick(&self.camera, self.vp(), self.metrics, pixel, crate::PickFilter::Body).is_none()
                && model.picks.pick_profile(&self.camera, self.vp(), self.metrics, pixel).is_none()
                && self.pick_sketch_unfiltered(tap_point).is_none()
                && self.pick_reference(tap_point).is_none()
            {
                let token = edit.token;
                if edit.apply_on_tap_away {
                    let sequence = self.contacts.requested_model_apply.map_or(1, |[_, n]| n.wrapping_add(1));
                    self.contacts.requested_model_apply = Some([token, sequence]);
                } else {
                    self.dismiss_model(token)?;
                    self.contacts.dismissed_model_token = Some(token);
                }
                self.changed();
                return Ok(true);
            }
            if e.phase == InputPhase::Ended
                && !moved
                && button == 0
                && (matches!(owner, Owner::PencilCandidate | Owner::Pointer)
                    || handle_tap
                    || (owner == Owner::Navigation
                        && (self.origin.choosing
                            || self.constraint_tool().is_some()
                            || self.contacts.sketch.tool == "sketch.fillet"
                            || self.projection.is_some()
                            || self.modelling.as_ref().is_some_and(|edit| edit.selection_field.is_some())
                            || self.pick_reference(point).is_some()
                            || (empty_tap_camera == Some(self.camera_epoch)
                                && !e.consumed
                                && !e.display_preview
                                && self.contacts.items.is_empty()
                                && self.empty_selection_space(point)))))
                && camera_current
                && self.metrics.pixel(point).is_some()
                && revision == e.geometry_revision
                && !self.updating
                && !self.numeric_active()
                && revision.is_some()
                && self.model.as_ref().is_some_and(|m| Some(m.geometry_revision) == revision)
                && !self.contacts.navigating
            {
                if self.projection.is_some() {
                    self.projection_tap(tap_point);
                    self.changed();
                    return Ok(true);
                }
                let hit = self.pick(tap_point, revision);
                if hit.is_none()
                    && self.modelling.as_ref().is_some_and(|edit| edit.live_edge_picking())
                    && let (Some(model), Some(pixel)) = (self.display_model(), self.metrics.pixel(tap_point))
                    && model.picks.pick(&self.camera, self.vp(), self.metrics, pixel, crate::PickFilter::Body).is_some()
                {
                    // A generated blend edge or face is occupied preview space,
                    // not an empty-space request to clear the source inputs.
                    return Ok(true);
                }
                // Accumulate real picks, while an ordinary empty-space tap
                // clears the set without requiring a trip through Tools.
                let reattaching = self.modelling.as_ref().is_some_and(|edit| edit.operation == "sketch.redefine");
                let fillet_pair = self.contacts.sketch.tool == "sketch.fillet"
                    && matches!(hit, Some(Sel::SketchCurve { .. }))
                    && matches!(self.selection.as_slice(), [Sel::SketchCurve { .. }]);
                let add = !reattaching && (e.shift || self.multiple && hit.is_some() || fillet_pair);
                if self.constraint_tool().is_some() {
                    // Ineligible geometry is still occupied space. Only a true
                    // miss dismisses the constraint tool.
                    self.constraint_pick(hit.or_else(|| self.pick_sketch_unfiltered(tap_point)))?;
                } else {
                    self.select_tap(hit, add, e.tap_count);
                }
            }
            self.changed();
            return Ok(!matches!(owner, Owner::Ui | Owner::Suppressed));
        }
        if e.phase != InputPhase::Moved {
            return Ok(false);
        }
        match owner {
            Owner::Tool => self.update_tool(&e, point, moved),
            Owner::SketchTool => {
                if !camera_current || revision != e.geometry_revision {
                    self.cancel_sketch_input();
                } else {
                    self.update_sketch_input(&e, point, moved);
                }
            }
            Owner::Navigation => {
                let fingers = self.contacts.fingers();
                let pencil = self.contacts.items.values().any(|c| c.source == InputSource::Pencil && c.owner != Owner::Ui);
                let threshold = if pencil && fingers.len() == 1 { 12.0 } else { 6.0 };
                let intentional = distance > threshold && (!pencil || fingers.len() == 2 || elapsed >= 0.08);
                let compatible = fingers.len() == 1
                    || (fingers.len() == 2 && (fingers[0].1[0] - fingers[1].1[0]).hypot(fingers[0].1[1] - fingers[1].1[1]) >= 24.0);
                if compatible && (self.contacts.navigating || intentional) {
                    if !self.contacts.navigating {
                        self.contacts.navigating = true;
                        self.contacts.suspend();
                    }
                    let delta = [point[0] - old[0], point[1] - old[1]];
                    if fingers.len() == 1 {
                        if !self.planar && self.touch_orbit_follows_viewpoint {
                            self.orbit_finger(start, point)?;
                        } else {
                            self.navigate(&json!({"motion":if self.planar {"pan"} else {"orbit"},"delta":delta,
                                "viewport":[self.metrics.width_points,self.metrics.height_points]}))?;
                        }
                    } else if let Some((_, other)) = fingers.iter().find(|(id, _)| *id != e.id) {
                        self.navigate(&json!({"motion":"pan","delta":[delta[0]*0.5,delta[1]*0.5],"viewport":[self.metrics.width_points,self.metrics.height_points]}))?;
                        let before = (old[0] - other[0]).hypot(old[1] - other[1]);
                        let after = (point[0] - other[0]).hypot(point[1] - other[1]);
                        if before >= 24.0 && after >= 24.0 {
                            self.navigate(&json!({"motion":"zoom","factor":(before/after).clamp(0.05,20.0)}))?;
                            if self.two_finger_twist {
                                let previous_angle = (old[1] - other[1]).atan2(old[0] - other[0]);
                                let current_angle = (point[1] - other[1]).atan2(point[0] - other[0]);
                                let difference = current_angle - previous_angle;
                                // The shortest signed turn avoids a jump at ±pi.
                                let angle = self.snapped_twist(difference.sin().atan2(difference.cos()));
                                self.navigate(&json!({"motion":"roll","angle":angle,
                                    "anchor_points":[(point[0]+other[0])*0.5,(point[1]+other[1])*0.5]}))?;
                            }
                        }
                    }
                }
            }
            Owner::Pointer if button != 0 => {
                self.contacts.cancel_edit();
                let motion = if button == 2 || e.shift || self.planar { "pan" } else { "orbit" };
                self.navigate(&json!({"motion":motion,"delta":[point[0]-old[0],point[1]-old[1]],"viewport":[self.metrics.width_points,self.metrics.height_points]}))?;
            }
            _ => {}
        }
        self.changed();
        Ok(!matches!(owner, Owner::Ui | Owner::Suppressed))
    }
}
