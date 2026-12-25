//! 8-phase streaming Moodboard Agent Harness (`planning` -> `retrieving` ->
//! `inspectingVisuals` -> `composing` -> `verifying` -> `repairing` -> `completed` / `fallbackOffline`).

use std::collections::{HashMap, HashSet};
use std::sync::Arc;

use chrono::Utc;
use uuid::Uuid;

use crate::db::LibraryDatabase;
use crate::error::CoreResult;
use crate::intelligence::curator::{IntelligenceEngine, LocalIntelligenceEngine, MoodboardCurator};
use crate::layout::{BoardGeometry, EditorialLayoutSolver};
use crate::models::core::{AssetRecord, LabColor};
use crate::models::moodboard::{
    AutoLayoutConfig, BoardLayoutMode, BoardNode, BoardNodeKind, BoardPoint, BoardRect,
    EditorialStyle, GroupTint, MoodboardAgentPhase, MoodboardAgentStep, MoodboardAgentStepStatus,
    MoodboardCurationRequest, MoodboardDocument, MoodboardProposal, MoodboardSectionDraft,
    NormalizedCropRect, NoteStyle,
};

pub struct MoodboardAgentHarness;

impl MoodboardAgentHarness {
    /// Generates or iteratively refines a complete `MoodboardProposal` while streaming every
    /// `MoodboardAgentStep` phase to `on_step` for live UI progress display.
    pub async fn run<F>(
        db: &LibraryDatabase,
        request: &MoodboardCurationRequest,
        engine: Option<Arc<dyn IntelligenceEngine>>,
        mut on_step: F,
    ) -> CoreResult<MoodboardProposal>
    where
        F: FnMut(MoodboardAgentStep),
    {
        let intel: Arc<dyn IntelligenceEngine> =
            engine.unwrap_or_else(|| Arc::new(LocalIntelligenceEngine));
        let used_cloud = intel.is_cloud_enabled();
        let mut trace: Vec<MoodboardAgentStep> = Vec::with_capacity(8);

        let mut record = |phase: MoodboardAgentPhase,
                          title: &str,
                          detail: String,
                          status: MoodboardAgentStepStatus| {
            let step = MoodboardAgentStep {
                id: Uuid::new_v4(),
                phase,
                title: title.to_string(),
                detail,
                status,
                timestamp: Utc::now(),
            };
            on_step(step.clone());
            trace.push(step);
        };

        // 1. Planning
        let combined_prompt = match &request.refinement_instruction {
            Some(refinement) if !refinement.trim().is_empty() => {
                if request.prompt.trim().is_empty() {
                    refinement.trim().to_string()
                } else {
                    format!("{} {}", request.prompt.trim(), refinement.trim())
                }
            }
            _ => request.prompt.trim().to_string(),
        };
        let expanded_terms = intel.expand_prompt_terms(&combined_prompt).await;
        record(
            MoodboardAgentPhase::Planning,
            "拆解主题与构图策略",
            if combined_prompt.is_empty() {
                format!(
                    "按 {} 项种子与色板目标规划版式（目标 {} 项）",
                    request.seed_asset_ids.len(),
                    request.preferred_count
                )
            } else {
                format!(
                    "解析关键词：{}（扩展 {} 个检索词）",
                    combined_prompt,
                    expanded_terms.len()
                )
            },
            MoodboardAgentStepStatus::Done,
        );

        // 2. Retrieving
        let mut local_req = request.clone();
        local_req.prompt = combined_prompt.clone();
        if let Some(ref prior) = request.existing_board {
            for node in &prior.nodes {
                if node.is_locked {
                    if let BoardNodeKind::AssetRef { asset_id, .. } = node.kind {
                        if !local_req.locked_asset_ids.contains(&asset_id) {
                            local_req.locked_asset_ids.push(asset_id);
                        }
                    }
                }
            }
        }
        let (raw_primary, raw_candidates, extracted_palette) =
            MoodboardCurator::curate_local(db, &local_req, &expanded_terms)?;
        record(
            MoodboardAgentPhase::Retrieving,
            "召回候选素材与色彩匹配",
            format!(
                "已从本地库检索 {} 项主选素材与 {} 项候选替换池",
                raw_primary.len(),
                raw_candidates.len()
            ),
            MoodboardAgentStepStatus::Done,
        );

        // 3. Inspecting visuals
        let primary_matches = intel.rerank_candidates(&combined_prompt, raw_primary).await;
        let candidate_pool = raw_candidates;
        let insights_count = primary_matches
            .iter()
            .filter(|s| s.asset.ai_description.is_some() || !s.asset.dominant_colors.is_empty())
            .count();
        record(
            MoodboardAgentPhase::InspectingVisuals,
            "视觉构图与色板分析",
            format!(
                "评估 {} 项素材的画面比例、主色分布与视觉多样性（MMR 去重）",
                insights_count
            ),
            MoodboardAgentStepStatus::Done,
        );

        // 4. Composing
        let (mut draft_doc, sections) = Self::compose_document(
            request,
            &combined_prompt,
            &primary_matches,
            &candidate_pool,
            &extracted_palette,
        );
        record(
            MoodboardAgentPhase::Composing,
            "编排情绪板版面与策展分区",
            format!(
                "生成 {} 个画布节点、{} 个色卡主色与 {} 个主题分区",
                draft_doc.nodes.len(),
                extracted_palette.len(),
                sections.len()
            ),
            MoodboardAgentStepStatus::Done,
        );

        // 5. Verifying
        let mut repair_notes: Vec<String> = Vec::new();
        let asset_nodes_count = draft_doc
            .nodes
            .iter()
            .filter(|n| matches!(n.kind, BoardNodeKind::AssetRef { .. }))
            .count();
        let has_locked_overlap = Self::has_unlocked_locked_overlap(&draft_doc.nodes);
        let needs_repair = asset_nodes_count == 0
            || has_locked_overlap
            || draft_doc
                .nodes
                .iter()
                .any(|n| n.frame.width <= 0.0 || n.frame.height <= 0.0);

        record(
            MoodboardAgentPhase::Verifying,
            "校验视觉均衡与坐标完整性",
            if needs_repair {
                "检测到部分节点尺寸待归一化，进入自动修复阶段".to_string()
            } else {
                format!(
                    "全部 {} 个画布对象坐标与比例校验通过",
                    draft_doc.nodes.len()
                )
            },
            if needs_repair {
                MoodboardAgentStepStatus::Warning
            } else {
                MoodboardAgentStepStatus::Done
            },
        );

        // 6. Repairing (always runs cleanly to normalize frames & prevent overlaps)
        let assets_by_id: HashMap<Uuid, AssetRecord> = primary_matches
            .iter()
            .map(|s| (s.asset.id, s.asset.clone()))
            .collect();
        if needs_repair {
            let preserve_freeform_groups =
                request.use_freeform_layout && request.existing_board.is_some();
            Self::layout_unlocked_nodes(
                &mut draft_doc,
                AutoLayoutConfig {
                    columns: 4,
                    spacing: 16.0,
                    style: request.layout_style,
                    show_palette_strip: true,
                },
                &assets_by_id,
                preserve_freeform_groups,
            );
            repair_notes.push("已对画布节点坐标执行重排与无重叠修复".to_string());
        }
        record(
            MoodboardAgentPhase::Repairing,
            "版面微调与间距收敛",
            if repair_notes.is_empty() {
                "版面节奏紧凑均衡，无需额外重排".to_string()
            } else {
                repair_notes.join("；")
            },
            MoodboardAgentStepStatus::Done,
        );

        // 7/8. Completed or FallbackOffline
        let final_phase = if used_cloud {
            MoodboardAgentPhase::Completed
        } else {
            MoodboardAgentPhase::FallbackOffline
        };
        record(
            final_phase,
            if used_cloud {
                "智能策展完成"
            } else {
                "本地离线策展完成"
            },
            format!(
                "已就绪：主画布 {} 项 + 候选替换池 {} 项",
                primary_matches.len(),
                candidate_pool.len()
            ),
            MoodboardAgentStepStatus::Done,
        );

        let summary = if combined_prompt.is_empty() {
            format!(
                "围绕 {} 项精选灵感与 {} 种主色生成视觉情绪板",
                primary_matches.len(),
                extracted_palette.len()
            )
        } else {
            format!(
                "以「{}」为方向精选 {} 项参考素材，并备好 {} 项可一键替换候选",
                combined_prompt,
                primary_matches.len(),
                candidate_pool.len()
            )
        };

        Ok(MoodboardProposal {
            draft_document: draft_doc,
            primary_matches,
            candidate_pool,
            extracted_palette,
            used_cloud_ai: used_cloud,
            curated_summary: summary,
            agent_trace: trace,
            sections,
            rejected_summary: if request.excluded_asset_ids.is_empty() {
                None
            } else {
                Some(format!(
                    "已排除 {} 项素材",
                    request.excluded_asset_ids.len()
                ))
            },
            cached_visual_insights_count: insights_count,
        })
    }

    fn compose_document(
        request: &MoodboardCurationRequest,
        prompt: &str,
        primary: &[crate::models::core::ScoredAsset],
        candidates: &[crate::models::core::ScoredAsset],
        palette: &[LabColor],
    ) -> (MoodboardDocument, Vec<MoodboardSectionDraft>) {
        let now = Utc::now();
        let prior_board = request.existing_board.as_ref();
        let mut doc = request.existing_board.clone().unwrap_or_else(|| {
            let title = if !prompt.is_empty() {
                prompt.chars().take(28).collect()
            } else if let Some(first) = primary.first() {
                format!(
                    "{}，灵感板",
                    first.asset.title.chars().take(18).collect::<String>()
                )
            } else {
                "未命名情绪板".to_string()
            };
            MoodboardDocument::new(title)
        });

        if doc.title.trim().is_empty() {
            doc.title = if !prompt.is_empty() {
                prompt.chars().take(28).collect()
            } else {
                "未命名情绪板".to_string()
            };
        }
        doc.subtitle = if !prompt.is_empty() {
            format!("主题策展，{}", prompt.chars().take(48).collect::<String>())
        } else {
            "色彩与构图精选".to_string()
        };
        doc.extracted_palette = palette.to_vec();
        doc.candidate_asset_ids = candidates.iter().map(|c| c.asset.id).collect();
        doc.updated_at = now;

        let locked_asset_ids_req: HashSet<Uuid> =
            request.locked_asset_ids.iter().copied().collect();
        let is_prior_locked = |node: &BoardNode| -> bool {
            node.is_locked
                || matches!(
                    &node.kind,
                    BoardNodeKind::AssetRef { asset_id, .. }
                        if locked_asset_ids_req.contains(asset_id)
                )
        };

        const GENERATED_NOTE_TITLES: &[&str] =
            &["策展思路", "视觉定调说明", "策展说明", "视觉策展方向"];

        let mut existing_asset_nodes: HashMap<Uuid, BoardNode> = HashMap::new();
        let mut existing_curator_note: Option<BoardNode> = None;
        let mut existing_palette_strip: Option<BoardNode> = None;
        let mut preserved_user_notes: Vec<BoardNode> = Vec::new();
        let mut preserved_groups: Vec<BoardNode> = Vec::new();

        if let Some(prior) = prior_board {
            for node in &prior.nodes {
                match &node.kind {
                    BoardNodeKind::AssetRef { asset_id, .. } => {
                        let prefer_replace = match existing_asset_nodes.get(asset_id) {
                            None => true,
                            Some(cur) => !is_prior_locked(cur) && is_prior_locked(node),
                        };
                        if prefer_replace {
                            existing_asset_nodes.insert(*asset_id, node.clone());
                        }
                    }
                    BoardNodeKind::Note { title, .. } => {
                        let trimmed_title = title.as_deref().map(str::trim).unwrap_or("");
                        let is_generated = GENERATED_NOTE_TITLES.contains(&trimmed_title);
                        if !node.is_locked && is_generated && existing_curator_note.is_none() {
                            existing_curator_note = Some(node.clone());
                        } else {
                            preserved_user_notes.push(node.clone());
                        }
                    }
                    BoardNodeKind::GroupFrame { .. } => {
                        preserved_groups.push(node.clone());
                    }
                    BoardNodeKind::PaletteStrip { .. } => {
                        let prefer_replace = match &existing_palette_strip {
                            None => true,
                            Some(cur) => !cur.is_locked && node.is_locked,
                        };
                        if prefer_replace {
                            existing_palette_strip = Some(node.clone());
                        }
                    }
                }
            }
        }

        let mut used_z: HashSet<i32> = HashSet::new();
        if let Some(prior) = prior_board {
            for node in &prior.nodes {
                if is_prior_locked(node) {
                    used_z.insert(node.z_index);
                }
            }
        }

        // Pre-allocate strictly monotonic negative z-indices for unlocked GroupFrames so they
        // always sit below unlocked content nodes and never collide with locked z-indices.
        let unlocked_group_count = preserved_groups.iter().filter(|g| !g.is_locked).count();
        let mut free_group_zs: Vec<i32> = Vec::with_capacity(unlocked_group_count);
        let mut neg_z_cursor = -1_i32;
        while free_group_zs.len() < unlocked_group_count {
            while used_z.contains(&neg_z_cursor) {
                neg_z_cursor -= 1;
            }
            free_group_zs.push(neg_z_cursor);
            used_z.insert(neg_z_cursor);
            neg_z_cursor -= 1;
        }
        free_group_zs.reverse();
        let mut group_z_iter = free_group_zs.into_iter();

        let mut content_z_cursor = 0_i32;
        let mut alloc_content_z = |used: &mut HashSet<i32>| -> i32 {
            while used.contains(&content_z_cursor) {
                content_z_cursor += 1;
            }
            let z = content_z_cursor;
            used.insert(z);
            content_z_cursor += 1;
            z
        };

        let mut nodes: Vec<BoardNode> = Vec::new();
        let mut order = 0_i32;

        // Preserve existing group frames with their IDs, transforms, and lock state
        for mut group in preserved_groups {
            if !group.is_locked {
                group.z_index = group_z_iter.next().unwrap_or_else(|| {
                    while used_z.contains(&neg_z_cursor) {
                        neg_z_cursor -= 1;
                    }
                    let z = neg_z_cursor;
                    used_z.insert(z);
                    neg_z_cursor -= 1;
                    z
                });
                group.editorial_order = order;
                group.updated_at = now;
                order += 1;
            }
            nodes.push(group);
        }

        // Optional curated intro note (reuses prior generated note ID & transforms when present)
        if request.include_curator_notes && (!prompt.is_empty() || !primary.is_empty()) {
            let note_text = if prompt.is_empty() {
                format!(
                    "围绕 {} 项视觉参考提炼质感、构图节奏与色板平衡。",
                    primary.len()
                )
            } else {
                format!(
                    "视觉方向：{}\n精选 {} 项高契合度素材，右侧候选池支持一键替换。",
                    prompt,
                    primary.len()
                )
            };
            let (note_id, note_title, note_style, note_font_size, note_rot, flip_h, flip_v) =
                if let Some(ref prior_note) = existing_curator_note {
                    let (t, st, fs) = match &prior_note.kind {
                        BoardNodeKind::Note {
                            title,
                            style,
                            font_size,
                            ..
                        } => (
                            title.clone().or_else(|| Some("策展思路".to_string())),
                            *style,
                            *font_size,
                        ),
                        _ => (Some("策展思路".to_string()), NoteStyle::Warm, 14.0),
                    };
                    (
                        prior_note.id,
                        t,
                        st,
                        fs,
                        prior_note.rotation_degrees,
                        prior_note.flip_horizontal,
                        prior_note.flip_vertical,
                    )
                } else {
                    (
                        Uuid::new_v4(),
                        Some("策展思路".to_string()),
                        NoteStyle::Warm,
                        14.0,
                        0.0,
                        false,
                        false,
                    )
                };
            let note_z = alloc_content_z(&mut used_z);
            nodes.push(BoardNode {
                id: note_id,
                kind: BoardNodeKind::Note {
                    title: note_title,
                    text: note_text,
                    style: note_style,
                    font_size: note_font_size,
                },
                frame: BoardRect::new(0.0, 0.0, 260.0, 150.0),
                z_index: note_z,
                rotation_degrees: note_rot,
                flip_horizontal: flip_h,
                flip_vertical: flip_v,
                is_locked: false,
                editorial_order: order,
                updated_at: now,
            });
            order += 1;
        }

        // Asset nodes (top 1–2 marked Hero weight=2 for Magazine layout; preserve existing node
        // identity, crop, rotation, flips, and full frame/z-order when locked)
        let mut sections: Vec<MoodboardSectionDraft> = Vec::new();
        let mut hero_ids: Vec<Uuid> = Vec::new();
        for (idx, item) in primary.iter().enumerate() {
            let weight =
                if idx == 0 || (idx == 4 && request.layout_style == EditorialStyle::Magazine) {
                    hero_ids.push(item.asset.id);
                    2
                } else {
                    1
                };
            let prior = existing_asset_nodes.get(&item.asset.id);
            let node_locked =
                prior.is_some_and(is_prior_locked) || locked_asset_ids_req.contains(&item.asset.id);

            if let Some(prior_node) = prior {
                if node_locked {
                    let mut kept = prior_node.clone();
                    kept.is_locked = true;
                    used_z.insert(kept.z_index);
                    nodes.push(kept);
                    continue;
                }
            }

            let (prior_crop, prior_autoplay) = match prior.map(|n| &n.kind) {
                Some(BoardNodeKind::AssetRef {
                    crop,
                    autoplay_loop,
                    ..
                }) => (*crop, Some(*autoplay_loop)),
                _ => (None, None),
            };
            let crop = prior_crop.or_else(|| {
                if request.auto_focus_detail_crop
                    && (item.asset.aspect_ratio() > 1.7 || item.asset.aspect_ratio() < 0.6)
                {
                    Some(NormalizedCropRect::from_box(0.12, 0.88, 0.12, 0.88))
                } else {
                    None
                }
            });
            let node_z = alloc_content_z(&mut used_z);
            nodes.push(BoardNode {
                id: prior.map(|n| n.id).unwrap_or_else(Uuid::new_v4),
                kind: BoardNodeKind::AssetRef {
                    asset_id: item.asset.id,
                    crop,
                    weight,
                    autoplay_loop: prior_autoplay.unwrap_or(true),
                },
                frame: BoardRect::new(0.0, 0.0, 280.0, 220.0),
                z_index: node_z,
                rotation_degrees: prior.map(|n| n.rotation_degrees).unwrap_or(0.0),
                flip_horizontal: prior.map(|n| n.flip_horizontal).unwrap_or(false),
                flip_vertical: prior.map(|n| n.flip_vertical).unwrap_or(false),
                is_locked: node_locked,
                editorial_order: order,
                updated_at: now,
            });
            order += 1;
        }

        if !primary.is_empty() {
            sections.push(MoodboardSectionDraft {
                id: Uuid::new_v4(),
                title: "核心视觉焦点".to_string(),
                tint: GroupTint::Sand,
                rationale: "高契合度主视觉与材质代表".to_string(),
                asset_ids: primary.iter().map(|s| s.asset.id).collect(),
                hero_asset_ids: hero_ids,
            });
        }

        // Preserved user-authored notes & locked notes
        for mut note in preserved_user_notes {
            if !note.is_locked {
                note.z_index = alloc_content_z(&mut used_z);
                note.editorial_order = order;
                note.updated_at = now;
                order += 1;
            }
            nodes.push(note);
        }

        // Palette Strip node if extracted colors available (inherit prior strip properties/locks)
        if let Some(prior_strip) = existing_palette_strip {
            if prior_strip.is_locked {
                nodes.push(prior_strip);
            } else if !palette.is_empty() {
                let auto_sync = match &prior_strip.kind {
                    BoardNodeKind::PaletteStrip {
                        auto_sync_with_board,
                        ..
                    } => *auto_sync_with_board,
                    _ => true,
                };
                let next_colors = if auto_sync {
                    palette.to_vec()
                } else {
                    match &prior_strip.kind {
                        BoardNodeKind::PaletteStrip { colors, .. } => colors.clone(),
                        _ => palette.to_vec(),
                    }
                };
                let strip_z = alloc_content_z(&mut used_z);
                nodes.push(BoardNode {
                    id: prior_strip.id,
                    kind: BoardNodeKind::PaletteStrip {
                        colors: next_colors,
                        auto_sync_with_board: auto_sync,
                    },
                    frame: prior_strip.frame,
                    z_index: strip_z,
                    rotation_degrees: prior_strip.rotation_degrees,
                    flip_horizontal: prior_strip.flip_horizontal,
                    flip_vertical: prior_strip.flip_vertical,
                    is_locked: false,
                    editorial_order: order,
                    updated_at: now,
                });
            }
        } else if !palette.is_empty() {
            let strip_z = alloc_content_z(&mut used_z);
            nodes.push(BoardNode {
                id: Uuid::new_v4(),
                kind: BoardNodeKind::PaletteStrip {
                    colors: palette.to_vec(),
                    auto_sync_with_board: true,
                },
                frame: BoardRect::new(0.0, 0.0, 480.0, 76.0),
                z_index: strip_z,
                rotation_degrees: 0.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: order,
                updated_at: now,
            });
        }

        // Guarantee NO locked node (by `node.is_locked` or `request.locked_asset_ids`) is ever dropped
        let mut surviving_ids: HashSet<Uuid> = nodes.iter().map(|n| n.id).collect();
        if let Some(prior) = prior_board {
            for prior_node in &prior.nodes {
                if is_prior_locked(prior_node) && !surviving_ids.contains(&prior_node.id) {
                    let mut kept = prior_node.clone();
                    kept.is_locked = true;
                    surviving_ids.insert(kept.id);
                    nodes.push(kept);
                }
            }
            doc.connectors.retain(|c| {
                surviving_ids.contains(&c.from_node_id) && surviving_ids.contains(&c.to_node_id)
            });
        }

        let assets_by_id: HashMap<Uuid, AssetRecord> = primary
            .iter()
            .map(|s| (s.asset.id, s.asset.clone()))
            .collect();
        let cfg = AutoLayoutConfig {
            columns: match request.layout_style {
                EditorialStyle::Magazine => 3,
                EditorialStyle::Balanced => 4,
                EditorialStyle::Compact => 6,
            },
            spacing: 16.0,
            style: request.layout_style,
            show_palette_strip: true,
        };
        doc.nodes = nodes;
        doc.mode = if request.use_freeform_layout {
            BoardLayoutMode::Freeform
        } else {
            BoardLayoutMode::AutoEditorial(cfg)
        };

        let preserve_freeform_groups = request.use_freeform_layout && prior_board.is_some();
        let (content_w, content_h) =
            Self::layout_unlocked_nodes(&mut doc, cfg, &assets_by_id, preserve_freeform_groups);
        if request.use_freeform_layout && prior_board.is_none() {
            doc.viewport_zoom = 1.0;
            doc.viewport_center = BoardPoint::new(content_w * 0.5, (content_h * 0.5).min(420.0));
        }

        (doc, sections)
    }

    fn has_unlocked_locked_overlap(nodes: &[BoardNode]) -> bool {
        let locked_boxes: Vec<BoardRect> = nodes
            .iter()
            .filter(|n| n.is_locked && BoardGeometry::is_finite_rect(n.frame))
            .map(BoardGeometry::node_bounding_box)
            .collect();
        if locked_boxes.is_empty() {
            return false;
        }
        nodes.iter().filter(|n| !n.is_locked).any(|u| {
            if !BoardGeometry::is_finite_rect(u.frame) {
                return false;
            }
            let u_box = BoardGeometry::node_bounding_box(u);
            locked_boxes
                .iter()
                .any(|&l_box| BoardGeometry::intersects(u_box, l_box, 0.0))
        })
    }

    /// Lays out unlocked nodes deterministically while:
    /// 1. Keeping every locked node's exact `frame` untouched;
    /// 2. Preserving existing unlocked freeform `GroupFrame` width/height instead of flattening
    ///    them into full-width 86px editorial headers;
    /// 3. Ensuring ZERO rotated bounding-box overlap between any unlocked node and any locked
    ///    obstacle via `BoardGeometry::deal_frames`.
    fn layout_unlocked_nodes(
        doc: &mut MoodboardDocument,
        cfg: AutoLayoutConfig,
        assets_by_id: &HashMap<Uuid, AssetRecord>,
        preserve_freeform_groups: bool,
    ) -> (f64, f64) {
        let locked_obstacles: Vec<BoardRect> = doc
            .nodes
            .iter()
            .filter(|n| n.is_locked && BoardGeometry::is_finite_rect(n.frame))
            .map(BoardGeometry::node_bounding_box)
            .collect();

        let solver_nodes: Vec<BoardNode> = doc
            .nodes
            .iter()
            .filter(|n| {
                !n.is_locked
                    && !(preserve_freeform_groups
                        && matches!(n.kind, BoardNodeKind::GroupFrame { .. }))
            })
            .cloned()
            .collect();

        let solved = EditorialLayoutSolver::solve(&solver_nodes, cfg, 1120.0, assets_by_id, 28.0);
        for node in &mut doc.nodes {
            if node.is_locked {
                continue;
            }
            if preserve_freeform_groups && matches!(node.kind, BoardNodeKind::GroupFrame { .. }) {
                if !BoardGeometry::is_finite_rect(node.frame) {
                    node.frame = BoardRect::new(28.0, 28.0, 360.0, 240.0);
                }
                continue;
            }
            if let Some(rect) = solved.frame_for(node.id) {
                node.frame = rect;
            }
        }

        if !locked_obstacles.is_empty() || preserve_freeform_groups {
            let mut occupied: Vec<BoardRect> = locked_obstacles.clone();
            let mut primary_colliding: Vec<usize> = Vec::new();
            let mut preserved_group_indices: Vec<usize> = Vec::new();

            for (idx, node) in doc.nodes.iter().enumerate() {
                if node.is_locked {
                    continue;
                }
                if preserve_freeform_groups && matches!(node.kind, BoardNodeKind::GroupFrame { .. })
                {
                    preserved_group_indices.push(idx);
                    continue;
                }
                let bbox = BoardGeometry::node_bounding_box(node);
                let hits_locked = locked_obstacles
                    .iter()
                    .any(|&obs| BoardGeometry::intersects(bbox, obs, 16.0));
                if hits_locked {
                    primary_colliding.push(idx);
                } else if BoardGeometry::is_finite_rect(bbox) {
                    occupied.push(bbox);
                }
            }

            let place_avoiding = |node: &mut BoardNode, occupied: &mut Vec<BoardRect>| {
                let rot_box = BoardGeometry::node_bounding_box(node);
                let bw = if rot_box.width.is_finite() && rot_box.width > 16.0 {
                    rot_box.width
                } else {
                    node.frame.width.max(80.0)
                };
                let bh = if rot_box.height.is_finite() && rot_box.height > 16.0 {
                    rot_box.height
                } else {
                    node.frame.height.max(60.0)
                };
                let placed = BoardGeometry::deal_frames(
                    &[(bw, bh)],
                    BoardPoint::new(rot_box.mid_x(), rot_box.mid_y()),
                    occupied,
                    20.0,
                );
                if let Some(slot) = placed.first() {
                    node.frame.x = slot.mid_x() - node.frame.width * 0.5;
                    node.frame.y = slot.mid_y() - node.frame.height * 0.5;
                }
                let final_box = BoardGeometry::node_bounding_box(node);
                if BoardGeometry::is_finite_rect(final_box) {
                    occupied.push(final_box);
                }
            };

            for idx in primary_colliding {
                place_avoiding(&mut doc.nodes[idx], &mut occupied);
            }
            for idx in preserved_group_indices {
                let bbox = BoardGeometry::node_bounding_box(&doc.nodes[idx]);
                let hits_any = occupied
                    .iter()
                    .any(|&obs| BoardGeometry::intersects(bbox, obs, 16.0));
                if hits_any {
                    place_avoiding(&mut doc.nodes[idx], &mut occupied);
                } else if BoardGeometry::is_finite_rect(bbox) {
                    occupied.push(bbox);
                }
            }
        }

        (solved.content_size.width, solved.content_size.height)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::core::{AssetRecord, MediaKind};
    use tempfile::tempdir;

    #[tokio::test]
    async fn harness_streams_all_phases_and_builds_primary_plus_candidate_pool() {
        let dir = tempdir().unwrap();
        let db = LibraryDatabase::open(&dir.path().join("lib.sqlite3")).unwrap();

        for i in 0..32 {
            let mut a = AssetRecord::new(format!("暖色建筑构图参考 {i}"), format!("arch-{i}.png"));
            a.media_kind = MediaKind::Image;
            a.content_hash = format!("h-{i}");
            a.pixel_width = 1200;
            a.pixel_height = 900 + (i % 4) * 150;
            a.tags = vec!["建筑".to_string(), format!("series-{}", i % 6)];
            a.rating = (i % 5) + 1;
            a.dominant_colors = vec![LabColor {
                hex: if i % 2 == 0 {
                    "#BA6B55".to_string()
                } else {
                    "#2A60E0".to_string()
                },
                l: if i % 2 == 0 { 55.0 } else { 44.0 },
                a: if i % 2 == 0 { 28.0 } else { 18.0 },
                b: if i % 2 == 0 { 22.0 } else { -58.0 },
                proportion: 0.7,
            }];
            db.save_asset_locally(&a, false).unwrap();
        }

        let req = MoodboardCurationRequest {
            prompt: "暖色 建筑".to_string(),
            preferred_count: 8,
            candidate_count: 20,
            layout_style: EditorialStyle::Magazine,
            use_freeform_layout: false,
            include_curator_notes: true,
            ..Default::default()
        };

        let mut streamed_phases = Vec::new();
        let proposal = MoodboardAgentHarness::run(&db, &req, None, |step| {
            streamed_phases.push(step.phase);
        })
        .await
        .expect("harness run");

        assert_eq!(proposal.primary_matches.len(), 8);
        assert_eq!(proposal.candidate_pool.len(), 20);
        assert!(!proposal.extracted_palette.is_empty());
        assert_eq!(
            streamed_phases,
            vec![
                MoodboardAgentPhase::Planning,
                MoodboardAgentPhase::Retrieving,
                MoodboardAgentPhase::InspectingVisuals,
                MoodboardAgentPhase::Composing,
                MoodboardAgentPhase::Verifying,
                MoodboardAgentPhase::Repairing,
                MoodboardAgentPhase::FallbackOffline,
            ]
        );
    }

    #[tokio::test]
    async fn refine_existing_board_preserves_locked_nodes_and_inherits_unlocked_properties() {
        let dir = tempdir().unwrap();
        let db = LibraryDatabase::open(&dir.path().join("lib.sqlite3")).unwrap();

        let mut assets = Vec::new();
        for i in 0..6 {
            let mut a = AssetRecord::new(format!("极简构图 {i}"), format!("shot-{i}.png"));
            a.media_kind = MediaKind::Image;
            a.content_hash = format!("hash-refine-{i}");
            a.pixel_width = 1200;
            a.pixel_height = 800;
            a.tags = vec!["建筑".to_string()];
            db.save_asset_locally(&a, false).unwrap();
            assets.push(a);
        }

        let now = Utc::now();
        let locked_asset = &assets[0];
        let req_locked_asset = &assets[1];
        let unlocked_asset = &assets[2];

        let locked_card_id = Uuid::new_v4();
        let req_locked_card_id = Uuid::new_v4();
        let unlocked_card_id = Uuid::new_v4();
        let locked_note_id = Uuid::new_v4();
        let locked_group_id = Uuid::new_v4();
        let unlocked_group_id = Uuid::new_v4();

        let locked_crop = Some(NormalizedCropRect::from_box(0.1, 0.9, 0.2, 0.8));
        let unlocked_crop = Some(NormalizedCropRect::from_box(0.15, 0.85, 0.15, 0.85));

        let mut prior = MoodboardDocument::new("保留原标题");
        prior.mode = BoardLayoutMode::Freeform;
        prior.nodes = vec![
            BoardNode {
                id: locked_card_id,
                kind: BoardNodeKind::AssetRef {
                    asset_id: locked_asset.id,
                    crop: locked_crop,
                    weight: 2,
                    autoplay_loop: false,
                },
                frame: BoardRect::new(777.0, 555.0, 310.0, 210.0),
                z_index: 42,
                rotation_degrees: -12.5,
                flip_horizontal: true,
                flip_vertical: false,
                is_locked: true,
                editorial_order: 9,
                updated_at: now,
            },
            BoardNode {
                id: req_locked_card_id,
                kind: BoardNodeKind::AssetRef {
                    asset_id: req_locked_asset.id,
                    crop: locked_crop,
                    weight: 1,
                    autoplay_loop: true,
                },
                frame: BoardRect::new(410.0, 320.0, 260.0, 190.0),
                z_index: 19,
                rotation_degrees: 7.5,
                flip_horizontal: true,
                flip_vertical: true,
                is_locked: false,
                editorial_order: 3,
                updated_at: now,
            },
            BoardNode {
                id: unlocked_card_id,
                kind: BoardNodeKind::AssetRef {
                    asset_id: unlocked_asset.id,
                    crop: unlocked_crop,
                    weight: 1,
                    autoplay_loop: true,
                },
                frame: BoardRect::new(20.0, 20.0, 240.0, 180.0),
                z_index: 2,
                rotation_degrees: 15.0,
                flip_horizontal: true,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 1,
                updated_at: now,
            },
            BoardNode {
                id: locked_note_id,
                kind: BoardNodeKind::Note {
                    title: Some("锁定便签".to_string()),
                    text: "不要覆盖这条批注".to_string(),
                    style: NoteStyle::Sage,
                    font_size: 20.0,
                },
                frame: BoardRect::new(900.0, 120.0, 220.0, 140.0),
                z_index: 1,
                rotation_degrees: 4.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: true,
                editorial_order: 10,
                updated_at: now,
            },
            BoardNode {
                id: locked_group_id,
                kind: BoardNodeKind::GroupFrame {
                    title: "锁定分组".to_string(),
                    tint: GroupTint::Ocean,
                },
                frame: BoardRect::new(720.0, 500.0, 420.0, 300.0),
                z_index: -1,
                rotation_degrees: -6.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: true,
                editorial_order: 0,
                updated_at: now,
            },
            BoardNode {
                id: unlocked_group_id,
                kind: BoardNodeKind::GroupFrame {
                    title: "自由分组".to_string(),
                    tint: GroupTint::Sand,
                },
                frame: BoardRect::new(10.0, 10.0, 320.0, 220.0),
                z_index: -3,
                rotation_degrees: 3.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 1,
                updated_at: now,
            },
        ];

        let req = MoodboardCurationRequest {
            prompt: "建筑".to_string(),
            refinement_instruction: Some("强化对比".to_string()),
            preferred_count: 6,
            candidate_count: 12,
            layout_style: EditorialStyle::Balanced,
            use_freeform_layout: true,
            include_curator_notes: true,
            locked_asset_ids: vec![req_locked_asset.id],
            existing_board: Some(prior),
            ..Default::default()
        };

        let proposal = MoodboardAgentHarness::run(&db, &req, None, |_| {})
            .await
            .expect("refine run");
        let refined = &proposal.draft_document;
        assert_eq!(refined.title, "保留原标题");

        // 1. Locked asset node preserved verbatim
        let kept_locked = refined
            .nodes
            .iter()
            .find(|n| n.id == locked_card_id)
            .expect("locked asset node must survive");
        assert!(kept_locked.is_locked);
        assert_eq!(
            kept_locked.frame,
            BoardRect::new(777.0, 555.0, 310.0, 210.0)
        );
        assert_eq!(kept_locked.z_index, 42);
        assert_eq!(kept_locked.rotation_degrees, -12.5);
        assert!(kept_locked.flip_horizontal);
        match kept_locked.kind {
            BoardNodeKind::AssetRef { crop, .. } => assert_eq!(crop, locked_crop),
            _ => panic!("expected AssetRef"),
        }

        // 2. Node locked via request.locked_asset_ids promoted & preserved verbatim
        let kept_req_locked = refined
            .nodes
            .iter()
            .find(|n| n.id == req_locked_card_id)
            .expect("request-locked asset node must survive");
        assert!(kept_req_locked.is_locked);
        assert_eq!(
            kept_req_locked.frame,
            BoardRect::new(410.0, 320.0, 260.0, 190.0)
        );
        assert_eq!(kept_req_locked.z_index, 19);
        assert_eq!(kept_req_locked.rotation_degrees, 7.5);
        assert!(kept_req_locked.flip_horizontal);

        // 3. Locked note & locked group preserved verbatim
        let kept_note = refined
            .nodes
            .iter()
            .find(|n| n.id == locked_note_id)
            .expect("locked note must survive");
        assert!(kept_note.is_locked);
        assert_eq!(kept_note.frame, BoardRect::new(900.0, 120.0, 220.0, 140.0));
        assert_eq!(kept_note.z_index, 1);

        let kept_group = refined
            .nodes
            .iter()
            .find(|n| n.id == locked_group_id)
            .expect("locked group must survive");
        assert!(kept_group.is_locked);
        assert_eq!(kept_group.frame, BoardRect::new(720.0, 500.0, 420.0, 300.0));
        assert_eq!(kept_group.z_index, -1);
        assert_eq!(kept_group.rotation_degrees, -6.0);

        // 4. Unlocked matching asset & group inherit original ID & transforms instead of resetting
        let kept_unlocked = refined
            .nodes
            .iter()
            .find(|n| n.id == unlocked_card_id)
            .expect("unlocked asset node must preserve original id");
        assert!(!kept_unlocked.is_locked);
        assert_eq!(kept_unlocked.rotation_degrees, 15.0);
        assert!(kept_unlocked.flip_horizontal);
        match kept_unlocked.kind {
            BoardNodeKind::AssetRef { crop, .. } => assert_eq!(crop, unlocked_crop),
            _ => panic!("expected AssetRef"),
        }

        let kept_unlocked_group = refined
            .nodes
            .iter()
            .find(|n| n.id == unlocked_group_id)
            .expect("unlocked group must preserve original id");
        assert!(!kept_unlocked_group.is_locked);
        assert_eq!(kept_unlocked_group.rotation_degrees, 3.0);
        // 5. Unlocked freeform group must keep its original 320x220 size (never flattened to 86px header)
        assert!(
            (kept_unlocked_group.frame.width - 320.0).abs() < 1e-6
                && (kept_unlocked_group.frame.height - 220.0).abs() < 1e-6,
            "unlocked freeform group was flattened: {:?}",
            kept_unlocked_group.frame
        );

        // 6. All node z_index values across the refined board must be strictly unique, and
        //    unlocked GroupFrame z_index must remain strictly below unlocked content nodes
        let mut seen_z = HashSet::new();
        for node in &refined.nodes {
            assert!(
                seen_z.insert(node.z_index),
                "duplicate z_index {} found on node {}",
                node.z_index,
                node.id
            );
        }
        let min_unlocked_content_z = refined
            .nodes
            .iter()
            .filter(|n| !n.is_locked && !matches!(n.kind, BoardNodeKind::GroupFrame { .. }))
            .map(|n| n.z_index)
            .min()
            .expect("at least one unlocked content node");
        assert!(
            kept_unlocked_group.z_index < min_unlocked_content_z,
            "unlocked group z_index ({}) must sit below unlocked content ({})",
            kept_unlocked_group.z_index,
            min_unlocked_content_z
        );

        // 7. Zero rotated bounding-box intersection between ANY unlocked node and ANY locked node
        let locked_nodes: Vec<&BoardNode> = refined.nodes.iter().filter(|n| n.is_locked).collect();
        let unlocked_nodes: Vec<&BoardNode> =
            refined.nodes.iter().filter(|n| !n.is_locked).collect();
        assert!(!locked_nodes.is_empty() && !unlocked_nodes.is_empty());
        for u in &unlocked_nodes {
            let u_box = BoardGeometry::node_bounding_box(u);
            for l in &locked_nodes {
                let l_box = BoardGeometry::node_bounding_box(l);
                assert!(
                    !BoardGeometry::intersects(u_box, l_box, 0.0),
                    "unlocked node {} ({u_box:?}) overlaps locked node {} ({l_box:?})",
                    u.id,
                    l.id
                );
            }
        }
    }
}
