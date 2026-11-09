//! Screen-sized translation and rotation grips at the moving body's world-space center.
use serde_json::{Value, json};
use solidcore_record::Vec3;
use solidcraft_engine::{geom::prelude::*, view::Palette};
use solidcraft_render::{Scene, SceneLine};

use crate::{Viewport, modelling::ModelHandle, picking::project};

const AXES: [(Vec3, &str); 3] = [(Vec3::X, "translate_x"), (Vec3::Y, "translate_y"), (Vec3::Z, "translate_z")];
const ROTATIONS: [&str; 3] = ["rotate_x", "rotate_y", "rotate_z"];
const LENGTH: f64 = 58.;
const CENTER_RADIUS: f64 = 12.;
const ARC_RADIUS: f64 = 82.;
const ARC_HALF_ANGLE: f64 = std::f64::consts::PI / 9.;
const ARC_PICK_RADIUS: f64 = 15.;

/// Unit vectors in the camera plane. The tangent points toward a positive rotation.
struct RotationArc {
    radial: Vec3,
    tangent: Vec3,
}

impl RotationArc {
    fn offset(&self, angle: f64) -> Vec3 {
        (self.radial * angle.cos() + self.tangent * angle.sin()) * ARC_RADIUS
    }

    fn points(&self) -> [Vec3; 9] {
        std::array::from_fn(|i| self.offset((i as f64 / 4. - 1.) * ARC_HALF_ANGLE))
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
            directions[i] = if overlaps { -projected } else { projected };
        }
        Some(MoveHandles { center, screen, right, up, world_per_point, directions })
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

    fn rotation_sense(&self, axis: Vec3) -> f64 {
        if axis.dot(self.right.cross(self.up)) < -1e-6 { -1. } else { 1. }
    }

    /// Keep each arc near its matching axis, with distinct touch targets even when
    /// two projected axes coincide. Fit three equally spaced sectors to the three
    /// arrow bearings, preserving their order around the center.
    fn rotation_arcs(&self) -> [RotationArc; 3] {
        let bearings = self.directions.map(|dir| {
            let tip = self.tip_offset(dir);
            tip.dot(self.up).atan2(tip.dot(self.right))
        });
        let [x, y, z] = bearings;
        let winding = (y - x).sin() + (z - y).sin() + (x - z).sin();
        let step = (std::f64::consts::TAU / 3.).copysign(winding);
        let aligned = [x, y - step, z + step];
        let first = aligned.map(f64::sin).iter().sum::<f64>().atan2(aligned.map(f64::cos).iter().sum());
        std::array::from_fn(|i| {
            let (s, c) = (first + step * i as f64).sin_cos();
            RotationArc { radial: self.right * c + self.up * s, tangent: (self.up * c - self.right * s) * self.rotation_sense(AXES[i].0) }
        })
    }

    /// Increment about the visible pivot in the direction indicated by the arrowhead.
    /// A stroke through the pivot has no defined winding.
    pub(crate) fn rotation_delta(&self, key: &str, from: [f64; 2], to: [f64; 2]) -> Option<f64> {
        let index = ROTATIONS.iter().position(|k| *k == key)?;
        let offset = |p: [f64; 2]| self.right * (p[0] - self.screen[0]) - self.up * (p[1] - self.screen[1]);
        let a = offset(from);
        let b = offset(to);
        if Vec3::ZERO.dist_to_segment(a, b) < CENTER_RADIUS {
            return None;
        }
        let angle = a.cross(b).dot(self.right.cross(self.up)).atan2(a.dot(b)).to_degrees() * self.rotation_sense(AXES[index].0);
        angle.is_finite().then_some(angle)
    }

    pub(crate) fn tip_for(&self, parameter: &str) -> Option<[f64; 2]> {
        if let Some(index) = ROTATIONS.iter().position(|key| *key == parameter) {
            return Some(self.screen_point(self.rotation_arcs()[index].offset(0.)));
        }
        let index = AXES.iter().position(|(_, key)| *key == parameter)?;
        Some(self.screen_point(self.tip_offset(self.directions[index])))
    }

    pub(crate) fn positions(&self) -> Value {
        let [x, y, z] = self.directions.map(|direction| self.screen_point(self.tip_offset(direction)));
        let mut points = json!({"center":self.screen, "x":x, "y":y, "z":z});
        for (key, arc) in ROTATIONS.into_iter().zip(self.rotation_arcs()) {
            let anchor = self.screen_point(arc.offset(0.));
            let mut bounds = [anchor[0], anchor[1], anchor[0], anchor[1]];
            for offset in arc.points() {
                let [x, y] = self.screen_point(offset);
                bounds = [
                    bounds[0].min(x - ARC_PICK_RADIUS),
                    bounds[1].min(y - ARC_PICK_RADIUS),
                    bounds[2].max(x + ARC_PICK_RADIUS),
                    bounds[3].max(y + ARC_PICK_RADIUS),
                ];
            }
            points[key] = json!(anchor);
            points[format!("{key}_positive")] = json!(self.screen_point(arc.offset(ARC_HALF_ANGLE)));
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
        let rotations = AXES.into_iter().zip(ROTATIONS).zip(self.rotation_arcs()).filter_map(|(((normal, _), key), arc)| {
            let distance = arc.points().windows(2).map(|p| relative.dist_to_segment(p[0], p[1])).fold(f64::INFINITY, f64::min);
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
        for (direction, color) in self.directions.into_iter().zip(Palette::DEFAULT.axes) {
            let line = |points| SceneLine { points, color, alpha: 1., width: 3.5 * scale, on_top: true };
            if direction == Vec3::ZERO {
                scene.lines.push(line(ring(self.tip_offset(direction), 7.)));
            } else {
                let side = self.right * direction.dot(self.up) - self.up * direction.dot(self.right);
                let tip = world(direction * LENGTH);
                let base = direction * (LENGTH - 12.);
                scene.lines.push(line(vec![world(direction * CENTER_RADIUS), tip]));
                scene.lines.push(line(vec![world(base + side * 6.), tip, world(base - side * 6.)]));
            }
        }
        for (arc, color) in self.rotation_arcs().into_iter().zip(Palette::DEFAULT.axes) {
            let line = |points| SceneLine { points, color, alpha: 1., width: 3.5 * scale, on_top: true };
            scene.lines.push(line(arc.points().into_iter().map(world).collect()));
            let tip = arc.offset(ARC_HALF_ANGLE);
            let radial = tip / ARC_RADIUS;
            let tangent = arc.tangent * ARC_HALF_ANGLE.cos() - arc.radial * ARC_HALF_ANGLE.sin();
            let base = tip - tangent * 8.;
            scene.lines.push(line(vec![world(base + radial * 5.), world(tip), world(base - radial * 5.)]));
        }
        scene.lines.push(SceneLine { points: ring(Vec3::ZERO, 8.), color: Palette::DEFAULT.edge, alpha: 1., width: 5. * scale, on_top: true });
        scene.lines.push(SceneLine { points: ring(Vec3::ZERO, 8.), color: Palette::DEFAULT.body, alpha: 1., width: 2. * scale, on_top: true });
    }
}
