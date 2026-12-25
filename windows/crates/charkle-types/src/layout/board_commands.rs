//! Pure moodboard manipulation commands mirroring macOS
//! `Sources/CharkleCore/Moodboard/BoardCommands.swift` (including strict weak ordering
//! in `distribute`, full-node `BoardFragment` clipboard, and `export_subset`).

use std::collections::{HashMap, HashSet};

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::layout::board_geometry::BoardGeometry;
use crate::models::moodboard::{
    BoardConnector, BoardNode, BoardNodeKind, BoardPoint, BoardRect, GroupTint, MoodboardDocument,
};
use crate::wire::swift_codec::format_swift_uuid;

pub const BOARD_FRAGMENT_CLIPBOARD_FORMAT: &str = "com.charkle.board-fragment";

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BoardFragment {
    #[serde(default)]
    pub nodes: Vec<BoardNode>,
    #[serde(default)]
    pub connectors: Vec<BoardConnector>,
}

impl BoardFragment {
    pub fn is_empty(&self) -> bool {
        self.nodes.is_empty()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BoardAlignEdge {
    Left,
    CenterX,
    Right,
    Top,
    CenterY,
    Bottom,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BoardDistributeAxis {
    Horizontal,
    Vertical,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BoardLayerAction {
    Front,
    Forward,
    Backward,
    Back,
}

#[derive(Debug, Clone)]
struct SelectionUnit {
    root_id: Uuid,
    is_locked: bool,
    box_rect: BoardRect,
    member_ids: Vec<Uuid>,
}

pub struct BoardCommands;

impl BoardCommands {
    fn top_level_selection_units(
        document: &MoodboardDocument,
        ids: &HashSet<Uuid>,
    ) -> Vec<SelectionUnit> {
        let mut group_member_map: HashMap<Uuid, Vec<Uuid>> = HashMap::new();
        let mut owned_by_selected_group: HashSet<Uuid> = HashSet::new();

        for node in &document.nodes {
            if ids.contains(&node.id)
                && matches!(node.kind, BoardNodeKind::GroupFrame { .. })
                && !node.is_locked
            {
                let members: Vec<Uuid> = BoardGeometry::group_members(node, &document.nodes, false)
                    .into_iter()
                    .map(|m| m.id)
                    .collect();
                for &mid in &members {
                    owned_by_selected_group.insert(mid);
                }
                group_member_map.insert(node.id, members);
            }
        }

        let mut units = Vec::new();
        for node in &document.nodes {
            if !ids.contains(&node.id) || owned_by_selected_group.contains(&node.id) {
                continue;
            }
            if !BoardGeometry::is_finite_rect(node.frame) {
                continue;
            }
            units.push(SelectionUnit {
                root_id: node.id,
                is_locked: node.is_locked,
                box_rect: BoardGeometry::node_bounding_box(node),
                member_ids: group_member_map.remove(&node.id).unwrap_or_default(),
            });
        }
        units
    }

    fn expanded_movable_ids(document: &MoodboardDocument, ids: &HashSet<Uuid>) -> HashSet<Uuid> {
        let mut movable = HashSet::new();
        for node in &document.nodes {
            if !ids.contains(&node.id) || node.is_locked {
                continue;
            }
            movable.insert(node.id);
            if matches!(node.kind, BoardNodeKind::GroupFrame { .. }) {
                for member in BoardGeometry::group_members(node, &document.nodes, false) {
                    movable.insert(member.id);
                }
            }
        }
        movable
    }

    pub fn align(
        document: &MoodboardDocument,
        ids: &HashSet<Uuid>,
        edge: BoardAlignEdge,
        now: DateTime<Utc>,
    ) -> MoodboardDocument {
        let units = Self::top_level_selection_units(document, ids);
        if units.len() < 2 {
            return document.clone();
        }
        let Some(ref_bounds) = BoardGeometry::union_rects(units.iter().map(|u| u.box_rect)) else {
            return document.clone();
        };

        let mut shifts: HashMap<Uuid, (f64, f64)> = HashMap::new();
        for unit in &units {
            if unit.is_locked {
                continue;
            }
            let (dx, dy) = match edge {
                BoardAlignEdge::Left => (ref_bounds.min_x() - unit.box_rect.min_x(), 0.0),
                BoardAlignEdge::CenterX => (ref_bounds.mid_x() - unit.box_rect.mid_x(), 0.0),
                BoardAlignEdge::Right => (ref_bounds.max_x() - unit.box_rect.max_x(), 0.0),
                BoardAlignEdge::Top => (0.0, ref_bounds.min_y() - unit.box_rect.min_y()),
                BoardAlignEdge::CenterY => (0.0, ref_bounds.mid_y() - unit.box_rect.mid_y()),
                BoardAlignEdge::Bottom => (0.0, ref_bounds.max_y() - unit.box_rect.max_y()),
            };
            if dx.abs() <= 1e-6 && dy.abs() <= 1e-6 {
                continue;
            }
            shifts.insert(unit.root_id, (dx, dy));
            for &mid in &unit.member_ids {
                shifts.entry(mid).or_insert((dx, dy));
            }
        }
        if shifts.is_empty() {
            return document.clone();
        }
        let mut copy = document.clone();
        for node in &mut copy.nodes {
            if let Some(&(dx, dy)) = shifts.get(&node.id) {
                if !node.is_locked {
                    node.frame.x += dx;
                    node.frame.y += dy;
                    node.updated_at = now;
                }
            }
        }
        copy.updated_at = now;
        copy
    }

    /// Evenly distributes `>= 3` top-level units along `axis`.
    /// Uses strict weak ordering (`total_cmp` + canonical UUID tiebreak, never epsilon `<`)
    /// matching macOS `7cec785`.
    pub fn distribute(
        document: &MoodboardDocument,
        ids: &HashSet<Uuid>,
        axis: BoardDistributeAxis,
        now: DateTime<Utc>,
    ) -> MoodboardDocument {
        let mut units = Self::top_level_selection_units(document, ids);
        if units.len() < 3 {
            return document.clone();
        }
        units.sort_by(|lhs, rhs| {
            let la = match axis {
                BoardDistributeAxis::Horizontal => lhs.box_rect.min_x(),
                BoardDistributeAxis::Vertical => lhs.box_rect.min_y(),
            };
            let ra = match axis {
                BoardDistributeAxis::Horizontal => rhs.box_rect.min_x(),
                BoardDistributeAxis::Vertical => rhs.box_rect.min_y(),
            };
            la.total_cmp(&ra)
                .then_with(|| format_swift_uuid(&lhs.root_id).cmp(&format_swift_uuid(&rhs.root_id)))
        });

        let first = &units[0];
        let last = &units[units.len() - 1];
        let total_span = match axis {
            BoardDistributeAxis::Horizontal => last.box_rect.max_x() - first.box_rect.min_x(),
            BoardDistributeAxis::Vertical => last.box_rect.max_y() - first.box_rect.min_y(),
        };
        let total_size: f64 = units
            .iter()
            .map(|u| match axis {
                BoardDistributeAxis::Horizontal => u.box_rect.width,
                BoardDistributeAxis::Vertical => u.box_rect.height,
            })
            .sum();
        let gap = (total_span - total_size) / ((units.len() - 1) as f64);

        let mut cursor = match axis {
            BoardDistributeAxis::Horizontal => first.box_rect.max_x() + gap,
            BoardDistributeAxis::Vertical => first.box_rect.max_y() + gap,
        };
        let mut shifts: HashMap<Uuid, (f64, f64)> = HashMap::new();
        for unit in &units[1..units.len() - 1] {
            let (current_start, unit_size) = match axis {
                BoardDistributeAxis::Horizontal => (unit.box_rect.min_x(), unit.box_rect.width),
                BoardDistributeAxis::Vertical => (unit.box_rect.min_y(), unit.box_rect.height),
            };
            let delta = cursor - current_start;
            if !unit.is_locked && delta.abs() > 1e-6 {
                let shift = match axis {
                    BoardDistributeAxis::Horizontal => (delta, 0.0),
                    BoardDistributeAxis::Vertical => (0.0, delta),
                };
                shifts.insert(unit.root_id, shift);
                for &mid in &unit.member_ids {
                    shifts.entry(mid).or_insert(shift);
                }
            }
            cursor += unit_size + gap;
        }
        if shifts.is_empty() {
            return document.clone();
        }
        let mut copy = document.clone();
        for node in &mut copy.nodes {
            if let Some(&(dx, dy)) = shifts.get(&node.id) {
                if !node.is_locked {
                    node.frame.x += dx;
                    node.frame.y += dy;
                    node.updated_at = now;
                }
            }
        }
        copy.updated_at = now;
        copy
    }

    pub fn move_layer(
        document: &MoodboardDocument,
        ids: &HashSet<Uuid>,
        action: BoardLayerAction,
        now: DateTime<Utc>,
    ) -> MoodboardDocument {
        let mut copy = document.clone();
        let mut changed = false;

        for is_group_stratum in [false, true] {
            let mut indices: Vec<usize> = copy
                .nodes
                .iter()
                .enumerate()
                .filter(|(_, n)| {
                    matches!(n.kind, BoardNodeKind::GroupFrame { .. }) == is_group_stratum
                })
                .map(|(i, _)| i)
                .collect();
            indices.sort_by(|&a, &b| {
                copy.nodes[a]
                    .z_index
                    .cmp(&copy.nodes[b].z_index)
                    .then_with(|| {
                        format_swift_uuid(&copy.nodes[a].id)
                            .cmp(&format_swift_uuid(&copy.nodes[b].id))
                    })
            });

            let target_indices: Vec<usize> = indices
                .iter()
                .copied()
                .filter(|&i| ids.contains(&copy.nodes[i].id) && !copy.nodes[i].is_locked)
                .collect();
            if target_indices.is_empty() {
                continue;
            }
            let target_set: HashSet<usize> = target_indices.iter().copied().collect();
            let non_targets: Vec<usize> = indices
                .iter()
                .copied()
                .filter(|i| !target_set.contains(i))
                .collect();
            if non_targets.is_empty() {
                continue;
            }

            match action {
                BoardLayerAction::Front => {
                    let max_non = non_targets
                        .iter()
                        .map(|&i| copy.nodes[i].z_index)
                        .max()
                        .unwrap_or(0);
                    let already_above = target_indices
                        .iter()
                        .all(|&i| copy.nodes[i].z_index > max_non);
                    if !already_above {
                        for (next_z, &i) in (max_non + 1..).zip(target_indices.iter()) {
                            if copy.nodes[i].z_index != next_z {
                                copy.nodes[i].z_index = next_z;
                                copy.nodes[i].updated_at = now;
                                changed = true;
                            }
                        }
                    }
                }
                BoardLayerAction::Back => {
                    let min_non = non_targets
                        .iter()
                        .map(|&i| copy.nodes[i].z_index)
                        .min()
                        .unwrap_or(0);
                    let already_below = target_indices
                        .iter()
                        .all(|&i| copy.nodes[i].z_index < min_non);
                    if !already_below {
                        for (next_z, &i) in
                            (min_non - (target_indices.len() as i32)..).zip(target_indices.iter())
                        {
                            if copy.nodes[i].z_index != next_z {
                                copy.nodes[i].z_index = next_z;
                                copy.nodes[i].updated_at = now;
                                changed = true;
                            }
                        }
                    }
                }
                BoardLayerAction::Forward => {
                    if indices.len() >= 2 {
                        for pos in (0..indices.len() - 1).rev() {
                            let cur = indices[pos];
                            let above = indices[pos + 1];
                            if target_set.contains(&cur) && !target_set.contains(&above) {
                                let cz = copy.nodes[cur].z_index;
                                let az = copy.nodes[above].z_index;
                                if cz == az {
                                    copy.nodes[cur].z_index = az + 1;
                                    copy.nodes[cur].updated_at = now;
                                } else {
                                    copy.nodes[cur].z_index = az;
                                    copy.nodes[above].z_index = cz;
                                    copy.nodes[cur].updated_at = now;
                                    copy.nodes[above].updated_at = now;
                                }
                                indices.swap(pos, pos + 1);
                                changed = true;
                            }
                        }
                    }
                }
                BoardLayerAction::Backward => {
                    for pos in 1..indices.len() {
                        let cur = indices[pos];
                        let below = indices[pos - 1];
                        if target_set.contains(&cur) && !target_set.contains(&below) {
                            let cz = copy.nodes[cur].z_index;
                            let bz = copy.nodes[below].z_index;
                            if cz == bz {
                                copy.nodes[cur].z_index = bz - 1;
                                copy.nodes[cur].updated_at = now;
                            } else {
                                copy.nodes[cur].z_index = bz;
                                copy.nodes[below].z_index = cz;
                                copy.nodes[cur].updated_at = now;
                                copy.nodes[below].updated_at = now;
                            }
                            indices.swap(pos, pos - 1);
                            changed = true;
                        }
                    }
                }
            }
        }

        if changed {
            copy.updated_at = now;
        }
        copy
    }

    pub fn scale(
        document: &MoodboardDocument,
        ids: &HashSet<Uuid>,
        factor: f64,
        anchor: BoardPoint,
        min_side: f64,
        now: DateTime<Utc>,
    ) -> MoodboardDocument {
        if !factor.is_finite() || factor <= 0.0 || !anchor.x.is_finite() || !anchor.y.is_finite() {
            return document.clone();
        }
        let movable = Self::expanded_movable_ids(document, ids);
        if movable.is_empty() {
            return document.clone();
        }
        let base_min = if min_side.is_finite() {
            min_side.max(16.0)
        } else {
            24.0
        };

        let mut min_factor = 0.05_f64;
        for node in &document.nodes {
            if !movable.contains(&node.id) || !BoardGeometry::is_finite_rect(node.frame) {
                continue;
            }
            let (kind_min_w, kind_min_h) = match node.kind {
                BoardNodeKind::Note { .. } => (140.0_f64.max(base_min), 96.0_f64.max(base_min)),
                BoardNodeKind::GroupFrame { .. } => {
                    (180.0_f64.max(base_min), 120.0_f64.max(base_min))
                }
                BoardNodeKind::PaletteStrip { .. } => {
                    (160.0_f64.max(base_min), 48.0_f64.max(base_min))
                }
                BoardNodeKind::AssetRef { .. } => (64.0_f64.max(base_min), 48.0_f64.max(base_min)),
            };
            let needed = (kind_min_w / node.frame.width.max(1.0))
                .max(kind_min_h / node.frame.height.max(1.0))
                .min(1.0);
            min_factor = min_factor.max(needed);
        }

        let effective = factor.max(min_factor).min(12.0);
        if (effective - 1.0).abs() <= 1e-6 {
            return document.clone();
        }

        let mut copy = document.clone();
        for node in &mut copy.nodes {
            if !movable.contains(&node.id) || !BoardGeometry::is_finite_rect(node.frame) {
                continue;
            }
            let old_mid_x = node.frame.mid_x();
            let old_mid_y = node.frame.mid_y();
            let new_w = node.frame.width * effective;
            let new_h = node.frame.height * effective;
            let new_mid_x = anchor.x + (old_mid_x - anchor.x) * effective;
            let new_mid_y = anchor.y + (old_mid_y - anchor.y) * effective;
            node.frame = BoardRect::new(
                new_mid_x - new_w * 0.5,
                new_mid_y - new_h * 0.5,
                new_w,
                new_h,
            );
            if let BoardNodeKind::Note { font_size, .. } = &mut node.kind {
                let scaled = ((*font_size * effective * 2.0).round() / 2.0).clamp(12.0, 96.0);
                *font_size = scaled;
            }
            node.updated_at = now;
        }
        copy.updated_at = now;
        copy
    }

    pub fn group(
        document: &MoodboardDocument,
        ids: &HashSet<Uuid>,
        title: impl Into<String>,
        tint: GroupTint,
        now: DateTime<Utc>,
    ) -> Option<(MoodboardDocument, Uuid)> {
        let targets: Vec<&BoardNode> = document
            .nodes
            .iter()
            .filter(|n| ids.contains(&n.id))
            .collect();
        if targets.is_empty()
            || targets
                .iter()
                .any(|n| matches!(n.kind, BoardNodeKind::GroupFrame { .. }))
        {
            return None;
        }
        let bounds = BoardGeometry::union_node_bounding_box(targets.iter().copied())?;
        let padding = 24.0;
        let header_h = 36.0;
        let frame = BoardRect::new(
            bounds.min_x() - padding,
            bounds.min_y() - header_h - padding,
            (bounds.width + padding * 2.0).max(220.0),
            (bounds.height + header_h + padding * 2.0).max(140.0),
        );
        let min_target_z = targets.iter().map(|n| n.z_index).min().unwrap_or(0);
        let max_existing_group_z = document
            .nodes
            .iter()
            .filter(|n| matches!(n.kind, BoardNodeKind::GroupFrame { .. }))
            .map(|n| n.z_index)
            .max()
            .unwrap_or(-11);
        let group_z = (min_target_z - 1).min((max_existing_group_z + 1).min(-1));
        let next_order = document
            .nodes
            .iter()
            .map(|n| n.editorial_order)
            .max()
            .unwrap_or(-1)
            + 1;
        let group_id = Uuid::new_v4();
        let mut copy = document.clone();
        copy.nodes.push(BoardNode {
            id: group_id,
            kind: BoardNodeKind::GroupFrame {
                title: title.into(),
                tint,
            },
            frame,
            z_index: group_z,
            rotation_degrees: 0.0,
            flip_horizontal: false,
            flip_vertical: false,
            is_locked: false,
            editorial_order: next_order,
            updated_at: now,
        });
        copy.updated_at = now;
        Some((copy, group_id))
    }

    pub fn ungroup(
        document: &MoodboardDocument,
        ids: &HashSet<Uuid>,
        now: DateTime<Utc>,
    ) -> MoodboardDocument {
        let removed_groups: HashSet<Uuid> = document
            .nodes
            .iter()
            .filter(|n| {
                ids.contains(&n.id)
                    && !n.is_locked
                    && matches!(n.kind, BoardNodeKind::GroupFrame { .. })
            })
            .map(|n| n.id)
            .collect();
        if removed_groups.is_empty() {
            return document.clone();
        }
        let mut copy = document.clone();
        copy.nodes.retain(|n| !removed_groups.contains(&n.id));
        copy.connectors.retain(|c| {
            !removed_groups.contains(&c.from_node_id) && !removed_groups.contains(&c.to_node_id)
        });
        copy.updated_at = now;
        copy
    }

    pub fn delete(
        document: &MoodboardDocument,
        node_ids: &HashSet<Uuid>,
        connector_ids: &HashSet<Uuid>,
        now: DateTime<Utc>,
    ) -> MoodboardDocument {
        let removable_nodes: HashSet<Uuid> = document
            .nodes
            .iter()
            .filter(|n| node_ids.contains(&n.id) && !n.is_locked)
            .map(|n| n.id)
            .collect();
        let before_nodes = document.nodes.len();
        let before_conns = document.connectors.len();
        let mut copy = document.clone();
        copy.nodes.retain(|n| !removable_nodes.contains(&n.id));
        copy.connectors.retain(|c| {
            !connector_ids.contains(&c.id)
                && !removable_nodes.contains(&c.from_node_id)
                && !removable_nodes.contains(&c.to_node_id)
        });
        if copy.nodes.len() != before_nodes || copy.connectors.len() != before_conns {
            copy.updated_at = now;
        }
        copy
    }

    pub fn nudge(
        document: &MoodboardDocument,
        ids: &HashSet<Uuid>,
        dx: f64,
        dy: f64,
        now: DateTime<Utc>,
    ) -> MoodboardDocument {
        if !dx.is_finite() || !dy.is_finite() || (dx.abs() <= 1e-9 && dy.abs() <= 1e-9) {
            return document.clone();
        }
        let movable = Self::expanded_movable_ids(document, ids);
        if movable.is_empty() {
            return document.clone();
        }
        let mut copy = document.clone();
        for node in &mut copy.nodes {
            if movable.contains(&node.id) {
                node.frame.x += dx;
                node.frame.y += dy;
                node.updated_at = now;
            }
        }
        copy.updated_at = now;
        copy
    }

    pub fn extract_fragment(document: &MoodboardDocument, ids: &HashSet<Uuid>) -> BoardFragment {
        let mut included: HashSet<Uuid> = HashSet::new();
        for node in &document.nodes {
            if !ids.contains(&node.id) {
                continue;
            }
            included.insert(node.id);
            if matches!(node.kind, BoardNodeKind::GroupFrame { .. }) {
                for member in BoardGeometry::group_members(node, &document.nodes, true) {
                    included.insert(member.id);
                }
            }
        }
        let mut nodes: Vec<BoardNode> = document
            .nodes
            .iter()
            .filter(|n| included.contains(&n.id))
            .cloned()
            .collect();
        nodes.sort_by(|a, b| {
            a.z_index
                .cmp(&b.z_index)
                .then_with(|| format_swift_uuid(&a.id).cmp(&format_swift_uuid(&b.id)))
        });
        let connectors: Vec<BoardConnector> = document
            .connectors
            .iter()
            .filter(|c| included.contains(&c.from_node_id) && included.contains(&c.to_node_id))
            .cloned()
            .collect();
        BoardFragment { nodes, connectors }
    }

    pub fn paste(
        document: &MoodboardDocument,
        fragment: &BoardFragment,
        target_center: Option<BoardPoint>,
        now: DateTime<Utc>,
    ) -> (MoodboardDocument, Vec<Uuid>) {
        if fragment.nodes.is_empty() {
            return (document.clone(), Vec::new());
        }
        let Some(frag_bounds) = BoardGeometry::union_node_bounding_box(&fragment.nodes) else {
            return (document.clone(), Vec::new());
        };
        let anchor = target_center.unwrap_or_else(|| {
            BoardPoint::new(frag_bounds.mid_x() + 24.0, frag_bounds.mid_y() + 24.0)
        });
        let mut dx = anchor.x - frag_bounds.mid_x();
        let mut dy = anchor.y - frag_bounds.mid_y();

        // Exact-collision cascade (up to 8 × +24px steps)
        let first_frame = fragment.nodes[0].frame;
        for _ in 0..8 {
            let candidate_x = first_frame.x + dx;
            let candidate_y = first_frame.y + dy;
            let collides = document.nodes.iter().any(|existing| {
                (existing.frame.x - candidate_x).abs() < 4.0
                    && (existing.frame.y - candidate_y).abs() < 4.0
                    && (existing.frame.width - first_frame.width).abs() < 4.0
                    && (existing.frame.height - first_frame.height).abs() < 4.0
            });
            if !collides {
                break;
            }
            dx += 24.0;
            dy += 24.0;
        }

        let mut sorted_nodes = fragment.nodes.clone();
        sorted_nodes.sort_by(|a, b| {
            a.z_index
                .cmp(&b.z_index)
                .then_with(|| format_swift_uuid(&a.id).cmp(&format_swift_uuid(&b.id)))
        });

        let mut next_card_z = document
            .nodes
            .iter()
            .filter(|n| !matches!(n.kind, BoardNodeKind::GroupFrame { .. }))
            .map(|n| n.z_index)
            .max()
            .unwrap_or(0)
            + 1;
        let mut next_group_z = (document
            .nodes
            .iter()
            .filter(|n| matches!(n.kind, BoardNodeKind::GroupFrame { .. }))
            .map(|n| n.z_index)
            .max()
            .unwrap_or(-11)
            + 1)
        .min(-1);
        let start_order = document
            .nodes
            .iter()
            .map(|n| n.editorial_order)
            .max()
            .unwrap_or(-1)
            + 1;

        let mut id_map: HashMap<Uuid, Uuid> = HashMap::with_capacity(sorted_nodes.len());
        let mut pasted_ids: Vec<Uuid> = Vec::with_capacity(sorted_nodes.len());
        let mut copy = document.clone();

        for (next_order, mut node) in (start_order..).zip(sorted_nodes) {
            let new_id = Uuid::new_v4();
            id_map.insert(node.id, new_id);
            pasted_ids.push(new_id);
            node.id = new_id;
            node.frame.x += dx;
            node.frame.y += dy;
            node.is_locked = false;
            node.editorial_order = next_order;
            if matches!(node.kind, BoardNodeKind::GroupFrame { .. }) {
                node.z_index = next_group_z;
                next_group_z = (next_group_z + 1).min(-1);
            } else {
                node.z_index = next_card_z;
                next_card_z += 1;
            }
            node.updated_at = now;
            copy.nodes.push(node);
        }

        for mut conn in fragment.connectors.clone() {
            if let (Some(&new_from), Some(&new_to)) =
                (id_map.get(&conn.from_node_id), id_map.get(&conn.to_node_id))
            {
                conn.id = Uuid::new_v4();
                conn.from_node_id = new_from;
                conn.to_node_id = new_to;
                conn.updated_at = now;
                copy.connectors.push(conn);
            }
        }
        copy.updated_at = now;
        (copy, pasted_ids)
    }

    pub fn duplicate(
        document: &MoodboardDocument,
        ids: &HashSet<Uuid>,
        offset: BoardPoint,
        now: DateTime<Utc>,
    ) -> (MoodboardDocument, Vec<Uuid>) {
        let fragment = Self::extract_fragment(document, ids);
        let Some(frag_bounds) = BoardGeometry::union_node_bounding_box(&fragment.nodes) else {
            return (document.clone(), Vec::new());
        };
        let target_center = BoardPoint::new(
            frag_bounds.mid_x() + offset.x,
            frag_bounds.mid_y() + offset.y,
        );
        Self::paste(document, &fragment, Some(target_center), now)
    }

    pub fn reverse_connector(
        document: &MoodboardDocument,
        connector_id: Uuid,
        now: DateTime<Utc>,
    ) -> MoodboardDocument {
        let mut copy = document.clone();
        let mut changed = false;
        for conn in &mut copy.connectors {
            if conn.id == connector_id {
                std::mem::swap(&mut conn.from_node_id, &mut conn.to_node_id);
                std::mem::swap(&mut conn.from_anchor, &mut conn.to_anchor);
                std::mem::swap(
                    &mut conn.from_normalized_point,
                    &mut conn.to_normalized_point,
                );
                conn.updated_at = now;
                changed = true;
                break;
            }
        }
        if changed {
            copy.updated_at = now;
        }
        copy
    }

    /// Builds a clean subset `MoodboardDocument` for selection-only exports (PNG, JPEG, PDF,
    /// `.charkleboard`, `.pur`) including enclosed members of selected groups, internal connectors,
    /// and intersecting ink strokes (`margin = 4`).
    pub fn export_subset(document: &MoodboardDocument, ids: &HashSet<Uuid>) -> MoodboardDocument {
        if ids.is_empty() {
            return document.clone();
        }
        let fragment = Self::extract_fragment(document, ids);
        if fragment.nodes.is_empty() {
            return document.clone();
        }
        let subset_bounds = BoardGeometry::union_node_bounding_box(&fragment.nodes);
        let strokes = if let Some(bounds) = subset_bounds {
            document
                .ink_strokes
                .iter()
                .filter(|s| {
                    BoardGeometry::stroke_bounding_box(s)
                        .is_some_and(|sb| BoardGeometry::intersects(sb, bounds, 4.0))
                })
                .cloned()
                .collect()
        } else {
            Vec::new()
        };
        let mut subset = document.clone();
        subset.nodes = fragment.nodes;
        subset.connectors = fragment.connectors;
        subset.ink_strokes = strokes;
        subset
    }
}
