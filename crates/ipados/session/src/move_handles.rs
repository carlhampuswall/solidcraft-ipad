//! Screen-sized translation and rotation grips at the moving body's world-space center.
use serde_json::{Value, json};
use solidcraft_engine::kernel::api::{Plane, Vec3};
use solidcraft_engine::{geom::prelude::*, view::Palette};
use solidcraft_viewport::{Camera, Mat4, Rgb, Scene, SceneLine};

use crate::{Viewport, modelling::ModelHandle, picking::project};

const AXES: [(Vec3, &str); 3] = [(Vec3::X, "translate_x"), (Vec3::Y, "translate_y"), (Vec3::Z, "translate_z")];
pub(crate) const HOME_SIGNS: [f64; 3] = [1., -1., 1.];
const OCTANT_HYSTERESIS: f64 = 0.06;
const AXIS_CROSSFADE: f64 = 0.20;
const MIN_VISIBLE_ALPHA: f32 = 1. / 255.;
const MIN_PICK_ALPHA: f32 = 0.18;
const ROTATIONS: [&str; 3] = ["rotate_x", "rotate_y", "rotate_z"];
const PLANES: [(Plane, &str); 3] = [(Plane::XY, "plane_xy"), (Plane::YZ, "plane_yz"), (Plane::XZ, "plane_zx")];
const LENGTH: f64 = 58.;
const AXIS_STEM_START: f64 = 33.;
const CENTER_RADIUS: f64 = 12.;
// A nearly axial view has no reliable projected bearing. Ease its arrow
// into the space between the other two controls as that projection collapses.
const DEPTH_INNER: f64 = 0.08;
const DEPTH_OUTER: f64 = 0.18;
const ARC_RADIUS: f64 = 50.;
const ARC_HALF_ANGLE: f64 = std::f64::consts::PI / 9.;
const ARC_PICK_RADIUS: f64 = 15.;
const EDGE_ON_INCIDENCE: f64 = 0.18;
const PAD_INNER: f64 = 12.;
const PAD_OUTER: f64 = 26.;

/// Orthonormal basis of the world-space circle perpendicular to its rotation axis.
#[derive(Clone, Copy)]
struct RotationArc {
    radial: Vec3,
    tangent: Vec3,
}

impl RotationArc {
    /// Center the arc between its two displayed shafts. The tangent follows
    /// the right-hand rule about the positive world axis even in a negative quadrant.
    fn for_axis(i: usize, displayed: &[Vec3; 3]) -> Self {
        let axis = AXES[i].0;
        let radial = (displayed[(i + 1) % 3] + displayed[(i + 2) % 3]) * std::f64::consts::FRAC_1_SQRT_2;
        Self { radial, tangent: axis.cross(radial) }
    }

    fn offset(&self, angle: f64) -> Vec3 {
        (self.radial * angle.cos() + self.tangent * angle.sin()) * ARC_RADIUS
    }

    fn points(&self) -> [Vec3; 13] {
        std::array::from_fn(|i| self.offset((i as f64 / 6. - 1.) * ARC_HALF_ANGLE))
    }

    /// How far a cylinder intersection falls outside the displayed arc.
    fn angular_miss(&self, radius: Vec3) -> f64 {
        let angle = radius.dot(self.tangent).atan2(radius.dot(self.radial));
        (angle - angle.clamp(-ARC_HALF_ANGLE, ARC_HALF_ANGLE)).abs()
    }

    fn arrowhead(&self, angle: f64) -> [Vec3; 3] {
        let (s, c) = angle.sin_cos();
        let tip = self.offset(angle);
        let tangent = self.tangent * c - self.radial * s;
        let side = tip / ARC_RADIUS;
        let base = tip - tangent * (angle.signum() * 7.);
        [base + side * 4., tip, base - side * 4.]
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum MoveGrip {
    Free,
    Axis(Vec3, &'static str),
    Plane(Plane),
    Rotate(Vec3, &'static str),
}

#[derive(Clone, Copy)]
struct AxisArrow {
    index: usize,
    direction: Vec3,
    half_axis: Vec3,
    opacity: f32,
}

impl AxisArrow {
    fn tip(&self) -> Vec3 {
        self.direction * LENGTH
    }

    fn grip(&self) -> MoveGrip {
        let (normal, parameter) = AXES[self.index];
        MoveGrip::Axis(normal, parameter)
    }
}

/// Screen angles (measured from camera right towards camera up) for the
/// single axis whose projected direction can become undefined at the pole.
#[derive(Clone, Copy)]
pub(crate) struct PoleBearing {
    index: usize,
    guide: f64,
    turn: f64,
}

impl PoleBearing {
    fn direction(self, inclination: f64, right: Vec3, up: Vec3) -> Vec3 {
        let t = ((inclination - DEPTH_INNER) / (DEPTH_OUTER - DEPTH_INNER)).clamp(0., 1.);
        let angle = self.guide + self.turn * (t * t * (3. - 2. * t));
        right * angle.cos() + up * angle.sin()
    }
}

pub(crate) struct MoveHandles {
    center: Vec3,
    screen: [f64; 2],
    right: Vec3,
    up: Vec3,
    world_per_point: f64,
    directions: [Vec3; 3],
    displayed: [Vec3; 3],
    sector_alpha: [f32; 3],
    to_eye: Vec3,
    camera: Camera,
    vp: Mat4,
    size: [f64; 2],
}

fn smooth_alpha(t: f64) -> f32 {
    let t = t.clamp(0., 1.);
    (t * t * (3. - 2. * t)) as f32
}

impl ModelHandle {
    pub(crate) fn eye_direction(&self, camera: &Camera) -> Vec3 {
        if camera.fov > 0. && self.translation.is_some() {
            (camera.eye() - self.point()).normalized().unwrap_or_else(|| camera.back())
        } else {
            camera.back()
        }
    }

    pub(crate) fn set_free_translation(&mut self, params: &mut Value, translation: Vec3) -> bool {
        let Some(previous) = self.translation else { return false };
        if !translation.is_finite() || translation.dist(previous) < 1e-6 {
            return false;
        }
        // Preserve expressions on axes that the stroke has not changed.
        for (axis, key) in AXES {
            if (translation - previous).dot(axis).abs() >= 1e-9 {
                params[key] = json!(format!("{} mm", translation.dot(axis)));
            }
        }
        self.translation = Some(translation);
        self.distance = translation.dot(self.normal);
        true
    }
}

impl Viewport {
    /// Each shaft occupies its camera-facing half-axis. Retain its bearing
    /// around a side-on view so small finger or pen motions cannot flip it back and forth.
    pub(crate) fn update_move_display_signs(&mut self) {
        let Some(handle) = self.modelling.as_ref().and_then(|edit| edit.handle.as_ref()).filter(|h| h.translation.is_some()) else {
            self.move_display_signs = HOME_SIGNS;
            self.move_sector_settling = [false; 3];
            self.move_pole = None;
            return;
        };
        let to_eye = handle.eye_direction(&self.camera);
        for (((axis, _), sign), settling) in AXES.into_iter().zip(&mut self.move_display_signs).zip(&mut self.move_sector_settling) {
            let facing = to_eye.dot(axis);
            if facing * *sign < -OCTANT_HYSTERESIS {
                *sign = -*sign;
                *settling = true;
            }
            if (facing * *sign - OCTANT_HYSTERESIS).abs() >= OCTANT_HYSTERESIS {
                *settling = false;
            }
        }
        self.move_pole = self.pole_bearing(to_eye);
    }

    fn pole_bearing(&self, to_eye: Vec3) -> Option<PoleBearing> {
        let index = AXES.iter().position(|(axis, _)| axis.cross(to_eye).len() < DEPTH_OUTER)?;
        let (right, up, back) = self.camera.basis();
        // Perspective screen derivative at the pivot. This also covers an
        // orthographic camera where to_eye == back.
        let bearing = |i: usize| {
            let axis = AXES[i].0 * self.move_display_signs[i];
            (axis * to_eye.dot(back) - to_eye * axis.dot(back)).normalized()
        };
        let angle = |dir: Vec3| dir.dot(up).atan2(dir.dot(right));
        let mut pole = match self.move_pole.filter(|p| p.index == index) {
            Some(pole) => pole,
            None => {
                // Pin this gap in screen space on entry. The neighbouring
                // shafts may switch half-axes before the camera leaves the cone.
                let gap = -(bearing((index + 1) % 3)? + bearing((index + 2) % 3)?);
                PoleBearing { index, guide: angle(gap), turn: 0. }
            }
        };
        if let Some(raw) = bearing(index) {
            let reference = if AXES[index].0.cross(to_eye).len() <= DEPTH_INNER { 0. } else { pole.turn };
            let delta = angle(raw) - pole.guide - reference;
            pole.turn = reference + delta.sin().atan2(delta.cos());
        }
        Some(pole)
    }

    pub(crate) fn move_handles(&self) -> Option<MoveHandles> {
        let handle = self.modelling.as_ref()?.handle.as_ref()?;
        let center = handle.origin + handle.translation?;
        if !self.direct_handles || self.updating || self.metrics.height_points <= 0. {
            return None;
        }
        let (right, up, back) = self.camera.basis();
        let vp = self.vp();
        let pixels = self.metrics.pixels();
        let pixel = project(vp, center, pixels)?;
        let screen = pixel.map(|v| v / self.metrics.scale);
        let half_height =
            if self.camera.fov > 0. { (self.camera.eye() - center).dot(back) * (self.camera.fov * 0.5).tan() } else { self.camera.half_height() };
        let world_per_point = 2. * half_height / self.metrics.height_points;
        if !world_per_point.is_finite() || world_per_point <= 0. {
            return None;
        }
        let mut directions = [Vec3::ZERO; 3];
        let displayed = std::array::from_fn(|i| AXES[i].0 * self.move_display_signs[i]);
        let to_eye = handle.eye_direction(&self.camera);
        let sector_alpha = std::array::from_fn(|i| {
            let facing = displayed[i].dot(to_eye) / OCTANT_HYSTERESIS;
            // Fade the old quadrant to zero at the hysteresis crossing. The
            // newly chosen quadrant recovers as the camera leaves that crossing.
            let fade = if self.move_sector_settling[i] { (facing - 1.).abs() } else { 1. };
            smooth_alpha(fade.min(1. + facing))
        });
        for (i, axis) in displayed.into_iter().enumerate() {
            directions[i] = project(vp, center + axis * world_per_point, pixels)
                .and_then(|p| (right * (p[0] - pixel[0]) - up * (p[1] - pixel[1])).normalized())
                .or_else(|| (axis - back * axis.dot(back)).normalized())
                .unwrap_or(Vec3::ZERO);
        }
        if let Some(pole) = self.move_pole {
            let inclination = displayed[pole.index].cross(to_eye).len();
            directions[pole.index] = pole.direction(inclination, right, up);
        }
        Some(MoveHandles {
            center,
            screen,
            right,
            up,
            world_per_point,
            directions,
            displayed,
            sector_alpha,
            to_eye,
            camera: self.camera,
            vp,
            size: [self.metrics.width_points, self.metrics.height_points],
        })
    }
}

impl MoveHandles {
    /// Transfer visibility between fixed-size ends as an axis passes through
    /// side-on. The previous octant alone must not determine which end is drawn.
    fn axis_arrows(&self) -> impl Iterator<Item = AxisArrow> + Clone + '_ {
        (0..AXES.len()).flat_map(move |index| {
            [1., -1.].into_iter().filter_map(move |side| {
                let half_axis = self.displayed[index] * side;
                let opacity = smooth_alpha((self.to_eye.dot(half_axis) / AXIS_CROSSFADE + 1.) * 0.5);
                // The render palette stores eight-bit alpha.
                (opacity >= MIN_VISIBLE_ALPHA).then(|| AxisArrow { index, direction: self.directions[index] * side, half_axis, opacity })
            })
        })
    }

    pub(crate) fn grabbed_half_axis(&self, normal: Vec3, local: [f64; 2]) -> Option<Vec3> {
        self.axis_arrows()
            .filter(|a| AXES[a.index].0 == normal && a.opacity >= MIN_PICK_ALPHA)
            .min_by(|a, b| {
                let distance = |arrow: &AxisArrow| {
                    let p = self.screen_point(arrow.tip());
                    (p[0] - local[0]).hypot(p[1] - local[1])
                };
                distance(a).total_cmp(&distance(b))
            })
            .map(|arrow| arrow.half_axis)
    }

    pub(crate) fn readout_tip(&self, parameter: &str, half_axis: Option<Vec3>) -> Option<[f64; 2]> {
        if let Some(arrow) = self.axis_arrows().find(|a| Some(a.half_axis) == half_axis && AXES[a.index].1 == parameter) {
            return Some(self.screen_point(arrow.tip()));
        }
        self.tip_for(parameter)
    }

    fn tip_offset(&self, index: usize) -> Vec3 {
        self.directions[index] * LENGTH
    }

    /// Dragging outward in a depth view follows the same screen bearing that
    /// was drawn, applying the sign of the displayed world half-axis.
    pub(crate) fn depth_drag_plane(&self, handle: &ModelHandle) -> Option<Plane> {
        let i = AXES.iter().position(|&(normal, _)| normal == handle.normal)?;
        if handle.normal.cross(self.to_eye).len() >= DEPTH_OUTER {
            return None;
        }
        let x = self.directions[i] * self.displayed[i].dot(handle.normal);
        Some(Plane { origin: handle.point(), x, y: self.camera.back().cross(x) })
    }

    fn screen_point(&self, offset: Vec3) -> [f64; 2] {
        [self.screen[0] + offset.dot(self.right), self.screen[1] - offset.dot(self.up)]
    }

    /// Project the actual 3D ring into the same point-sized camera plane as the translation arrows.
    fn projected_offset(&self, offset: Vec3) -> Option<Vec3> {
        let [x, y] = project(self.vp, self.center + offset * self.world_per_point, self.size)?;
        Some(self.right * (x - self.screen[0]) - self.up * (y - self.screen[1]))
    }

    /// Place each pad in the same world quadrant as its two translation shafts.
    fn pad_corners(&self, plane: Plane) -> Option<[Vec3; 4]> {
        if self.to_eye.dot(plane.normal()).abs() < EDGE_ON_INCIDENCE || self.plane_alpha(plane.normal()) < MIN_VISIBLE_ALPHA {
            return None;
        }
        let [x, y, z] = self.displayed;
        let (u, v) = if plane == Plane::XY {
            (x, y)
        } else if plane == Plane::YZ {
            (y, z)
        } else {
            (z, x)
        };
        let start = (u + v) * PAD_INNER;
        let side = PAD_OUTER - PAD_INNER;
        Some([start, start + u * side, start + (u + v) * side, start + v * side])
    }

    fn visible_arc(&self, i: usize) -> Option<RotationArc> {
        let normal = AXES[i].0;
        (self.to_eye.dot(normal).abs() >= EDGE_ON_INCIDENCE && self.plane_alpha(normal) >= MIN_VISIBLE_ALPHA)
            .then(|| RotationArc::for_axis(i, &self.displayed))
    }

    fn plane_alpha(&self, normal: Vec3) -> f32 {
        AXES.into_iter().zip(self.sector_alpha).filter(|((axis, _), _)| normal.dot(*axis) == 0.).map(|(_, alpha)| alpha).fold(1., f32::min)
    }

    /// Recover a radius in the rotation plane. Near an edge-on view a plane
    /// intersection amplifies pen jitter. Intersect the cylinder instead, choosing
    /// the branch nearest the contact, then the last radius if both look alike.
    fn rotation_radius(&self, index: usize, edge_on: bool, p: [f64; 2], previous: Option<Vec3>) -> Option<Vec3> {
        let axis = AXES[index].0;
        let (eye, ray) = self.camera.ray(p[0], p[1], self.size[0], self.size[1]);
        let origin = (eye - self.center) / self.world_per_point;
        if !edge_on {
            let incidence = ray.dot(axis);
            if incidence.abs() < 1e-6 {
                return None;
            }
            let radius = origin - ray * (origin.dot(axis) / incidence);
            return (radius.len() >= CENTER_RADIUS).then_some(radius);
        }
        let perpendicular = |v: Vec3| v - axis * v.dot(axis);
        let dir = perpendicular(ray).normalized()?;
        let o = perpendicular(origin);
        let closest = o - dir * o.dot(dir);
        let depth = (ARC_RADIUS * ARC_RADIUS - closest.dot(closest)).max(0.).sqrt();
        let near = closest - dir * depth;
        let far = closest + dir * depth;
        let miss = |r| {
            let screen = self.screen_point(self.projected_offset(r)?);
            Some((screen[0] - p[0]).hypot(screen[1] - p[1]))
        };
        let diff = miss(near)? - miss(far)?;
        if diff.abs() >= 0.5 {
            return Some(if diff < 0. { near } else { far });
        }
        let arc = RotationArc::for_axis(index, &self.displayed);
        if previous.is_none() {
            let gap = arc.angular_miss(near) - arc.angular_miss(far);
            if gap.abs() > 1e-6 {
                return Some(if gap < 0. { near } else { far });
            }
        }
        let hint = previous.unwrap_or(arc.radial);
        Some(if hint.dot(near) >= hint.dot(far) { near } else { far })
    }

    pub(crate) fn rotation_delta(&self, key: &str, from: [f64; 2], to: [f64; 2], previous_radius: Option<Vec3>) -> Option<(f64, Vec3)> {
        let index = ROTATIONS.iter().position(|k| *k == key)?;
        let axis = AXES[index].0;
        let edge_on = self.to_eye.dot(axis).abs() < EDGE_ON_INCIDENCE;
        let a = self.rotation_radius(index, edge_on, from, previous_radius)?;
        let b = self.rotation_radius(index, edge_on, to, Some(a))?;
        if !edge_on && Vec3::ZERO.dist_to_segment(a, b) < CENTER_RADIUS {
            return None;
        }
        let angle = a.cross(b).dot(axis).atan2(a.dot(b)).to_degrees();
        angle.is_finite().then_some((angle, b))
    }

    pub(crate) fn tip_for(&self, parameter: &str) -> Option<[f64; 2]> {
        if let Some(index) = ROTATIONS.iter().position(|key| *key == parameter) {
            return Some(self.screen_point(self.projected_offset(self.visible_arc(index)?.offset(0.))?));
        }
        let index = AXES.iter().position(|(_, key)| *key == parameter)?;
        Some(self.screen_point(self.tip_offset(index)))
    }

    pub(crate) fn positions(&self) -> Value {
        let [x, y, z] = std::array::from_fn(|i| self.screen_point(self.tip_offset(i)));
        let mut points = json!({"center":self.screen, "x":x, "y":y, "z":z});
        for arrow in self.axis_arrows().filter(|a| a.half_axis != self.displayed[a.index]) {
            let key = ["x_opposite", "y_opposite", "z_opposite"][arrow.index];
            let tip = self.screen_point(arrow.tip());
            let base = self.screen_point(arrow.direction * AXIS_STEM_START);
            points[key] = json!(tip);
            points[format!("{key}_bounds")] =
                json!([base[0].min(tip[0]) - 16., base[1].min(tip[1]) - 16., base[0].max(tip[0]) + 16., base[1].max(tip[1]) + 16.]);
        }
        for (plane, key) in PLANES {
            let Some(corners) = self.pad_corners(plane) else { continue };
            let Some(anchor) = self.projected_offset((corners[0] + corners[2]) * 0.5) else { continue };
            let [x, y] = self.screen_point(anchor);
            let mut bounds = [x, y, x, y];
            for p in corners.into_iter().filter_map(|p| self.projected_offset(p)) {
                let [x, y] = self.screen_point(p);
                bounds = [bounds[0].min(x), bounds[1].min(y), bounds[2].max(x), bounds[3].max(y)];
            }
            points[key] = json!([x, y]);
            points[format!("{key}_bounds")] = json!(bounds);
        }
        for (i, key) in ROTATIONS.into_iter().enumerate() {
            let Some(arc) = self.visible_arc(i) else { continue };
            let Some(anchor) = self.projected_offset(arc.offset(0.)).map(|p| self.screen_point(p)) else { continue };
            let mut bounds = [anchor[0], anchor[1], anchor[0], anchor[1]];
            for offset in arc.points().into_iter().filter_map(|p| self.projected_offset(p)) {
                let [x, y] = self.screen_point(offset);
                bounds = [
                    bounds[0].min(x - ARC_PICK_RADIUS),
                    bounds[1].min(y - ARC_PICK_RADIUS),
                    bounds[2].max(x + ARC_PICK_RADIUS),
                    bounds[3].max(y + ARC_PICK_RADIUS),
                ];
            }
            points[key] = json!(anchor);
            points[format!("{key}_positive")] = json!(self.projected_offset(arc.offset(ARC_HALF_ANGLE)).map(|p| self.screen_point(p)));
            points[format!("{key}_bounds")] = json!(bounds);
        }
        points
    }

    pub(crate) fn hit(&self, local: [f64; 2]) -> Option<MoveGrip> {
        let relative = self.right * (local[0] - self.screen[0]) - self.up * (local[1] - self.screen[1]);
        if relative.len() <= CENTER_RADIUS {
            return Some(MoveGrip::Free);
        }
        // Barely visible ends still fade on screen while one-finger orbit
        // keeps ownership of the surrounding canvas.
        let arrows = self.axis_arrows().filter(|a| a.opacity >= MIN_PICK_ALPHA);
        let nearest = arrows.clone().min_by(|a, b| relative.dist(a.tip()).total_cmp(&relative.dist(b.tip())))?;
        if relative.dist(nearest.tip()) < 6. {
            // When two axes project to the very same tip, either wing of its
            // chevron remains a target. Leave the drawn arrows on their bearings.
            let mut selected = nearest;
            if let Some(other) = arrows.clone().find(|a| a.index != nearest.index && a.tip().dist(nearest.tip()) < 1e-5) {
                let direction = nearest.direction;
                let lateral = relative.dot(self.up) * direction.dot(self.right) - relative.dot(self.right) * direction.dot(self.up);
                if (lateral > 0.) == (other.index > nearest.index) {
                    selected = other;
                }
            }
            return Some(selected.grip());
        }
        let axes = arrows.filter_map(|arrow| {
            let distance = relative.dist_to_segment(arrow.direction * AXIS_STEM_START, arrow.tip());
            (distance <= 16.).then_some((arrow.grip(), distance))
        });
        let rotations = AXES.into_iter().zip(ROTATIONS).enumerate().filter_map(|(i, ((normal, _), key))| {
            if self.plane_alpha(normal) < MIN_PICK_ALPHA {
                return None;
            }
            let points = self.visible_arc(i)?.points().map(|p| self.projected_offset(p));
            let distance = points.windows(2).filter_map(|p| Some(relative.dist_to_segment(p[0]?, p[1]?))).fold(f64::INFINITY, f64::min);
            (distance <= ARC_PICK_RADIUS).then_some((MoveGrip::Rotate(normal, key), (distance - 0.25).max(0.)))
        });
        let arrow = rotations.chain(axes).min_by(|a, b| a.1.total_cmp(&b.1));
        // The arrow strokes are drawn above the pads. Only the stroke itself
        // takes priority inside a pad, not its surrounding touch tolerance.
        if let Some((grip, distance)) = arrow
            && distance <= 1.75
        {
            return Some(grip);
        }
        let (eye, ray) = self.camera.ray(local[0], local[1], self.size[0], self.size[1]);
        let origin = (eye - self.center) / self.world_per_point;
        for (plane, _) in PLANES.into_iter().rev() {
            if self.plane_alpha(plane.normal()) < MIN_PICK_ALPHA {
                continue;
            }
            let Some(corners) = self.pad_corners(plane) else { continue };
            let Some(p) = plane.intersect_ray(origin, ray) else { continue };
            let within = |edge: Vec3| {
                let t = (p - corners[0]).dot(edge);
                t >= 0. && t <= edge.dot(edge)
            };
            if within(corners[1] - corners[0]) && within(corners[3] - corners[0]) {
                return Some(MoveGrip::Plane(plane));
            }
        }
        arrow.map(|(grip, _)| grip)
    }

    pub(crate) fn draw(&self, scene: &mut Scene, scale: f64) {
        let world = |offset| self.center + offset * self.world_per_point;
        let ring = |offset, radius| {
            (0..=24)
                .map(|i| {
                    let angle = f64::from(i) * std::f64::consts::TAU / 24.;
                    world(offset + (self.right * angle.cos() + self.up * angle.sin()) * radius)
                })
                .collect()
        };
        // Paint all parts of each arrow's casing before its foreground so no
        // dark seam divides the head and shaft.
        let stroke = |scene: &mut Scene, paths: &[Vec<Vec3>], color: Rgb, width: f64, alpha: f32| {
            for (color, width) in [(Palette::DEFAULT.edge, width + 1.5), (color, width)] {
                for points in paths {
                    scene.lines.push(SceneLine { points: points.clone(), color, alpha, width: width * scale, on_top: true, motion_slot: 0 });
                }
            }
        };
        let arrowhead = |tip: Vec3, direction: Vec3, length: f64, width: f64| {
            let side = self.right * direction.dot(self.up) - self.up * direction.dot(self.right);
            let base = tip - direction * length;
            vec![world(base + side * width), world(tip), world(base - side * width)]
        };
        let foreground = Palette::DEFAULT.background.0;
        for (plane, _) in PLANES {
            let Some([a, b, c, d]) = self.pad_corners(plane) else { continue };
            let border = [a, b, c, d, a].map(world).to_vec();
            // The renderer draws overlay strokes on top of the selected solid.
            // Adjacent opaque strokes fill the projected square at the same depth.
            let rows = (0..=16)
                .flat_map(|i| {
                    let offset = (d - a) * (f64::from(i) / 16.);
                    let ends = if i % 2 == 0 { [a, b] } else { [b, a] };
                    ends.map(|p| world(p + offset))
                })
                .collect();
            stroke(scene, &[border, rows], foreground, 1.75, self.plane_alpha(plane.normal()));
        }
        for arrow in self.axis_arrows() {
            let tip = arrow.tip();
            let line = vec![world(arrow.direction * AXIS_STEM_START), world(tip)];
            stroke(scene, &[line, arrowhead(tip, arrow.direction, 9., 5.)], foreground, 3.5, arrow.opacity);
        }
        for (i, (axis, _)) in AXES.into_iter().enumerate() {
            let Some(arc) = self.visible_arc(i) else { continue };
            let line = arc.points().map(world).to_vec();
            let reverse = arc.arrowhead(-ARC_HALF_ANGLE).map(world).to_vec();
            let forward = arc.arrowhead(ARC_HALF_ANGLE).map(world).to_vec();
            stroke(scene, &[line, reverse, forward], foreground, 2.5, self.plane_alpha(axis));
        }
        stroke(scene, &[ring(Vec3::ZERO, 8.)], foreground, 2.5, 1.);
    }
}
