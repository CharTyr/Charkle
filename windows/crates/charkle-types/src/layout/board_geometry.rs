//! Pure geometry and cluster-placement helpers mirroring macOS
//! `Sources/CharkleCore/Moodboard/BoardGeometry.swift`.

use crate::models::moodboard::{
    BoardNode, BoardNodeKind, BoardPoint, BoardRect, InkStroke, MoodboardDocument,
};

pub struct BoardGeometry;

impl BoardGeometry {
    /// Rotates `point` clockwise (y-down canvas space) around `center` by `degrees`.
    pub fn rotated_point(point: BoardPoint, center: BoardPoint, degrees: f64) -> BoardPoint {
        if !degrees.is_finite() || degrees.abs() <= 0.0001 {
            return point;
        }
        let rad = degrees.to_radians();
        let (sin_a, cos_a) = rad.sin_cos();
        let dx = point.x - center.x;
        let dy = point.y - center.y;
        BoardPoint {
            x: center.x + dx * cos_a - dy * sin_a,
            y: center.y + dx * sin_a + dy * cos_a,
        }
    }

    pub fn is_finite_rect(rect: BoardRect) -> bool {
        rect.x.is_finite()
            && rect.y.is_finite()
            && rect.width.is_finite()
            && rect.height.is_finite()
            && rect.width > 0.0
            && rect.height > 0.0
    }

    /// Returns the 4 rotated corners of `frame` around its center.
    pub fn rotated_corners(frame: BoardRect, rotation_degrees: f64) -> [BoardPoint; 4] {
        let center = BoardPoint::new(frame.mid_x(), frame.mid_y());
        let raw = [
            BoardPoint::new(frame.min_x(), frame.min_y()),
            BoardPoint::new(frame.max_x(), frame.min_y()),
            BoardPoint::new(frame.max_x(), frame.max_y()),
            BoardPoint::new(frame.min_x(), frame.max_y()),
        ];
        if !rotation_degrees.is_finite() || rotation_degrees.abs() <= 0.0001 {
            return raw;
        }
        [
            Self::rotated_point(raw[0], center, rotation_degrees),
            Self::rotated_point(raw[1], center, rotation_degrees),
            Self::rotated_point(raw[2], center, rotation_degrees),
            Self::rotated_point(raw[3], center, rotation_degrees),
        ]
    }

    /// Returns the axis-aligned bounding box of a (possibly rotated) node frame.
    pub fn rotated_bounding_box(frame: BoardRect, rotation_degrees: f64) -> BoardRect {
        if !rotation_degrees.is_finite() || rotation_degrees.abs() <= 0.0001 {
            return frame;
        }
        let corners = Self::rotated_corners(frame, rotation_degrees);
        let mut min_x = f64::INFINITY;
        let mut min_y = f64::INFINITY;
        let mut max_x = f64::NEG_INFINITY;
        let mut max_y = f64::NEG_INFINITY;
        for pt in corners {
            min_x = min_x.min(pt.x);
            min_y = min_y.min(pt.y);
            max_x = max_x.max(pt.x);
            max_y = max_y.max(pt.y);
        }
        BoardRect::new(
            min_x,
            min_y,
            (max_x - min_x).max(0.0),
            (max_y - min_y).max(0.0),
        )
    }

    pub fn node_bounding_box(node: &BoardNode) -> BoardRect {
        Self::rotated_bounding_box(node.frame, node.rotation_degrees)
    }

    pub fn union_rects(rects: impl IntoIterator<Item = BoardRect>) -> Option<BoardRect> {
        let mut min_x = f64::INFINITY;
        let mut min_y = f64::INFINITY;
        let mut max_x = f64::NEG_INFINITY;
        let mut max_y = f64::NEG_INFINITY;
        let mut any = false;
        for r in rects {
            if !r.x.is_finite() || !r.y.is_finite() || !r.width.is_finite() || !r.height.is_finite()
            {
                continue;
            }
            any = true;
            min_x = min_x.min(r.min_x());
            min_y = min_y.min(r.min_y());
            max_x = max_x.max(r.max_x());
            max_y = max_y.max(r.max_y());
        }
        any.then(|| {
            BoardRect::new(
                min_x,
                min_y,
                (max_x - min_x).max(0.0),
                (max_y - min_y).max(0.0),
            )
        })
    }

    pub fn union_node_bounding_box<'a>(
        nodes: impl IntoIterator<Item = &'a BoardNode>,
    ) -> Option<BoardRect> {
        Self::union_rects(
            nodes
                .into_iter()
                .filter(|n| Self::is_finite_rect(n.frame))
                .map(Self::node_bounding_box),
        )
    }

    pub fn stroke_bounding_box(stroke: &InkStroke) -> Option<BoardRect> {
        let pad = if stroke.line_width.is_finite() {
            (stroke.line_width * 0.5).max(2.0)
        } else {
            2.0
        };
        let mut min_x = f64::INFINITY;
        let mut min_y = f64::INFINITY;
        let mut max_x = f64::NEG_INFINITY;
        let mut max_y = f64::NEG_INFINITY;
        let mut any = false;
        for pt in &stroke.points {
            if !pt.x.is_finite() || !pt.y.is_finite() {
                continue;
            }
            any = true;
            min_x = min_x.min(pt.x - pad);
            min_y = min_y.min(pt.y - pad);
            max_x = max_x.max(pt.x + pad);
            max_y = max_y.max(pt.y + pad);
        }
        any.then(|| {
            BoardRect::new(
                min_x,
                min_y,
                (max_x - min_x).max(0.0),
                (max_y - min_y).max(0.0),
            )
        })
    }

    pub fn content_bounding_box(document: &MoodboardDocument) -> Option<BoardRect> {
        let mut rects: Vec<BoardRect> = document
            .nodes
            .iter()
            .filter(|n| Self::is_finite_rect(n.frame))
            .map(Self::node_bounding_box)
            .collect();
        for stroke in &document.ink_strokes {
            if let Some(box_r) = Self::stroke_bounding_box(stroke) {
                rects.push(box_r);
            }
        }
        Self::union_rects(rects)
    }

    /// Returns all non-group nodes whose center lies inside `group`'s frame (respecting group rotation).
    pub fn group_members<'a>(
        group: &BoardNode,
        nodes: &'a [BoardNode],
        include_locked: bool,
    ) -> Vec<&'a BoardNode> {
        if !matches!(group.kind, BoardNodeKind::GroupFrame { .. }) {
            return Vec::new();
        }
        let group_center = BoardPoint::new(group.frame.mid_x(), group.frame.mid_y());
        nodes
            .iter()
            .filter(|other| {
                if other.id == group.id || matches!(other.kind, BoardNodeKind::GroupFrame { .. }) {
                    return false;
                }
                if !include_locked && other.is_locked {
                    return false;
                }
                if !Self::is_finite_rect(other.frame) {
                    return false;
                }
                let pt = BoardPoint::new(other.frame.mid_x(), other.frame.mid_y());
                let local = if group.rotation_degrees.is_finite()
                    && group.rotation_degrees.abs() > 0.0001
                {
                    Self::rotated_point(pt, group_center, -group.rotation_degrees)
                } else {
                    pt
                };
                local.x >= group.frame.min_x()
                    && local.x <= group.frame.max_x()
                    && local.y >= group.frame.min_y()
                    && local.y <= group.frame.max_y()
            })
            .collect()
    }

    pub fn intersects(a: BoardRect, b: BoardRect, margin: f64) -> bool {
        let m = if margin.is_finite() { margin } else { 0.0 };
        !(a.max_x() + m <= b.min_x()
            || b.max_x() + m <= a.min_x()
            || a.max_y() + m <= b.min_y()
            || b.max_y() + m <= a.min_y())
    }

    /// Cluster placement (`BoardGeometry.dealFrames`): packs incoming sizes into a tidy centered
    /// cluster around `center` and shifts away from `occupied` boxes using cardinal blocker edges,
    /// a 6-ring outward spiral sorted by distance squared, and a below-all fallback.
    pub fn deal_frames(
        sizes: &[(f64, f64)],
        center: BoardPoint,
        occupied: &[BoardRect],
        gap: f64,
    ) -> Vec<BoardRect> {
        if sizes.is_empty() {
            return Vec::new();
        }
        let safe_gap = if gap.is_finite() {
            gap.clamp(4.0, 120.0)
        } else {
            24.0
        };
        let safe_center = BoardPoint::new(
            if center.x.is_finite() {
                center.x
            } else {
                540.0
            },
            if center.y.is_finite() {
                center.y
            } else {
                360.0
            },
        );
        let safe_sizes: Vec<(f64, f64)> = sizes
            .iter()
            .map(|&(w, h)| {
                let sw = if w.is_finite() && w > 16.0 { w } else { 240.0 };
                let sh = if h.is_finite() && h > 16.0 { h } else { 180.0 };
                (sw, sh)
            })
            .collect();

        // Step 1: local cluster centered at (0, 0)
        let local_rects: Vec<BoardRect> = if safe_sizes.len() == 1 {
            let (w, h) = safe_sizes[0];
            vec![BoardRect::new(-w * 0.5, -h * 0.5, w, h)]
        } else {
            let total_area: f64 = safe_sizes.iter().map(|(w, h)| w * h).sum();
            let max_item_w = safe_sizes.iter().map(|(w, _)| *w).fold(0.0_f64, f64::max);
            let target_row_w = max_item_w.max((total_area.sqrt() * 1.42).clamp(540.0, 1080.0));

            let mut rows: Vec<Vec<(usize, f64, f64)>> = Vec::new();
            let mut current_row: Vec<(usize, f64, f64)> = Vec::new();
            let mut current_w = 0.0_f64;
            for (idx, &(w, h)) in safe_sizes.iter().enumerate() {
                if !current_row.is_empty() && current_w + safe_gap + w > target_row_w {
                    rows.push(current_row);
                    current_row = Vec::new();
                    current_w = 0.0;
                }
                if !current_row.is_empty() {
                    current_w += safe_gap;
                }
                current_row.push((idx, w, h));
                current_w += w;
            }
            if !current_row.is_empty() {
                rows.push(current_row);
            }

            let mut raw_rects = vec![BoardRect::default(); safe_sizes.len()];
            let mut cursor_y = 0.0_f64;
            for row in rows {
                let row_w = row.iter().map(|(_, w, _)| *w).sum::<f64>()
                    + safe_gap * (row.len().saturating_sub(1) as f64);
                let row_h = row.iter().map(|(_, _, h)| *h).fold(0.0_f64, f64::max);
                let mut cursor_x = -row_w * 0.5;
                for (idx, w, h) in row {
                    let y_offset = (row_h - h) * 0.5;
                    raw_rects[idx] = BoardRect::new(cursor_x, cursor_y + y_offset, w, h);
                    cursor_x += w + safe_gap;
                }
                cursor_y += row_h + safe_gap;
            }

            if let Some(union) = Self::union_rects(raw_rects.iter().copied()) {
                let shift_x = -union.mid_x();
                let shift_y = -union.mid_y();
                raw_rects
                    .into_iter()
                    .map(|r| BoardRect::new(r.x + shift_x, r.y + shift_y, r.width, r.height))
                    .collect()
            } else {
                raw_rects
            }
        };

        let base_rects: Vec<BoardRect> = local_rects
            .iter()
            .map(|r| BoardRect::new(r.x + safe_center.x, r.y + safe_center.y, r.width, r.height))
            .collect();

        let valid_occupied: Vec<BoardRect> = occupied
            .iter()
            .copied()
            .filter(|r| Self::is_finite_rect(*r))
            .collect();
        if valid_occupied.is_empty() {
            return base_rects;
        }

        let Some(cluster_box) = Self::union_rects(base_rects.iter().copied()) else {
            return base_rects;
        };
        let clear_margin = (safe_gap * 0.5).max(8.0);
        let is_clear = |dx: f64, dy: f64| -> bool {
            let shifted = BoardRect::new(
                cluster_box.x + dx,
                cluster_box.y + dy,
                cluster_box.width,
                cluster_box.height,
            );
            !valid_occupied
                .iter()
                .any(|occ| Self::intersects(shifted, *occ, clear_margin))
        };

        if is_clear(0.0, 0.0) {
            return base_rects;
        }

        let mut candidates: Vec<(f64, f64)> = Vec::new();
        let blockers: Vec<BoardRect> = valid_occupied
            .iter()
            .copied()
            .filter(|occ| Self::intersects(cluster_box, *occ, safe_gap))
            .collect();
        if let Some(blocker) = Self::union_rects(blockers) {
            // Right, Below, Left, Above blocker
            candidates.push((blocker.max_x() + safe_gap - cluster_box.min_x(), 0.0));
            candidates.push((0.0, blocker.max_y() + safe_gap - cluster_box.min_y()));
            candidates.push((blocker.min_x() - safe_gap - cluster_box.max_x(), 0.0));
            candidates.push((0.0, blocker.min_y() - safe_gap - cluster_box.max_y()));
        }

        let step_x = (cluster_box.width * 0.6 + safe_gap).max(120.0);
        let step_y = (cluster_box.height * 0.6 + safe_gap).max(120.0);
        for ring in 1..=6 {
            let r = ring as f64;
            let dx = r * step_x;
            let dy = r * step_y;
            candidates.push((dx, 0.0));
            candidates.push((-dx, 0.0));
            candidates.push((0.0, dy));
            candidates.push((0.0, -dy));
            candidates.push((dx, dy));
            candidates.push((-dx, dy));
            candidates.push((dx, -dy));
            candidates.push((-dx, -dy));
        }

        candidates.sort_by(|a, b| {
            let da = a.0 * a.0 + a.1 * a.1;
            let db = b.0 * b.0 + b.1 * b.1;
            da.total_cmp(&db)
        });

        for (dx, dy) in candidates {
            if is_clear(dx, dy) {
                return base_rects
                    .into_iter()
                    .map(|r| BoardRect::new(r.x + dx, r.y + dy, r.width, r.height))
                    .collect();
            }
        }

        // Final fallback: cleanly below all occupied content
        if let Some(all_bounds) = Self::union_rects(valid_occupied) {
            let dy = all_bounds.max_y() + safe_gap - cluster_box.min_y();
            return base_rects
                .into_iter()
                .map(|r| BoardRect::new(r.x, r.y + dy, r.width, r.height))
                .collect();
        }
        base_rects
    }
}
