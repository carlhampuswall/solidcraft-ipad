//! Screen-sized translation and rotation grips at the moving body's world-space center.
use serde_json::{Value, json};
use solidcore_record::Vec3;
use solidcraft_engine::{geom::prelude::*, view::Palette};
use solidcraft_render::{Camera, Mat4, Rgb, Scene, SceneLine};

use crate::{Viewport, modelling::ModelHandle, picking::project};

const AXES: [(Vec3, &str); 3] = [(Vec3::X, "translate_x"), (Vec3::Y, "translate_y"), (Vec3::Z, "translate_z")];
const ROTATIONS: [&str; 3] = ["rotate_x", "rotate_y", "rotate_z"];
const LENGTH: f64 = 58.;
const CENTER_RADIUS: f64 = 12.;
const ARC_HALF_ANGLE: f64 = std::f64::consts::PI / 9.;
const ARC_PICK_RADIUS: f64 = 15.;
const EDGE_ON_INCIDENCE: f64 = 0.18;

/// Orthonormal basis of the world-space circle perpendicular to its rotation axis.
#[derive(Clone, Copy)]
struct RotationArc {
    radial: Vec3,
    tangent: Vec3,
    radius: f64,
    start_angle: f64,
}

impl RotationArc {
    fn offset(&self, angle: f64) -> Vec3 {
        (self.radial * angle.cos() + self.tangent * angle.sin()) * self.radius
    }

    fn landmarks(&self) -> [Vec3; 3] {
        [self.offset(self.start_angle), self.offset(0.), self.offset(ARC_HALF_ANGLE)]
    }

    fn points(&self) -> [Vec3; 13] {
        std::array::from_fn(|i| {
            let angle = if i <= 8 { self.start_angle * (1. - i as f64 / 8.) } else { ARC_HALF_ANGLE * (i as f64 - 8.) / 4. };
            self.offset(angle)
        })
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum MoveGrip {
    Free,
    Axis(Vec3, &'static str),
    Rotate(Vec3, &'static str),
}

pub(crate) struct MoveHandles {
    center: Vec3,
    screen: [f64; 2],
    right: Vec3,
    up: Vec3,
    world_per_point: f64,
    directions: [Vec3; 3],
    camera: Camera,
    vp: Mat4,
    size: [f64; 2],
    arcs: [Option<RotationArc>; 3],
}

impl ModelHandle {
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
        let mut displayed_axes = AXES.map(|(axis, _)| axis);
        for (i, (axis, _)) in AXES.into_iter().enumerate() {
            // End-on axes use a separate ring; dragging it upward increases depth.
            if axis.cross(back).len() < 0.1 {
                continue;
            }
            let projected = project(vp, center + axis * world_per_point, pixels)
                .and_then(|p| (right * (p[0] - pixel[0]) - up * (p[1] - pixel[1])).normalized())
                .or_else(|| (axis - back * axis.dot(back)).normalized())?;
            // In an edge-on view two positive axes can coincide. Show the
            // second arrow on the negative side of its axis so both are usable.
            let overlaps = directions[..i].iter().any(|previous| projected.dot(*previous) > 0.94);
            if overlaps {
                displayed_axes[i] = -axis;
            }
            directions[i] = if overlaps { -projected } else { projected };
        }
        let mut handles = MoveHandles {
            center,
            screen,
            right,
            up,
            world_per_point,
            directions,
            camera: self.camera,
            vp,
            size: [self.metrics.width_points, self.metrics.height_points],
            arcs: [None; 3],
        };
        for i in 0..3 {
            handles.arcs[i] = handles.choose_arc(i, displayed_axes);
        }
        Some(handles)
    }
}

impl MoveHandles {
    /// Place an end-on axis in the empty quadrant opposite the two visible arrows.
    fn tip_offset(&self, direction: Vec3) -> Vec3 {
        if direction == Vec3::ZERO {
            let [x, y, z] = self.directions;
            -(x + y + z).normalized().unwrap_or(self.up) * 36.
        } else {
            direction * LENGTH
        }
    }

    fn screen_point(&self, offset: Vec3) -> [f64; 2] {
        [self.screen[0] + offset.dot(self.right), self.screen[1] - offset.dot(self.up)]
    }

    /// Project the actual 3D ring into the same point-sized camera plane as the translation arrows.
    fn projected_offset(&self, offset: Vec3) -> Option<Vec3> {
        let [x, y] = project(self.vp, self.center + offset * self.world_per_point, self.size)?;
        Some(self.right * (x - self.screen[0]) - self.up * (y - self.screen[1]))
    }

    /// Keep the arc in the quadrant spanned by the other two displayed translation
    /// arrows. In an edge-on view the orbit projects onto a shaft, so extend it
    /// past the shaft tip to leave a separate touch target.
    fn choose_arc(&self, index: usize, displayed_axes: [Vec3; 3]) -> Option<RotationArc> {
        let axis = AXES[index].0;
        let u = displayed_axes[(index + 1) % 3];
        let v = displayed_axes[(index + 2) % 3];
        let winding = axis.dot(u.cross(v));
        let (_, ray) = self.camera.ray(self.screen[0], self.screen[1], self.size[0], self.size[1]);
        let incidence = ray.dot(axis).abs();
        let edge_on = incidence < EDGE_ON_INCIDENCE;
        let start_angle = if edge_on { -ARC_HALF_ANGLE } else { -2. * ARC_HALF_ANGLE };
        let neighboring_overlap = self.directions[(index + 1) % 3].dot(self.directions[(index + 2) % 3]).abs();
        let radius = LENGTH * (1. + (1. + 1.5 * neighboring_overlap) * (1. - incidence / 0.35).clamp(0., 1.));
        let existing = self.arcs.map(|arc| {
            let arc = arc?;
            let [a, b, c] = arc.landmarks().map(|p| self.projected_offset(p));
            Some([a?, b?, c?])
        });
        let clearance = |p: Vec3| {
            let mut clearance = p.len() - CENTER_RADIUS;
            for direction in self.directions {
                let end = self.tip_offset(direction);
                let d = if direction == Vec3::ZERO { p.dist(end) } else { p.dist_to_segment(direction * CENTER_RADIUS, end) };
                clearance = clearance.min(d);
            }
            for &[a, b, c] in existing.iter().flatten() {
                clearance = clearance.min(p.dist_to_segment(a, b)).min(p.dist_to_segment(b, c));
            }
            clearance
        };
        let mut best = None;
        let mut best_score = f64::NEG_INFINITY;
        // From some views the third translation shaft projects straight across this
        // quadrant. Try a shorter arc farther out only if the first placement overlaps.
        for (radius, start_angle) in [(radius, start_angle), (radius + LENGTH * 0.55, -ARC_HALF_ANGLE)] {
            let first = if winding > 0. { -start_angle } else { ARC_HALF_ANGLE };
            let slack = std::f64::consts::FRAC_PI_2 - (ARC_HALF_ANGLE - start_angle);
            let mut best_gap = 0.;
            for fraction in [0.5, 0.25, 0.75, 0., 1.] {
                let (s, c) = (first + slack * fraction).sin_cos();
                let radial = u * c + v * s;
                let arc = RotationArc { radial, tangent: axis.cross(radial), radius, start_angle };
                let offsets = arc.landmarks();
                let [Some(tail), Some(mid), Some(tip)] = offsets.map(|p| self.projected_offset(p)) else { continue };
                if edge_on {
                    // An edge-on arc crossing the silhouette would double back on itself.
                    let sides = offsets.into_iter().zip([tail, mid, tip]).map(|(p, screen)| {
                        let [x, y] = self.screen_point(screen);
                        let (_, ray) = self.camera.ray(x, y, self.size[0], self.size[1]);
                        p.dot(ray)
                    });
                    let margin = radius * 0.03;
                    if !sides.clone().all(|v| v > margin) && !sides.clone().all(|v| v < -margin) {
                        continue;
                    }
                }
                let at_grip = clearance(mid);
                let gap = arc.points().into_iter().filter_map(|p| self.projected_offset(p)).map(clearance).fold(f64::INFINITY, f64::min);
                let score = at_grip.min(25.) + 2. * gap.min(12.) + mid.dist(tip).min(mid.dist(tail)).min(18.);
                if score > best_score + 1e-6 {
                    best = Some(arc);
                    best_score = score;
                    best_gap = gap;
                }
            }
            if edge_on || best_gap >= 8. {
                break;
            }
        }
        best
    }

    /// Map a contact back into the physical rotation plane. Viewed nearly edge-on,
    /// intersect the side of the coaxial cylinder carrying the arrow instead of dividing by
    /// a near-zero ray/plane incidence.
    fn rotation_radius(&self, axis: Vec3, cylinder: Option<(f64, f64)>, p: [f64; 2]) -> Option<Vec3> {
        let (eye, ray) = self.camera.ray(p[0], p[1], self.size[0], self.size[1]);
        let origin = (eye - self.center) / self.world_per_point;
        if let Some((radius, side)) = cylinder {
            let perpendicular = |v: Vec3| v - axis * v.dot(axis);
            let dir = perpendicular(ray).normalized()?;
            let o = perpendicular(origin);
            let closest = o - dir * o.dot(dir);
            let depth = (radius * radius - closest.dot(closest)).max(0.).sqrt();
            (closest + dir * (depth * side)).normalized()
        } else {
            let incidence = ray.dot(axis);
            if incidence.abs() < 1e-6 {
                return None;
            }
            let radius = origin - ray * (origin.dot(axis) / incidence);
            (radius.len() >= CENTER_RADIUS).then_some(radius)
        }
    }

    pub(crate) fn rotation_delta(&self, key: &str, from: [f64; 2], to: [f64; 2]) -> Option<f64> {
        let index = ROTATIONS.iter().position(|k| *k == key)?;
        let axis = AXES[index].0;
        let (_, ray) = self.camera.ray(self.screen[0], self.screen[1], self.size[0], self.size[1]);
        let arc = self.arcs[index]?;
        let cylinder = if ray.dot(axis).abs() < EDGE_ON_INCIDENCE {
            let anchor = self.screen_point(self.projected_offset(arc.offset(0.))?);
            let (_, anchor_ray) = self.camera.ray(anchor[0], anchor[1], self.size[0], self.size[1]);
            Some((arc.radius, arc.radial.dot(anchor_ray).signum()))
        } else {
            None
        };
        let a = self.rotation_radius(axis, cylinder, from)?;
        let b = self.rotation_radius(axis, cylinder, to)?;
        if cylinder.is_none() && Vec3::ZERO.dist_to_segment(a, b) < CENTER_RADIUS {
            return None;
        }
        let angle = a.cross(b).dot(axis).atan2(a.dot(b)).to_degrees();
        angle.is_finite().then_some(angle)
    }

    pub(crate) fn tip_for(&self, parameter: &str) -> Option<[f64; 2]> {
        if let Some(index) = ROTATIONS.iter().position(|key| *key == parameter) {
            return Some(self.screen_point(self.projected_offset(self.arcs[index]?.offset(0.))?));
        }
        let index = AXES.iter().position(|(_, key)| *key == parameter)?;
        Some(self.screen_point(self.tip_offset(self.directions[index])))
    }

    pub(crate) fn positions(&self) -> Value {
        let [x, y, z] = self.directions.map(|direction| self.screen_point(self.tip_offset(direction)));
        let mut points = json!({"center":self.screen, "x":x, "y":y, "z":z});
        for (key, arc) in ROTATIONS.into_iter().zip(self.arcs) {
            let Some(arc) = arc else { continue };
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
        let axes = AXES.into_iter().zip(self.directions).filter_map(|((normal, parameter), direction)| {
            let tip = self.tip_offset(direction);
            let distance = if direction == Vec3::ZERO { relative.dist(tip) } else { relative.dist_to_segment(direction * 18., tip) };
            (distance <= 16.).then_some((MoveGrip::Axis(normal, parameter), distance))
        });
        let rotations = AXES.into_iter().zip(ROTATIONS).zip(self.arcs).filter_map(|(((normal, _), key), arc)| {
            let points = arc?.points().map(|p| self.projected_offset(p));
            let distance = points.windows(2).filter_map(|p| Some(relative.dist_to_segment(p[0]?, p[1]?))).fold(f64::INFINITY, f64::min);
            (distance <= ARC_PICK_RADIUS).then_some((MoveGrip::Rotate(normal, key), distance))
        });
        axes.chain(rotations).min_by(|a, b| a.1.total_cmp(&b.1)).map(|(grip, _)| grip)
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
        // Paint both parts of each arrow's casing before its foreground so no
        // dark seam divides the head and shaft. Translation arrows pass in front.
        let stroke = |scene: &mut Scene, paths: &[Vec<Vec3>], color: Rgb, width: f64| {
            for (color, width) in [(Palette::DEFAULT.edge, width + 1.5), (color, width)] {
                for points in paths {
                    scene.lines.push(SceneLine { points: points.clone(), color, alpha: 1., width: width * scale, on_top: true });
                }
            }
        };
        let arrowhead = |tip: Vec3, direction: Vec3, length: f64, width: f64| {
            let side = self.right * direction.dot(self.up) - self.up * direction.dot(self.right);
            let base = tip - direction * length;
            vec![world(base + side * width), world(tip), world(base - side * width)]
        };
        let foreground = Palette::DEFAULT.background.0;
        for arc in self.arcs.into_iter().flatten() {
            let Some(tip) = self.projected_offset(arc.offset(ARC_HALF_ANGLE)) else { continue };
            let Some(prev) = self.projected_offset(arc.offset(ARC_HALF_ANGLE - 0.01)) else { continue };
            let Some(direction) = (tip - prev).normalized() else { continue };
            let line = arc.points().into_iter().map(world).collect();
            stroke(scene, &[line, arrowhead(tip, direction, 7.5, 4.)], foreground, 2.5);
        }
        for direction in self.directions {
            let tip = self.tip_offset(direction);
            if direction == Vec3::ZERO {
                stroke(scene, &[ring(tip, 7.)], foreground, 2.5);
            } else {
                let line = vec![world(direction * CENTER_RADIUS), world(tip)];
                stroke(scene, &[line, arrowhead(tip, direction, 10., 5.)], foreground, 3.);
            }
        }
        stroke(scene, &[ring(Vec3::ZERO, 8.)], foreground, 2.5);
    }
}
