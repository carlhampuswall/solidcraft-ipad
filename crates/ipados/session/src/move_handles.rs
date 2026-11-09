//! Screen-sized translation and rotation grips at the moving body's world-space center.
use serde_json::{Value, json};
use solidcore_record::{Plane, Vec3};
use solidcraft_engine::{geom::prelude::*, view::Palette};
use solidcraft_render::{Camera, Mat4, Rgb, Scene, SceneLine};

use crate::{Viewport, modelling::ModelHandle, picking::project};

const AXES: [(Vec3, &str); 3] = [(Vec3::X, "translate_x"), (Vec3::Y, "translate_y"), (Vec3::Z, "translate_z")];
const ROTATIONS: [&str; 3] = ["rotate_x", "rotate_y", "rotate_z"];
const PLANES: [(Plane, &str); 3] = [(Plane::XY, "plane_xy"), (Plane::YZ, "plane_yz"), (Plane::XZ, "plane_zx")];
const LENGTH: f64 = 58.;
const AXIS_STEM_START: f64 = 33.;
const CENTER_RADIUS: f64 = 12.;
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
    /// Fixed bearings in the positive quadrant between the two translation axes.
    /// Only the camera projects these points; orbiting never picks a new sector.
    fn for_axis(i: usize) -> Self {
        let axis = AXES[i].0;
        let (s, c) = 50_f64.to_radians().sin_cos();
        let radial = AXES[(i + 1) % 3].0 * c + AXES[(i + 2) % 3].0 * s;
        Self { radial, tangent: axis.cross(radial) }
    }

    fn offset(&self, angle: f64) -> Vec3 {
        (self.radial * angle.cos() + self.tangent * angle.sin()) * ARC_RADIUS
    }

    fn points(&self) -> [Vec3; 13] {
        std::array::from_fn(|i| self.offset((i as f64 / 4. - 2.) * ARC_HALF_ANGLE))
    }

    /// How far a cylinder intersection falls outside the displayed arc.
    fn angular_miss(&self, radius: Vec3) -> f64 {
        let angle = radius.dot(self.tangent).atan2(radius.dot(self.radial));
        (angle - angle.clamp(-2. * ARC_HALF_ANGLE, ARC_HALF_ANGLE)).abs()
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
            directions[i] = project(vp, center + axis * world_per_point, pixels)
                .and_then(|p| (right * (p[0] - pixel[0]) - up * (p[1] - pixel[1])).normalized())
                .or_else(|| (axis - back * axis.dot(back)).normalized())?;
        }
        Some(MoveHandles {
            center,
            screen,
            right,
            up,
            world_per_point,
            directions,
            camera: self.camera,
            vp,
            size: [self.metrics.width_points, self.metrics.height_points],
        })
    }
}

impl MoveHandles {
    /// Place an end-on axis in the empty quadrant opposite the two visible arrows.
    fn tip_offset(&self, index: usize) -> Vec3 {
        let direction = self.directions[index];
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

    /// Pad bounds use the positive world axes. The XZ sketch frame points down
    /// in its local Y direction, though its Move pad belongs above the X axis.
    fn pad_corners(&self, plane: Plane) -> Option<[Vec3; 4]> {
        let u = plane.x;
        let v = if plane == Plane::XZ { -plane.y } else { plane.y };
        let center = (u + v) * ((PAD_INNER + PAD_OUTER) * 0.5);
        let [x, y] = self.screen_point(self.projected_offset(center)?);
        let (_, ray) = self.camera.ray(x, y, self.size[0], self.size[1]);
        (ray.dot(plane.normal()).abs() >= EDGE_ON_INCIDENCE).then(|| {
            let start = (u + v) * PAD_INNER;
            let side = PAD_OUTER - PAD_INNER;
            [start, start + u * side, start + (u + v) * side, start + v * side]
        })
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
        let arc = RotationArc::for_axis(index);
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
        let (_, ray) = self.camera.ray(self.screen[0], self.screen[1], self.size[0], self.size[1]);
        let edge_on = ray.dot(axis).abs() < EDGE_ON_INCIDENCE;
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
            return Some(self.screen_point(self.projected_offset(RotationArc::for_axis(index).offset(0.))?));
        }
        let index = AXES.iter().position(|(_, key)| *key == parameter)?;
        Some(self.screen_point(self.tip_offset(index)))
    }

    pub(crate) fn positions(&self) -> Value {
        let [x, y, z] = std::array::from_fn(|i| self.screen_point(self.tip_offset(i)));
        let mut points = json!({"center":self.screen, "x":x, "y":y, "z":z});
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
            let arc = RotationArc::for_axis(i);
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
        let tips: [Vec3; 3] = std::array::from_fn(|i| self.tip_offset(i));
        let nearest = (0..tips.len()).min_by(|&a, &b| relative.dist(tips[a]).total_cmp(&relative.dist(tips[b])))?;
        if relative.dist(tips[nearest]) < 6. {
            // When two axes project to the very same tip, either wing of its
            // chevron remains a target. Leave the drawn arrows on their bearings.
            let mut selected = nearest;
            if let Some(other) = (0..tips.len()).find(|&i| i != nearest && tips[i].dist(tips[nearest]) < 1e-5) {
                let direction = self.directions[nearest];
                let lateral = relative.dot(self.up) * direction.dot(self.right) - relative.dot(self.right) * direction.dot(self.up);
                selected = if lateral > 0. { nearest.max(other) } else { nearest.min(other) };
            }
            let (normal, parameter) = AXES[selected];
            return Some(MoveGrip::Axis(normal, parameter));
        }
        let axes = AXES.into_iter().zip(self.directions).enumerate().filter_map(|(i, ((normal, parameter), direction))| {
            let tip = self.tip_offset(i);
            let distance = if direction == Vec3::ZERO { relative.dist(tip) } else { relative.dist_to_segment(direction * AXIS_STEM_START, tip) };
            (distance <= 16.).then_some((MoveGrip::Axis(normal, parameter), distance))
        });
        let rotations = AXES.into_iter().zip(ROTATIONS).enumerate().filter_map(|(i, ((normal, _), key))| {
            let points = RotationArc::for_axis(i).points().map(|p| self.projected_offset(p));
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
        for (plane, _) in PLANES {
            let Some([a, b, c, d]) = self.pad_corners(plane) else { continue };
            let border = [a, b, c, d, a].map(world).to_vec();
            let middle = vec![world((a + b) * 0.5), world((c + d) * 0.5)];
            stroke(scene, &[border, middle], foreground, 1.75);
        }
        for (i, direction) in self.directions.into_iter().enumerate() {
            let tip = self.tip_offset(i);
            if direction == Vec3::ZERO {
                stroke(scene, &[ring(tip, 7.)], foreground, 2.5);
            } else {
                let line = vec![world(direction * AXIS_STEM_START), world(tip)];
                stroke(scene, &[line, arrowhead(tip, direction, 9., 5.)], foreground, 3.5);
            }
        }
        for i in 0..3 {
            let arc = RotationArc::for_axis(i);
            let line = arc.points().map(world).to_vec();
            let reverse = arc.arrowhead(-2. * ARC_HALF_ANGLE).map(world).to_vec();
            let forward = arc.arrowhead(ARC_HALF_ANGLE).map(world).to_vec();
            stroke(scene, &[line, reverse, forward], foreground, 2.5);
        }
        stroke(scene, &[ring(Vec3::ZERO, 8.)], foreground, 2.5);
    }
}
