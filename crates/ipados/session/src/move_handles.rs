//! Screen-sized translation arrows at the moving body's world-space center.
use serde_json::{Value, json};
use solidcore_record::Vec3;
use solidcraft_engine::{geom::prelude::*, view::Palette};
use solidcraft_render::{Scene, SceneLine};

use crate::{Viewport, modelling::ModelHandle, picking::project};

const AXES: [(Vec3, &str); 3] = [(Vec3::X, "translate_x"), (Vec3::Y, "translate_y"), (Vec3::Z, "translate_z")];
const LENGTH: f64 = 58.;
const CENTER_RADIUS: f64 = 12.;

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum MoveGrip {
    Free,
    Axis(Vec3, &'static str),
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

    fn projected_tip(&self, direction: Vec3) -> [f64; 2] {
        let offset = self.tip_offset(direction);
        [self.screen[0] + offset.dot(self.right), self.screen[1] - offset.dot(self.up)]
    }

    pub(crate) fn tip_for(&self, parameter: &str) -> Option<[f64; 2]> {
        let index = AXES.iter().position(|(_, key)| *key == parameter)?;
        Some(self.projected_tip(self.directions[index]))
    }

    pub(crate) fn positions(&self) -> Value {
        let [x, y, z] = self.directions.map(|direction| self.projected_tip(direction));
        json!({"center":self.screen, "x":x, "y":y, "z":z})
    }

    pub(crate) fn hit(&self, local: [f64; 2]) -> Option<MoveGrip> {
        let relative = self.right * (local[0] - self.screen[0]) - self.up * (local[1] - self.screen[1]);
        if relative.len() <= CENTER_RADIUS {
            return Some(MoveGrip::Free);
        }
        AXES.into_iter()
            .zip(self.directions)
            .filter_map(|((normal, parameter), direction)| {
                let tip = self.tip_offset(direction);
                let distance = if direction == Vec3::ZERO { relative.dist(tip) } else { relative.dist_to_segment(direction * 18., tip) };
                (distance <= 16.).then_some((MoveGrip::Axis(normal, parameter), distance))
            })
            .min_by(|a, b| a.1.total_cmp(&b.1))
            .map(|(grip, _)| grip)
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
        scene.lines.push(SceneLine { points: ring(Vec3::ZERO, 8.), color: Palette::DEFAULT.edge, alpha: 1., width: 5. * scale, on_top: true });
        scene.lines.push(SceneLine { points: ring(Vec3::ZERO, 8.), color: Palette::DEFAULT.body, alpha: 1., width: 2. * scale, on_top: true });
    }
}
