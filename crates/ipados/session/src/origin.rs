//! Native presentation and picking of existing engine reference selections.
//! These guides own no document geometry and never create a sketch themselves.
use solidcraft_engine::geom::prelude::*;
use solidcraft_engine::kernel::api::{Plane, Vec3};
use std::sync::Arc;

use serde::Serialize;
use serde_json::{Value, json};
use solidcraft_engine::{
    Sel,
    geom::{Aabb3, Mesh},
    view::Palette,
};
use solidcraft_viewport::{Rgb, Scene, SceneLine, SceneMesh};

use crate::{AdapterError, Viewport, error, picking::project};

pub(crate) const ITEMS: [&str; 7] = ["O", "X", "Y", "Z", "XY", "XZ", "YZ"];

#[derive(Serialize)]
pub(crate) struct OriginReferences {
    pub visible: [bool; 7],
    pub choosing: bool,
    pub legacy_planes: bool,
    #[serde(skip)]
    overrides: [Option<bool>; 7],
    #[serde(skip)]
    revealed: [bool; 7],
    #[serde(skip)]
    grid_axes: [bool; 3],
    #[serde(skip)]
    pub dirty: bool,
    #[serde(skip)]
    selection: Vec<Sel>,
    #[serde(skip)]
    hover: Option<Sel>,
    #[serde(skip)]
    active: bool,
}

impl Default for OriginReferences {
    fn default() -> Self {
        Self {
            visible: [false; 7],
            choosing: false,
            legacy_planes: false,
            overrides: [None; 7],
            revealed: [false; 7],
            grid_axes: [false; 3],
            dirty: true,
            selection: Vec::new(),
            hover: None,
            active: false,
        }
    }
}

impl OriginReferences {
    fn refresh_visibility(&mut self) {
        self.visible =
            std::array::from_fn(|i| self.revealed[i] || self.overrides[i].unwrap_or(self.choosing || (1..4).contains(&i) && self.grid_axes[i - 1]));
        self.dirty = true;
    }

    pub fn set_grid_axes(&mut self, axes: [bool; 3]) {
        if self.grid_axes != axes {
            self.grid_axes = axes;
            self.refresh_visibility();
        }
    }

    pub fn axis_visible(&self, index: usize, automatic: bool) -> bool {
        self.overrides.get(index + 1).copied().flatten().unwrap_or(self.choosing || automatic)
    }

    // Automatic grid guides stay non-interactive, like the neutral grid. An
    // explicit Show (or the plane chooser) exposes the engine reference identity.
    fn reference_visible(&self, index: usize) -> bool {
        self.visible.get(index) == Some(&true) && (self.choosing || self.overrides.get(index) == Some(&Some(true)))
    }

    pub fn set_choosing(&mut self, choosing: bool) {
        self.choosing = choosing;
        self.revealed.fill(false);
        self.refresh_visibility();
    }

    pub fn update_feedback(&mut self, selection: &[Sel], hover: &Option<Sel>, active: bool) {
        if self.selection != selection || self.hover != *hover || self.active != active {
            self.selection = selection.to_vec();
            self.hover = hover.clone();
            self.active = active;
            self.dirty = true;
        }
    }
}

impl Viewport {
    pub(crate) fn clear_hidden_reference_selection(&mut self) {
        self.selection = self
            .selection
            .iter()
            .filter(|entity| match entity {
                Sel::Plane { .. } | Sel::Axis { .. } => self.reference_available(entity),
                Sel::Vertex { body, .. } if body.is_empty() => self.reference_available(entity),
                _ => true,
            })
            .cloned()
            .collect();
    }

    pub(crate) fn origin_command(&mut self, id: &str, params: &Value) -> Result<bool, AdapterError> {
        match id {
            "view.origin_style" => {
                let legacy =
                    params.get("legacy").and_then(Value::as_bool).ok_or_else(|| error("bad_params", "ui.ipados.view.plane_style_boolean"))?;
                self.cancel_interactions();
                self.origin.legacy_planes = legacy;
            }
            "view.origin" => {
                let visible = match params.get("visible") {
                    Some(Value::Null) => None,
                    Some(Value::Bool(value)) => Some(*value),
                    _ => return Err(error("bad_params", "ui.ipados.sketch.reference_visibility_boolean")),
                };
                let range = if let Some(group) = params.get("group") {
                    if params.get("item").is_some() {
                        return Err(error("bad_params", "ui.ipados.sketch.reference_unknown"));
                    }
                    match group.as_str() {
                        Some("axes") => 1..4,
                        Some("planes") => 4..7,
                        _ => return Err(error("bad_params", "ui.ipados.sketch.reference_unknown")),
                    }
                } else if let Some(item) = params.get("item") {
                    let index = item
                        .as_str()
                        .and_then(|name| ITEMS.iter().position(|item| *item == name))
                        .ok_or_else(|| error("bad_params", "ui.ipados.sketch.reference_unknown"))?;
                    index..index + 1
                } else {
                    0..ITEMS.len()
                };
                self.origin.overrides.get_mut(range.clone()).ok_or_else(|| error("bad_params", "ui.ipados.sketch.reference_unknown"))?.fill(visible);
                // A visibility control used after opening the picker still wins.
                if let Some(revealed) = self.origin.revealed.get_mut(range) {
                    revealed.fill(false);
                }
                self.origin.refresh_visibility();
                self.selection.retain(|s| match s {
                    Sel::Plane { .. } | Sel::Axis { .. } => false,
                    Sel::Vertex { body, .. } => !body.is_empty(),
                    _ => true,
                });
                self.cancel_interactions();
            }
            "view.choose_sketch_plane" => {
                let reveal_hidden = match params.get("reveal_hidden") {
                    None => true,
                    Some(Value::Bool(value)) => *value,
                    _ => return Err(error("bad_params", "ui.ipados.sketch.reference_visibility_boolean")),
                };
                if self.updating || self.numeric.is_some() || self.modelling.is_some() || self.model.as_ref().is_none_or(|m| m.sketch.is_some()) {
                    return Err(error("disabled", "ui.ipados.workspace.finish_edit"));
                }
                self.cancel_interactions();
                if self.plane_camera.is_none() {
                    self.plane_camera = Some((self.camera, self.planar));
                }
                self.plane_preview = None;
                self.origin.set_choosing(true);
                // Reveal the plane targets for this interaction only. Saved Hide
                // overrides return when preview, creation or cancellation ends it.
                if reveal_hidden {
                    self.origin.revealed = [false, false, false, false, true, true, true];
                    self.origin.refresh_visibility();
                }
                self.contacts.radius_tool = false;
                self.planar = false;
                self.selection.clear();
                // Origin references may lie outside a model moved far from zero.
                self.camera.set_view(solidcraft_viewport::StandardView::Iso);
                self.fit_bounds(self.reference_bounds());
            }
            _ => return Ok(false),
        }
        self.origin.dirty = true;
        self.changed();
        Ok(true)
    }

    fn references_active(&self) -> bool {
        self.model.as_ref().is_some_and(|m| m.sketch.is_none()) && self.plane_preview.is_none() && self.numeric.is_none() && self.modelling.is_none()
    }

    pub(crate) fn update_reference_feedback(&mut self) {
        self.origin.update_feedback(&self.selection, &self.hover, self.references_active());
    }

    fn reference_size(&self) -> f64 {
        self.model.as_ref().map_or(25.0, |m| (m.bounds.diagonal() * 0.4).clamp(25.0, 1e9))
    }

    fn reference_planes(&self) -> Vec<(String, Plane)> {
        if !self.references_active() {
            return Vec::new();
        }
        let mut planes: Vec<_> = [("XY", Plane::XY), ("XZ", Plane::XZ), ("YZ", Plane::YZ)]
            .into_iter()
            .zip(self.origin.visible.iter().skip(4))
            .filter(|(_, visible)| **visible)
            .map(|((name, plane), _)| (name.to_string(), plane))
            .collect();
        if self.origin.choosing
            && let Some(model) = &self.model
        {
            planes.extend(model.construction_planes.iter().cloned());
        }
        planes
    }

    fn compact_reference_plane(&self, name: &str) -> bool {
        !self.origin.legacy_planes && matches!(name, "XY" | "XZ" | "YZ")
    }

    fn reference_plane_size(&self, name: &str) -> f64 {
        self.reference_size() * if self.compact_reference_plane(name) { 0.5 } else { 1.0 }
    }

    fn reference_plane_offset(&self, name: &str) -> f64 {
        if self.compact_reference_plane(name) { self.reference_plane_size(name) * 0.1 } else { 0.0 }
    }

    fn corners(&self, name: &str, plane: Plane) -> [Vec3; 4] {
        let size = self.reference_plane_size(name);
        let x = plane.x * size;
        // XZ's native sketch Y points down; origin guides extend toward world +Z.
        let y = plane.y * if name == "XZ" { -size } else { size };
        // Offset only the display patch within its actual plane. Modelling keeps
        // the engine plane and origin, while guides leave a gap beside both axes.
        let origin = plane.origin + (x + y) * (self.reference_plane_offset(name) / size);
        [origin, origin + x, origin + x + y, origin + y]
    }

    pub(crate) fn reference_bounds(&self) -> Aabb3 {
        let mut bounds = self.display_model().map(|m| m.bounds).unwrap_or_default();
        if self.references_active() {
            for (name, plane) in self.reference_planes() {
                for point in self.corners(&name, plane) {
                    bounds.add(point);
                }
            }
            for (index, axis) in [Vec3::ZERO, Vec3::X, Vec3::Y, Vec3::Z].into_iter().enumerate() {
                if self.origin.reference_visible(index) {
                    bounds.add(Vec3::ZERO);
                    bounds.add(axis * self.reference_size() * 1.2);
                }
            }
        }
        bounds
    }

    pub(crate) fn reference_available(&self, entity: &Sel) -> bool {
        if !self.references_active() {
            return false;
        }
        match entity {
            Sel::Plane { name } => self.reference_planes().iter().any(|(n, _)| n == name),
            Sel::Axis { name } => ITEMS.iter().position(|n| *n == name).is_some_and(|i| (1..4).contains(&i) && self.origin.reference_visible(i)),
            Sel::Vertex { body, point } => body.is_empty() && *point == Vec3::ZERO && self.origin.visible.first() == Some(&true),
            _ => false,
        }
    }

    pub(crate) fn pick_reference(&self, points: [f64; 2]) -> Option<Sel> {
        if !self.references_active() {
            return None;
        }
        let model = self.model.as_ref()?;
        let pixel = self.metrics.pixel(points)?;
        let [w, h] = self.metrics.pixels();
        let screen = |p| project(self.vp(), p, [w, h]);
        let visible = |p| model.picks.visible(&self.camera, self.vp(), self.metrics, p);
        let tolerance = 10.0 * self.metrics.scale;
        if !self.origin.choosing {
            if self.origin.visible.first() == Some(&true)
                && visible(Vec3::ZERO)
                && screen(Vec3::ZERO).is_some_and(|p| (p[0] - pixel[0]).hypot(p[1] - pixel[1]) <= tolerance)
            {
                return Some(Sel::Vertex { body: String::new(), point: Vec3::ZERO });
            }
            let (ray_origin, ray_direction) = model.picks.ray(&self.camera, pixel[0], pixel[1], w, h);
            for (index, axis) in [Vec3::X, Vec3::Y, Vec3::Z].into_iter().enumerate() {
                if !self.origin.reference_visible(index + 1) {
                    continue;
                }
                let Some([start_world, end_world]) = self.reference_axis_segment(axis, self.reference_size() * 1.2) else { continue };
                // Work in world space: long faded endpoints may be clipped while
                // the middle is visible, and screen interpolation is nonlinear
                // under perspective. Axes pointing straight at the eye have no
                // useful line target.
                let dot = axis.dot(ray_direction);
                let denominator = 1.0 - dot * dot;
                if denominator < 1e-9 {
                    continue;
                }
                let relative = ray_origin - start_world;
                let along = ((axis.dot(relative) - dot * ray_direction.dot(relative)) / denominator).clamp(0.0, (end_world - start_world).dot(axis));
                let hit = start_world + axis * along;
                let Some(projected) = screen(hit) else { continue };
                if (pixel[0] - projected[0]).hypot(pixel[1] - projected[1]) <= tolerance && visible(hit) {
                    return Some(Sel::Axis { name: ITEMS.get(index + 1)?.to_string() });
                }
            }
        }
        let (origin, direction) = model.picks.ray(&self.camera, pixel[0], pixel[1], w, h);
        self.reference_planes()
            .into_iter()
            .filter_map(|(name, plane)| {
                // Edge-on planes have no usable target area.
                if plane.normal().dot(direction).abs() < 0.04 {
                    return None;
                }
                let hit = plane.intersect_ray(origin, direction)?;
                let p = plane.to_local(hit);
                let y = if name == "XZ" { -p.y } else { p.y };
                let start = self.reference_plane_offset(&name);
                let end = start + self.reference_plane_size(&name);
                let depth = (hit - origin).dot(direction);
                ((start..=end).contains(&p.x) && (start..=end).contains(&y) && screen(hit).is_some() && visible(hit))
                    .then_some((depth, Sel::Plane { name }))
            })
            .min_by(|a, b| a.0.total_cmp(&b.0))
            .map(|(_, entity)| entity)
    }

    pub(crate) fn reference_color(&self, entity: &Sel, color: Rgb) -> Rgb {
        if self.selection.contains(entity) {
            Palette::DEFAULT.body_selected
        } else if self.hover.as_ref() == Some(entity) {
            Palette::DEFAULT.sketch_construction
        } else {
            color
        }
    }

    pub(crate) fn draw_references(&self, scene: &mut Scene) {
        if !self.references_active() {
            return;
        }
        let palette = Palette::DEFAULT;
        for (name, plane) in self.reference_planes() {
            let entity = Sel::Plane { name: name.clone() };
            let base = if !self.compact_reference_plane(&name) {
                match name.as_str() {
                    "XY" => palette.axes[2],
                    "XZ" => palette.axes[1],
                    "YZ" => palette.axes[0],
                    _ => palette.sketch_construction,
                }
            } else {
                palette.grid_major
            };
            let color = self.reference_color(&entity, base);
            let points = self.corners(&name, plane);
            let mesh =
                Mesh { positions: points.to_vec(), normals: vec![plane.normal(); 4], triangles: vec![[0, 1, 2], [0, 2, 3]], ..Mesh::default() };
            scene.meshes.push(SceneMesh {
                mesh: Arc::new(mesh),
                color,
                face_colors: Vec::new(),
                finish: None,
                opacity: if color != base { 0.4 } else { 0.16 },
                shown: 1.0,
                closed: false,
                hatch: solidcraft_viewport::hatch::Hatch(0),
                values: None,
                motion_slot: 0,
            });
            scene.lines.push(SceneLine {
                points: points.into_iter().chain(points.first().copied()).collect(),
                color,
                alpha: 0.85,
                width: 1.5 * self.metrics.scale,
                on_top: false,
                motion_slot: 0,
            });
        }
        for (index, axis) in [Vec3::X, Vec3::Y, Vec3::Z].into_iter().enumerate() {
            if self.origin.visible.get(index + 1) != Some(&true) {
                continue;
            }
            let Some(name) = ITEMS.get(index + 1) else { continue };
            if self.axis_drawn_in_grid(axis) {
                continue;
            }
            let Some(points) = self.reference_axis_segment(axis, self.reference_size() * 1.2) else { continue };
            let color = self.reference_color(&Sel::Axis { name: name.to_string() }, palette.axes[index]);
            scene.lines.push(SceneLine {
                points: points.to_vec(),
                color,
                alpha: self.axis_opacity(color),
                width: 2.5 * self.metrics.scale,
                on_top: false,
                motion_slot: 0,
            });
        }
        if self.origin.visible.first() == Some(&true) {
            let color = self.reference_color(&Sel::Vertex { body: String::new(), point: Vec3::ZERO }, palette.edge);
            let (right, up, _) = self.camera.basis();
            let radius = 4.0 * 2.0 * self.camera.half_height() / self.metrics.height_points.max(1.0);
            let positions: Vec<_> = (0..16)
                .map(|i| {
                    let angle = f64::from(i) * std::f64::consts::TAU / 16.0;
                    (right * angle.cos() + up * angle.sin()) * radius
                })
                .collect();
            let mesh =
                Mesh { positions, normals: vec![self.camera.back(); 16], triangles: (1..15).map(|i| [0, i, i + 1]).collect(), ..Mesh::default() };
            scene.meshes.push(SceneMesh::solid(Arc::new(mesh), color));
        }
    }

    pub(crate) fn reference_labels(&self) -> Vec<Value> {
        if !self.references_active() {
            return Vec::new();
        }
        let mut labels = Vec::new();
        let mut add = |name: &str, entity: Sel, world: Vec3| {
            if let Some(p) = project(self.vp(), world, self.metrics.pixels()) {
                labels.push(json!({"name":name,"entity":entity,"position":[p[0]/self.metrics.scale,p[1]/self.metrics.scale],"selected":self.selection.contains(&entity)}));
            }
        };
        for (name, plane) in self.reference_planes() {
            if self.origin.legacy_planes || !matches!(name.as_str(), "XY" | "XZ" | "YZ") {
                let corners = self.corners(&name, plane);
                add(&name, Sel::Plane { name: name.clone() }, corners[2]);
            }
        }
        for (index, axis) in [Vec3::ZERO, Vec3::X, Vec3::Y, Vec3::Z].into_iter().enumerate() {
            if !self.origin.reference_visible(index) {
                continue;
            }
            let Some(name) = ITEMS.get(index) else { continue };
            let entity = if index == 0 { Sel::Vertex { body: String::new(), point: Vec3::ZERO } } else { Sel::Axis { name: name.to_string() } };
            add(name, entity, axis * self.reference_size() * 1.2);
        }
        labels
    }
}
