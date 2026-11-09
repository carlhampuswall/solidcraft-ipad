//! Screen-sized translation arrows at the moving body's world-space center.
use serde_json::{Value, json};
use solidcore_record::Vec3;
use solidcraft_engine::{geom::prelude::*, view::Palette};
use solidcraft_render::{Scene, SceneLine};

use crate::{Viewport, modelling::ModelHandle, picking::project};

const AXES: [(Vec3, &str); 3] = [(Vec3::X, "translate_x"), (Vec3::Y, "translate_y"), (Vec3::Z, "translate_z")];
const LENGTH: f64 = 58.;

pub(crate) struct MoveHandles {
    center: Vec3,
    screen: [f64; 2],
    right: Vec3,
    up: Vec3,
    world_per_point: f64,
    directions: [Vec3; 3],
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
            // A depth axis has a central grip; dragging it upward increases its offset.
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
    pub(crate) fn positions(&self) -> Value {
        let tip = |direction: Vec3| [self.screen[0] + direction.dot(self.right) * LENGTH, self.screen[1] - direction.dot(self.up) * LENGTH];
        let [x, y, z] = self.directions.map(tip);
        json!({"center":self.screen, "x":x, "y":y, "z":z})
    }

    /// Take the nearest visible shaft, head or central depth grip. Leave space
    /// between the shafts at the shared center to avoid arbitrary axis picks.
    pub(crate) fn hit(&self, local: [f64; 2], handle: &ModelHandle) -> Option<ModelHandle> {
        let relative = self.right * (local[0] - self.screen[0]) - self.up * (local[1] - self.screen[1]);
        let ((normal, parameter), _) = AXES
            .into_iter()
            .zip(self.directions)
            .filter_map(|(axis, direction)| {
                let distance = if direction == Vec3::ZERO { relative.len() } else { relative.dist_to_segment(direction * 17., direction * LENGTH) };
                (distance <= 16.).then_some((axis, distance))
            })
            .min_by(|a, b| a.1.total_cmp(&b.1))?;
        Some(ModelHandle { normal, parameter: parameter.into(), distance: handle.translation?.dot(normal), ..handle.clone() })
    }

    pub(crate) fn draw(&self, scene: &mut Scene, scale: f64) {
        for (direction, color) in self.directions.into_iter().zip(Palette::DEFAULT.axes) {
            let line = |points| SceneLine { points, color, alpha: 1., width: 3.5 * scale, on_top: true };
            let world = |offset| self.center + offset * self.world_per_point;
            if direction == Vec3::ZERO {
                let ring = (0..=24)
                    .map(|i| {
                        let angle = f64::from(i) * std::f64::consts::TAU / 24.;
                        world((self.right * angle.cos() + self.up * angle.sin()) * 7.)
                    })
                    .collect();
                scene.lines.push(line(ring));
            } else {
                let side = self.right * direction.dot(self.up) - self.up * direction.dot(self.right);
                let tip = world(direction * LENGTH);
                let base = direction * (LENGTH - 12.);
                scene.lines.push(line(vec![world(direction * 9.), tip]));
                scene.lines.push(line(vec![world(base + side * 6.), tip, world(base - side * 6.)]));
            }
        }
    }
}
