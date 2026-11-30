//! Document parsing, local derived FTS5 cache hydration, version stack candidate detection,
//! stack mutations (`join`, `create`, `setPrimary`, `unstack`, `updateMeta`), multi-modal
//! document comparison, Scheme B 2-Way merge synthesis, primary resolution, and split-stack
//! self-healing on `LiveCharkleEngine`.

use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::atomic::Ordering;

use chrono::{DateTime, Utc};
use uuid::Uuid;

use crate::engine::{EngineEvent, LiveCharkleEngine};
use crate::error::{CoreError, CoreResult};
use crate::media::{
    are_media_kinds_stack_compatible, compare_documents, parse_document_file,
    synthesize_merged_document_file, DocumentSimHash, NormalizedVersionStem, VersionStemNormalizer,
};
use crate::models::core::{
    AssetRecord, AssetVersionStackMetadata, DocumentDiffSummary, DocumentRichMetadata,
    FilterCriteria, MediaKind,
};
use crate::models::document::{
    DocumentComparisonReport, DocumentFormatFamily, DocumentMergeDecision,
    StructuredDocumentPayload, SynthesizeDocumentResult, VersionStackAction, VersionStackCandidate,
    VersionStackMatchReason, VersionStackMutation,
};
use crate::wire::swift_codec::format_swift_uuid;

fn non_empty_trimmed(opt: Option<&str>) -> Option<String> {
    opt.map(str::trim)
        .filter(|s| !s.is_empty())
        .map(String::from)
}

fn deduplicated_uuids(ids: &[Uuid]) -> Vec<Uuid> {
    let mut seen = HashSet::with_capacity(ids.len());
    ids.iter().copied().filter(|id| seen.insert(*id)).collect()
}

fn order_assets_for_initial_stack(
    assets: &[AssetRecord],
    supplied_order: &[Uuid],
) -> Vec<AssetRecord> {
    let pos_by_id: HashMap<Uuid, usize> = supplied_order
        .iter()
        .enumerate()
        .map(|(i, &id)| (id, i))
        .collect();
    let hints: HashMap<Uuid, Option<i32>> = assets
        .iter()
        .map(|a| {
            (
                a.id,
                VersionStemNormalizer::normalize(&a.file_name).explicit_version_hint,
            )
        })
        .collect();
    let distinct_hints: HashSet<i32> = hints.values().copied().flatten().collect();
    let has_distinct_hints = distinct_hints.len() >= 2;

    let min_date = assets.iter().map(|a| a.created_at).min();
    let max_date = assets.iter().map(|a| a.created_at).max();
    let has_distinct_dates = match (min_date, max_date) {
        (Some(min_d), Some(max_d)) => (max_d - min_d).num_milliseconds() > 1500,
        _ => false,
    };

    let mut ordered = assets.to_vec();
    ordered.sort_by(|lhs, rhs| {
        if has_distinct_hints {
            if let (Some(lh), Some(rh)) = (
                hints.get(&lhs.id).copied().flatten(),
                hints.get(&rhs.id).copied().flatten(),
            ) {
                if lh != rh {
                    return lh.cmp(&rh);
                }
            }
        }
        if has_distinct_dates && (lhs.created_at - rhs.created_at).num_milliseconds().abs() > 1500 {
            return lhs.created_at.cmp(&rhs.created_at);
        }
        pos_by_id
            .get(&lhs.id)
            .copied()
            .unwrap_or(0)
            .cmp(&pos_by_id.get(&rhs.id).copied().unwrap_or(0))
    });
    ordered
}

fn sanitize_output_stem(stem: &str) -> String {
    let cleaned: String = stem
        .trim()
        .chars()
        .map(|c| {
            if matches!(c, '<' | '>' | ':' | '"' | '/' | '\\' | '|' | '?' | '*') || c.is_control() {
                '_'
            } else {
                c
            }
        })
        .collect();
    let trimmed = cleaned.trim().trim_matches('.');
    if trimmed.is_empty() {
        "合并文档".to_string()
    } else {
        trimmed.chars().take(100).collect()
    }
}

impl LiveCharkleEngine {
    // =========================================================================
    // 0. Idempotent Split-Stack Self-Healing & Primary Version Resolution
    // =========================================================================

    /// Once per engine lifetime, heals any version stack split across Inbox (`folder_id == None`)
    /// and a real existing folder so ghost Inbox items never linger.
    pub fn heal_split_version_stacks_if_needed(&self) {
        if self
            .version_stacks_healed
            .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
            .is_err()
        {
            return;
        }

        let Ok(stacked) = self.db.fetch_stacked_assets() else {
            return;
        };
        if stacked.is_empty() {
            return;
        }
        let Ok(folders) = self.db.fetch_folders() else {
            return;
        };
        let valid_folder_ids: HashSet<Uuid> = folders.into_iter().map(|f| f.id).collect();
        if valid_folder_ids.is_empty() {
            return;
        }

        let mut by_group: HashMap<Uuid, Vec<AssetRecord>> = HashMap::new();
        for asset in stacked {
            if let Some(gid) = asset.version_group_id() {
                by_group.entry(gid).or_default().push(asset);
            }
        }

        let mut healed_any = false;
        for (_, members) in by_group {
            let has_inbox = members.iter().any(|a| a.folder_id.is_none());
            if !has_inbox {
                continue;
            }
            let valid_active: Vec<AssetRecord> = members
                .iter()
                .filter(|a| {
                    !a.is_trashed
                        && a.folder_id
                            .is_some_and(|fid| valid_folder_ids.contains(&fid))
                })
                .cloned()
                .collect();
            let valid_any: Vec<AssetRecord> = members
                .iter()
                .filter(|a| {
                    a.folder_id
                        .is_some_and(|fid| valid_folder_ids.contains(&fid))
                })
                .cloned()
                .collect();
            let target_folder = AssetVersionStackMetadata::resolve_primary_asset(&valid_active)
                .and_then(|a| a.folder_id)
                .or_else(|| {
                    AssetVersionStackMetadata::resolve_primary_asset(&valid_any)
                        .and_then(|a| a.folder_id)
                });
            let Some(authoritative_fid) = target_folder else {
                continue;
            };
            for mut member in members {
                if member.folder_id.is_none() {
                    member.folder_id = Some(authoritative_fid);
                    if self.db.save_asset_locally(&member, true).is_ok() {
                        healed_any = true;
                    }
                }
            }
        }
        if healed_any {
            self.emit(EngineEvent::LibraryChanged);
        }
    }

    /// Resolves the canonical Primary Version for `asset_id` when it belongs to a version stack.
    pub fn resolve_primary_stack_asset(&self, asset_id: Uuid) -> CoreResult<Option<AssetRecord>> {
        let Some(asset) = self.db.asset(asset_id)? else {
            return Ok(None);
        };
        let Some(gid) = asset.version_group_id() else {
            return Ok(Some(asset));
        };
        let siblings = self.db.fetch_version_stack_siblings(gid)?;
        let active_siblings: Vec<AssetRecord> = siblings
            .iter()
            .filter(|a| a.is_trashed == asset.is_trashed)
            .cloned()
            .collect();
        let pool = if active_siblings.is_empty() {
            &siblings
        } else {
            &active_siblings
        };
        Ok(AssetVersionStackMetadata::resolve_primary_asset(pool).or(Some(asset)))
    }

    // =========================================================================
    // 1. Version Stack Candidate Detection (< 150ms)
    // =========================================================================

    pub async fn detect_version_stack_candidate_for_path(
        &self,
        file_path: &Path,
        target_folder_id: Option<Uuid>,
    ) -> CoreResult<Option<VersionStackCandidate>> {
        let file_name = file_path.file_name().and_then(|n| n.to_str()).unwrap_or("");
        let ext = file_path.extension().and_then(|e| e.to_str()).unwrap_or("");
        let kind = MediaKind::detect(ext, None);
        let stem = VersionStemNormalizer::normalize(file_name);

        let mut simhash64 = 0i64;
        let mut word_count = 0i32;
        let mut internal_editor = None;

        if kind == MediaKind::Document {
            if let Ok(meta) = std::fs::metadata(file_path) {
                if meta.len() > 0 && meta.len() <= 32 * 1024 * 1024 {
                    if let Ok(parsed) = parse_document_file(
                        file_path,
                        Uuid::nil(),
                        Some(&stem.clean_display_title),
                        Some(self.media.legacy_document_provider()),
                    )
                    .await
                    {
                        simhash64 = parsed.simhash64;
                        word_count = parsed.payload.word_count;
                        internal_editor = parsed.payload.author_or_editor;
                    }
                }
            }
        }

        self.match_version_stack_candidate(
            &stem,
            kind,
            simhash64,
            word_count,
            internal_editor.as_deref(),
            None,
            target_folder_id,
        )
    }

    pub async fn detect_version_stack_candidate_for_asset(
        &self,
        asset_id: Uuid,
    ) -> CoreResult<Option<VersionStackCandidate>> {
        let Some(asset) = self.db.asset(asset_id)? else {
            return Ok(None);
        };
        if asset.is_trashed {
            return Ok(None);
        }
        let stem_from_name = VersionStemNormalizer::normalize(&asset.file_name);
        let stem_from_title = VersionStemNormalizer::normalize(&asset.title);
        let effective_stem = if stem_from_name.canonical_stem.is_empty() {
            stem_from_title.clone()
        } else {
            stem_from_name
        };

        let mut simhash64 = 0i64;
        let mut word_count = asset
            .rich_metadata
            .as_ref()
            .and_then(|m| m.document.as_ref())
            .map_or(0, |d| d.word_count);
        let mut internal_editor = None;

        if asset.media_kind == MediaKind::Document {
            if let Some((payload, sh)) = self
                .db
                .cached_structured_document(asset.id, &asset.content_hash)?
            {
                simhash64 = sh;
                word_count = word_count.max(payload.word_count);
                internal_editor = payload.author_or_editor;
            } else if let Some(orig) = self.cached_original_path(&asset) {
                if let Ok(parsed) = parse_document_file(
                    &orig,
                    asset.id,
                    Some(&asset.title),
                    Some(self.media.legacy_document_provider()),
                )
                .await
                {
                    simhash64 = parsed.simhash64;
                    word_count = word_count.max(parsed.payload.word_count);
                    internal_editor = parsed.payload.author_or_editor.clone();
                    let _ = self.db.upsert_document_content_cache(
                        asset.id,
                        &asset.content_hash,
                        &parsed.payload,
                        parsed.simhash64,
                    );
                }
            }
        }

        let preferred_editor = stem_from_title.suggested_editor_name.or(internal_editor);
        self.match_version_stack_candidate(
            &effective_stem,
            asset.media_kind,
            simhash64,
            word_count,
            preferred_editor.as_deref(),
            Some(asset.id),
            asset.folder_id,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn match_version_stack_candidate(
        &self,
        incoming_stem: &NormalizedVersionStem,
        incoming_kind: MediaKind,
        incoming_simhash: i64,
        incoming_word_count: i32,
        internal_editor: Option<&str>,
        excluding_asset_id: Option<Uuid>,
        preferred_folder_id: Option<Uuid>,
    ) -> CoreResult<Option<VersionStackCandidate>> {
        let all_assets = self.db.fetch_assets(
            &FilterCriteria {
                include_trashed: false,
                ..FilterCriteria::default()
            },
            None,
        )?;
        let excluded_group = excluding_asset_id.and_then(|ex_id| {
            all_assets
                .iter()
                .find(|a| a.id == ex_id)
                .and_then(AssetRecord::version_group_id)
        });
        let simhashes_by_id = if incoming_kind == MediaKind::Document && incoming_simhash != 0 {
            self.db.document_simhashes(excluding_asset_id)?
        } else {
            HashMap::new()
        };

        let mut groups: HashMap<Uuid, Vec<AssetRecord>> = HashMap::new();
        for asset in all_assets {
            if excluding_asset_id == Some(asset.id) {
                continue;
            }
            if let (Some(ex_gid), Some(a_gid)) = (excluded_group, asset.version_group_id()) {
                if ex_gid == a_gid {
                    continue;
                }
            }
            if !are_media_kinds_stack_compatible(incoming_kind, asset.media_kind) {
                continue;
            }
            let key = asset.version_group_id().unwrap_or(asset.id);
            groups.entry(key).or_default().push(asset);
        }

        struct ScoredCandidate {
            candidate: VersionStackCandidate,
            folder_bonus: i32,
            recency: DateTime<Utc>,
        }

        let mut best: Option<ScoredCandidate> = None;
        let can_use_simhash = incoming_kind == MediaKind::Document
            && incoming_simhash != 0
            && incoming_word_count >= 12;
        let clean_incoming_stem = &incoming_stem.canonical_stem;

        for (_, members) in groups {
            let Some(primary) = AssetVersionStackMetadata::resolve_primary_asset(&members) else {
                continue;
            };
            let existing_group_id = members.iter().find_map(AssetRecord::version_group_id);
            let max_ver = members
                .iter()
                .map(|m| m.version_stack().map_or(1, |s| s.version_number))
                .max()
                .unwrap_or(1);

            let mut stem_matched = false;
            if clean_incoming_stem.chars().count() >= 2 {
                for member in &members {
                    let s1 = VersionStemNormalizer::normalize(&member.file_name).canonical_stem;
                    let s2 = VersionStemNormalizer::normalize(&member.title).canonical_stem;
                    if s1 == *clean_incoming_stem || s2 == *clean_incoming_stem {
                        stem_matched = true;
                        break;
                    }
                }
            }

            let mut best_sim = 0.0f64;
            if can_use_simhash {
                for member in &members {
                    if let Some(&sh) = simhashes_by_id.get(&member.id) {
                        best_sim = best_sim.max(DocumentSimHash::similarity(incoming_simhash, sh));
                    }
                }
            }
            let sim_matched = can_use_simhash && best_sim >= 0.45;
            if !stem_matched && !sim_matched {
                continue;
            }

            let (reason, score) = if stem_matched && sim_matched {
                (
                    VersionStackMatchReason::StemAndSimHash,
                    (0.92 + best_sim * 0.08).min(1.0),
                )
            } else if stem_matched {
                (VersionStackMatchReason::ExactStem, 0.90)
            } else {
                (VersionStackMatchReason::ContentSimHash, best_sim)
            };

            let editor = non_empty_trimmed(incoming_stem.suggested_editor_name.as_deref())
                .or_else(|| non_empty_trimmed(internal_editor));
            let next_ver = (max_ver + 1).max(2);
            let label = editor
                .as_ref()
                .map(|e| format!("v{next_ver} · {e}"))
                .unwrap_or_else(|| format!("v{next_ver}"));
            let target_folder = members
                .iter()
                .find_map(|m| m.folder_id)
                .or(preferred_folder_id);
            let display_base_title =
                VersionStemNormalizer::normalize(&primary.title).clean_display_title;
            let target_title = if display_base_title.is_empty() {
                primary.title.clone()
            } else {
                display_base_title
            };

            let candidate = VersionStackCandidate {
                target_group_id: existing_group_id.unwrap_or(primary.id),
                target_asset_id: primary.id,
                target_title,
                target_folder_id: target_folder,
                next_version_number: next_ver,
                suggested_editor_name: editor,
                suggested_version_label: Some(label),
                normalized_stem: clean_incoming_stem.clone(),
                similarity_score: score,
                match_reason: reason,
                existing_stack_exists: existing_group_id.is_some(),
            };

            let folder_bonus =
                i32::from(preferred_folder_id.is_some() && target_folder == preferred_folder_id);
            let recency = members
                .iter()
                .map(|m| m.updated_at)
                .max()
                .unwrap_or(primary.updated_at);
            let scored = ScoredCandidate {
                candidate,
                folder_bonus,
                recency,
            };

            let replace = match &best {
                None => true,
                Some(cur) => {
                    if scored.candidate.similarity_score > cur.candidate.similarity_score + 0.02 {
                        true
                    } else if (scored.candidate.similarity_score - cur.candidate.similarity_score)
                        .abs()
                        <= 0.02
                    {
                        if scored.folder_bonus != cur.folder_bonus {
                            scored.folder_bonus > cur.folder_bonus
                        } else {
                            scored.recency > cur.recency
                        }
                    } else {
                        false
                    }
                }
            };
            if replace {
                best = Some(scored);
            }
        }

        Ok(best.map(|b| b.candidate))
    }

    // =========================================================================
    // 2. Version Stack Mutations (`join`, `create`, `setPrimary`, `unstack`, `updateMeta`)
    // =========================================================================

    pub async fn manage_version_stack(
        &self,
        mutation: VersionStackMutation,
    ) -> CoreResult<Vec<AssetRecord>> {
        let updated = match mutation.action {
            VersionStackAction::Join => self.execute_join_version_stack(mutation).await?,
            VersionStackAction::Create => self.execute_create_version_stack(mutation).await?,
            VersionStackAction::SetPrimary => self.execute_set_primary_version(mutation)?,
            VersionStackAction::Unstack => self.execute_unstack_assets(mutation)?,
            VersionStackAction::UpdateMeta => self.execute_update_version_meta(mutation)?,
        };
        if !updated.is_empty() {
            self.emit(EngineEvent::LibraryChanged);
        }
        Ok(updated)
    }

    async fn execute_join_version_stack(
        &self,
        mutation: VersionStackMutation,
    ) -> CoreResult<Vec<AssetRecord>> {
        let target_key = mutation.target_asset_or_group_id.ok_or_else(|| {
            CoreError::InvalidPayload("缺少目标历史版本或目标素材 ID。".to_string())
        })?;
        let joining_ids: Vec<Uuid> = deduplicated_uuids(&mutation.asset_ids)
            .into_iter()
            .filter(|&id| id != target_key)
            .collect();
        if joining_ids.is_empty() {
            return Ok(self.db.asset(target_key)?.into_iter().collect());
        }

        let all_assets = self.db.fetch_assets(
            &FilterCriteria {
                include_trashed: true,
                ..FilterCriteria::default()
            },
            None,
        )?;
        let joining_set: HashSet<Uuid> = joining_ids.iter().copied().collect();
        let mut existing_members: Vec<AssetRecord> = all_assets
            .iter()
            .filter(|a| {
                !joining_set.contains(&a.id)
                    && (a.version_group_id() == Some(target_key) || a.id == target_key)
            })
            .cloned()
            .collect();
        if let Some(discovered_group) = existing_members
            .iter()
            .find_map(AssetRecord::version_group_id)
        {
            existing_members = all_assets
                .iter()
                .filter(|a| {
                    !joining_set.contains(&a.id) && a.version_group_id() == Some(discovered_group)
                })
                .cloned()
                .collect();
        }
        if existing_members.is_empty() {
            return Err(CoreError::NotFound(format_swift_uuid(&target_key)));
        }

        let group_id = existing_members
            .iter()
            .find_map(AssetRecord::version_group_id)
            .unwrap_or_else(Uuid::new_v4);
        let ordered_existing = AssetVersionStackMetadata::sorted_versions(&existing_members);
        let mut previous_tip = ordered_existing
            .last()
            .cloned()
            .ok_or_else(|| CoreError::NotFound(format_swift_uuid(&target_key)))?;
        let max_version = ordered_existing
            .iter()
            .map(|a| a.version_stack().map_or(1, |s| s.version_number))
            .max()
            .unwrap_or(1);

        let mut joining_assets = Vec::new();
        let mut computed_diff_by_id: HashMap<Uuid, DocumentDiffSummary> = HashMap::new();
        let mut inferred_editor_by_id: HashMap<Uuid, String> = HashMap::new();
        for &join_id in &joining_ids {
            let Some(join_asset) = self.db.asset(join_id)? else {
                continue;
            };
            if join_asset.media_kind == MediaKind::Document
                && previous_tip.media_kind == MediaKind::Document
            {
                if let Ok(report) = self
                    .compare_document_versions(previous_tip.id, join_asset.id, None, None, false)
                    .await
                {
                    computed_diff_by_id.insert(join_id, report.summary);
                }
            }
            if non_empty_trimmed(mutation.editor_name.as_deref()).is_none() {
                if let Some(stem_ed) =
                    VersionStemNormalizer::normalize(&join_asset.file_name).suggested_editor_name
                {
                    inferred_editor_by_id.insert(join_id, stem_ed);
                } else if join_asset.media_kind == MediaKind::Document {
                    if let Ok(payload) = self.read_structured_document(join_asset.id).await {
                        if let Some(doc_ed) = non_empty_trimmed(payload.author_or_editor.as_deref())
                        {
                            inferred_editor_by_id.insert(join_id, doc_ed);
                        }
                    }
                }
            }
            previous_tip = join_asset.clone();
            joining_assets.push(join_asset);
        }

        let unified_folder_id = if mutation.adopt_target_folder {
            ordered_existing
                .iter()
                .find_map(|a| a.folder_id)
                .or_else(|| joining_assets.iter().find_map(|a| a.folder_id))
        } else {
            None
        };

        let mut saved_members = Vec::new();
        let should_clear_pins = mutation.pin_as_primary;
        let mut running_max = max_version;

        for existing in &ordered_existing {
            let Some(mut latest) = self.db.asset(existing.id)? else {
                continue;
            };
            let mut rich = latest.rich_metadata.clone().unwrap_or_default();
            let mut changed = false;
            if mutation.adopt_target_folder {
                if let Some(ufid) = unified_folder_id {
                    if latest.folder_id != Some(ufid) {
                        latest.folder_id = Some(ufid);
                        changed = true;
                    }
                }
            }
            if let Some(ref mut stack) = rich.version_stack {
                if should_clear_pins && stack.is_pinned_primary {
                    stack.is_pinned_primary = false;
                    changed = true;
                }
            } else {
                let stem_info = VersionStemNormalizer::normalize(&latest.file_name);
                rich.version_stack = Some(AssetVersionStackMetadata {
                    group_id,
                    version_number: 1,
                    parent_asset_id: None,
                    version_label: Some("v1".to_string()),
                    editor_name: stem_info.suggested_editor_name,
                    change_note: None,
                    is_pinned_primary: false,
                });
                changed = true;
            }
            if changed {
                latest.rich_metadata = Some(rich);
                saved_members.push(self.db.save_asset_locally(&latest, true)?);
            } else {
                saved_members.push(latest);
            }
        }

        let mut parent_id = saved_members.last().map(|a| a.id);
        let last_join_idx = joining_ids.len().saturating_sub(1);
        for (idx, &join_id) in joining_ids.iter().enumerate() {
            let Some(mut joining) = self.db.asset(join_id)? else {
                continue;
            };
            running_max += 1;
            if mutation.adopt_target_folder {
                if let Some(ufid) = unified_folder_id {
                    if joining.folder_id != Some(ufid) {
                        joining.folder_id = Some(ufid);
                    }
                }
            }
            let editor = non_empty_trimmed(mutation.editor_name.as_deref())
                .or_else(|| inferred_editor_by_id.get(&join_id).cloned());
            let note = non_empty_trimmed(mutation.change_note.as_deref());
            let custom_label = non_empty_trimmed(mutation.version_label.as_deref());
            let pin_this = mutation.pin_as_primary && idx == last_join_idx;

            let mut rich = joining.rich_metadata.clone().unwrap_or_default();
            rich.version_stack = Some(AssetVersionStackMetadata {
                group_id,
                version_number: running_max,
                parent_asset_id: parent_id,
                version_label: custom_label,
                editor_name: editor,
                change_note: note,
                is_pinned_primary: pin_this,
            });
            if let Some(diff_summary) = computed_diff_by_id.get(&join_id).cloned() {
                let ext = Path::new(&joining.file_name)
                    .extension()
                    .and_then(|e| e.to_str())
                    .unwrap_or("");
                let mut doc_meta = rich.document.unwrap_or_else(|| DocumentRichMetadata {
                    format_family: DocumentFormatFamily::detect(ext).raw_value().to_string(),
                    word_count: 0,
                    page_count: 1,
                    sheet_names: Vec::new(),
                    has_native_revisions: false,
                    has_text_layer: true,
                    diff_summary: None,
                });
                doc_meta.diff_summary = Some(diff_summary);
                rich.document = Some(doc_meta);
            }
            joining.rich_metadata = Some(rich);
            let saved = self.db.save_asset_locally(&joining, true)?;
            parent_id = Some(saved.id);
            saved_members.push(saved);
        }

        Ok(AssetVersionStackMetadata::sorted_versions(&saved_members))
    }

    async fn execute_create_version_stack(
        &self,
        mutation: VersionStackMutation,
    ) -> CoreResult<Vec<AssetRecord>> {
        let unique_ids = deduplicated_uuids(&mutation.asset_ids);
        if unique_ids.is_empty() {
            return Ok(Vec::new());
        }
        let fetched = self.db.fetch_assets_by_ids(&unique_ids)?;
        if fetched.is_empty() {
            return Ok(Vec::new());
        }

        let ordered_input = order_assets_for_initial_stack(&fetched, &unique_ids);
        let group_id = Uuid::new_v4();
        let target_folder = mutation
            .primary_asset_id
            .and_then(|pid| {
                ordered_input
                    .iter()
                    .find(|a| a.id == pid)
                    .and_then(|a| a.folder_id)
            })
            .or_else(|| ordered_input.iter().find_map(|a| a.folder_id));

        let mut diffs_by_id: HashMap<Uuid, DocumentDiffSummary> = HashMap::new();
        for pair in ordered_input.windows(2) {
            let (prev, curr) = (&pair[0], &pair[1]);
            if prev.media_kind == MediaKind::Document && curr.media_kind == MediaKind::Document {
                if let Ok(report) = self
                    .compare_document_versions(prev.id, curr.id, None, None, false)
                    .await
                {
                    diffs_by_id.insert(curr.id, report.summary);
                }
            }
        }

        let mut saved = Vec::with_capacity(ordered_input.len());
        let last_idx = ordered_input.len().saturating_sub(1);
        for (idx, item) in ordered_input.iter().enumerate() {
            let Some(mut latest) = self.db.asset(item.id)? else {
                continue;
            };
            if mutation.adopt_target_folder {
                if let Some(tfid) = target_folder {
                    if latest.folder_id != Some(tfid) {
                        latest.folder_id = Some(tfid);
                    }
                }
            }
            let stem_info = VersionStemNormalizer::normalize(&latest.file_name);
            let is_last = idx == last_idx;
            let mut rich = latest.rich_metadata.clone().unwrap_or_default();
            rich.version_stack = Some(AssetVersionStackMetadata {
                group_id,
                version_number: (idx + 1) as i32,
                parent_asset_id: (idx > 0).then(|| ordered_input[idx - 1].id),
                version_label: None,
                editor_name: if is_last {
                    non_empty_trimmed(mutation.editor_name.as_deref())
                        .or(stem_info.suggested_editor_name)
                } else {
                    stem_info.suggested_editor_name
                },
                change_note: if is_last {
                    non_empty_trimmed(mutation.change_note.as_deref())
                } else {
                    None
                },
                is_pinned_primary: mutation.primary_asset_id == Some(latest.id),
            });
            if let Some(diff) = diffs_by_id.get(&latest.id).cloned() {
                let ext = Path::new(&latest.file_name)
                    .extension()
                    .and_then(|e| e.to_str())
                    .unwrap_or("");
                let mut doc_meta = rich.document.unwrap_or_else(|| DocumentRichMetadata {
                    format_family: DocumentFormatFamily::detect(ext).raw_value().to_string(),
                    word_count: 0,
                    page_count: 1,
                    sheet_names: Vec::new(),
                    has_native_revisions: false,
                    has_text_layer: true,
                    diff_summary: None,
                });
                doc_meta.diff_summary = Some(diff);
                rich.document = Some(doc_meta);
            }
            latest.rich_metadata = Some(rich);
            saved.push(self.db.save_asset_locally(&latest, true)?);
        }

        Ok(AssetVersionStackMetadata::sorted_versions(&saved))
    }

    fn execute_set_primary_version(
        &self,
        mutation: VersionStackMutation,
    ) -> CoreResult<Vec<AssetRecord>> {
        let Some(primary_id) = mutation
            .primary_asset_id
            .or_else(|| mutation.asset_ids.first().copied())
        else {
            return Ok(Vec::new());
        };
        let Some(target) = self.db.asset(primary_id)? else {
            return Ok(Vec::new());
        };
        let group_id = target.version_group_id().unwrap_or_else(Uuid::new_v4);
        let mut siblings = self.db.fetch_version_stack_siblings(group_id)?;
        if !siblings.iter().any(|s| s.id == primary_id) {
            siblings.push(target);
        }

        let mut saved = Vec::with_capacity(siblings.len());
        for sibling in siblings {
            let Some(mut latest) = self.db.asset(sibling.id)? else {
                continue;
            };
            let mut rich = latest.rich_metadata.clone().unwrap_or_default();
            let had_stack = rich.version_stack.is_some();
            let mut stack = rich.version_stack.unwrap_or(AssetVersionStackMetadata {
                group_id,
                version_number: 1,
                parent_asset_id: None,
                version_label: None,
                editor_name: None,
                change_note: None,
                is_pinned_primary: false,
            });
            let should_pin = latest.id == primary_id;
            if stack.is_pinned_primary != should_pin || !had_stack {
                stack.is_pinned_primary = should_pin;
                rich.version_stack = Some(stack);
                latest.rich_metadata = Some(rich);
                saved.push(self.db.save_asset_locally(&latest, true)?);
            } else {
                saved.push(latest);
            }
        }
        Ok(AssetVersionStackMetadata::sorted_versions(&saved))
    }

    fn execute_unstack_assets(
        &self,
        mutation: VersionStackMutation,
    ) -> CoreResult<Vec<AssetRecord>> {
        let remove_ids = deduplicated_uuids(&mutation.asset_ids);
        if remove_ids.is_empty() {
            return Ok(Vec::new());
        }
        let remove_set: HashSet<Uuid> = remove_ids.iter().copied().collect();
        let mut affected_groups: HashSet<Uuid> = HashSet::new();
        let mut out = Vec::new();

        for &id in &remove_ids {
            let Some(mut asset) = self.db.asset(id)? else {
                continue;
            };
            if let Some(gid) = asset.version_group_id() {
                affected_groups.insert(gid);
            }
            let mut rich = asset.rich_metadata.clone().unwrap_or_default();
            rich.version_stack = None;
            if let Some(ref mut doc) = rich.document {
                doc.diff_summary = None;
            }
            asset.rich_metadata = Some(rich);
            out.push(self.db.save_asset_locally(&asset, true)?);
        }

        // Clean up lone 1-item unpinned/unannotated residual stack
        for gid in affected_groups {
            let remaining: Vec<AssetRecord> = self
                .db
                .fetch_version_stack_siblings(gid)?
                .into_iter()
                .filter(|a| !remove_set.contains(&a.id))
                .collect();
            if remaining.len() == 1 {
                if let Some(mut sole) = self.db.asset(remaining[0].id)? {
                    let keep_meta = sole.version_stack().is_some_and(|s| {
                        s.is_pinned_primary || non_empty_trimmed(s.change_note.as_deref()).is_some()
                    });
                    if !keep_meta {
                        let mut rich = sole.rich_metadata.clone().unwrap_or_default();
                        rich.version_stack = None;
                        if let Some(ref mut doc) = rich.document {
                            doc.diff_summary = None;
                        }
                        sole.rich_metadata = Some(rich);
                        out.push(self.db.save_asset_locally(&sole, true)?);
                    }
                }
            }
        }

        Ok(out)
    }

    fn execute_update_version_meta(
        &self,
        mutation: VersionStackMutation,
    ) -> CoreResult<Vec<AssetRecord>> {
        let target_ids = deduplicated_uuids(&mutation.asset_ids);
        if target_ids.is_empty() {
            return Ok(Vec::new());
        }
        let mut changed_groups: HashSet<Uuid> = HashSet::new();
        let mut direct_saved = Vec::new();

        for id in target_ids {
            let Some(mut asset) = self.db.asset(id)? else {
                continue;
            };
            let mut rich = asset.rich_metadata.clone().unwrap_or_default();
            let mut stack = rich.version_stack.unwrap_or(AssetVersionStackMetadata {
                group_id: Uuid::new_v4(),
                version_number: 1,
                parent_asset_id: None,
                version_label: None,
                editor_name: None,
                change_note: None,
                is_pinned_primary: false,
            });
            if let Some(ref label) = mutation.version_label {
                stack.version_label = non_empty_trimmed(Some(label.as_str()));
            }
            if let Some(ref editor) = mutation.editor_name {
                stack.editor_name = non_empty_trimmed(Some(editor.as_str()));
            }
            if let Some(ref note) = mutation.change_note {
                stack.change_note = non_empty_trimmed(Some(note.as_str()));
            }
            changed_groups.insert(stack.group_id);
            rich.version_stack = Some(stack);
            asset.rich_metadata = Some(rich);
            direct_saved.push(self.db.save_asset_locally(&asset, true)?);
        }

        if changed_groups.len() == 1 {
            if let Some(&gid) = changed_groups.iter().next() {
                let siblings = self.db.fetch_version_stack_siblings(gid)?;
                if !siblings.is_empty() {
                    return Ok(siblings);
                }
            }
        }
        Ok(direct_saved)
    }

    // =========================================================================
    // 3. Structured Document Reader & Local Cache Hydration
    // =========================================================================

    pub async fn read_structured_document(
        &self,
        asset_id: Uuid,
    ) -> CoreResult<StructuredDocumentPayload> {
        let asset = self
            .db
            .asset(asset_id)?
            .ok_or_else(|| CoreError::NotFound(format_swift_uuid(&asset_id)))?;

        if let Some((mut cached, _)) = self
            .db
            .cached_structured_document(asset.id, &asset.content_hash)?
        {
            cached.title = asset.title.clone();
            if cached.author_or_editor.is_none() {
                cached.author_or_editor = asset.version_stack().and_then(|s| s.editor_name.clone());
            }
            return Ok(cached);
        }

        let file_path = self.original_path_or_download(asset.id).await?;
        let mut parsed = parse_document_file(
            &file_path,
            asset.id,
            Some(&asset.title),
            Some(self.media.legacy_document_provider()),
        )
        .await?;
        parsed.payload.asset_id = asset.id;
        parsed.payload.title = asset.title.clone();
        if parsed.payload.author_or_editor.is_none() {
            parsed.payload.author_or_editor =
                asset.version_stack().and_then(|s| s.editor_name.clone());
        }

        let _ = self.db.upsert_document_content_cache(
            asset.id,
            &asset.content_hash,
            &parsed.payload,
            parsed.simhash64,
        );

        // Populate `rich_metadata.document` & bounded `text_excerpt` / `ocr_text` if missing (without sync bloat)
        if let Some(mut latest) = self.db.asset(asset.id)? {
            let needs_doc_meta = latest
                .rich_metadata
                .as_ref()
                .and_then(|m| m.document.as_ref())
                .is_none();
            if needs_doc_meta {
                let mut rich = latest.rich_metadata.clone().unwrap_or_default();
                rich.document = Some(parsed.rich_metadata.clone());
                if rich.text_excerpt.is_none() && !parsed.payload.plain_text.is_empty() {
                    let excerpt: String = parsed.payload.plain_text.chars().take(1_200).collect();
                    rich.text_excerpt = Some(excerpt);
                }
                if latest.ocr_text.is_none() && !parsed.payload.plain_text.is_empty() {
                    let bounded_ocr: String =
                        parsed.payload.plain_text.chars().take(2_000).collect();
                    latest.ocr_text = Some(bounded_ocr);
                }
                latest.rich_metadata = Some(rich);
                let _ = self.db.put_asset(&latest);
            }
        }

        Ok(parsed.payload)
    }

    // =========================================================================
    // 4. Multi-Modal Document Comparison
    // =========================================================================

    pub async fn compare_document_versions(
        &self,
        base_asset_id: Uuid,
        target_asset_id: Uuid,
        sheet_name: Option<&str>,
        primary_key_col: Option<usize>,
        use_ocr_if_scanned: bool,
    ) -> CoreResult<DocumentComparisonReport> {
        let base_payload = self.read_structured_document(base_asset_id).await?;
        let target_payload = self.read_structured_document(target_asset_id).await?;
        // Note: PDF page OCR can be triggered by UI rendering pages via pdfjs-dist or WinRT OCR;
        // retain flag cleanly for scanned-PDF callers.
        let used_ocr = use_ocr_if_scanned
            && (!base_payload.has_text_layer || !target_payload.has_text_layer)
            && false;
        Ok(compare_documents(
            &base_payload,
            &target_payload,
            sheet_name,
            primary_key_col,
            used_ocr,
        ))
    }

    // =========================================================================
    // 5. Scheme B Safe 2-Way Document Synthesis (`vN+1`)
    // =========================================================================

    pub async fn synthesize_document_version(
        &self,
        base_asset_id: Uuid,
        target_asset_id: Uuid,
        prefer_target_as_template: bool,
        decisions: &[DocumentMergeDecision],
        editor_name: Option<&str>,
        change_note: Option<&str>,
    ) -> CoreResult<SynthesizeDocumentResult> {
        let base_asset = self
            .db
            .asset(base_asset_id)?
            .ok_or_else(|| CoreError::NotFound(format_swift_uuid(&base_asset_id)))?;
        let target_asset = self
            .db
            .asset(target_asset_id)?
            .ok_or_else(|| CoreError::NotFound(format_swift_uuid(&target_asset_id)))?;

        let report = self
            .compare_document_versions(base_asset_id, target_asset_id, None, None, false)
            .await?;
        if !report.can_synthesize_two_way {
            return Err(CoreError::InvalidOperation(
                report
                    .synthesis_unavailable_reason
                    .unwrap_or_else(|| "当前格式不支持双向合并".to_string()),
            ));
        }

        let base_path = self.original_path_or_download(base_asset_id).await?;
        let target_path = self.original_path_or_download(target_asset_id).await?;

        // Determine stack group & next version number
        let existing_group_id = target_asset
            .version_group_id()
            .or_else(|| base_asset.version_group_id());
        let existing_siblings = if let Some(gid) = existing_group_id {
            self.db.fetch_version_stack_siblings(gid)?
        } else {
            vec![base_asset.clone(), target_asset.clone()]
        };
        let next_v = existing_siblings
            .iter()
            .map(|a| a.version_stack().map_or(1, |s| s.version_number))
            .max()
            .unwrap_or(1)
            .max(existing_siblings.len() as i32)
            + 1;

        let ext = Path::new(&target_asset.file_name)
            .extension()
            .and_then(|e| e.to_str())
            .filter(|s| !s.is_empty())
            .unwrap_or("txt");
        let clean_stem = sanitize_output_stem(
            &VersionStemNormalizer::normalize(&target_asset.title).clean_display_title,
        );
        let staging_dir = self
            .media
            .staging
            .join(format!("merge-{}", Uuid::new_v4().simple()));
        std::fs::create_dir_all(&staging_dir)?;
        let out_file_name = format!("{clean_stem}_v{next_v}.{ext}");
        let staging_out_path = staging_dir.join(&out_file_name);

        let synth_res = synthesize_merged_document_file(
            &base_path,
            &target_path,
            &report,
            prefer_target_as_template,
            decisions,
            &staging_out_path,
        );
        if let Err(err) = synth_res {
            let _ = std::fs::remove_dir_all(&staging_dir);
            return Err(err);
        }

        let folder_id = target_asset.folder_id.or(base_asset.folder_id);
        let ingest_report = self
            .ingest_local_paths(vec![staging_out_path.clone()], folder_id, None)
            .await;
        let _ = std::fs::remove_dir_all(&staging_dir);

        let ingest_report = ingest_report?;
        let mut created = ingest_report
            .assets
            .into_iter()
            .next()
            .ok_or_else(|| CoreError::Media("合并后的新版本未能成功导入素材库".to_string()))?;

        // Keep asset title clean without accumulating `_vN` suffixes
        let display_title =
            VersionStemNormalizer::normalize(&target_asset.title).clean_display_title;
        if !display_title.is_empty() && created.title != display_title {
            created.title = display_title;
            created = self.db.save_asset_locally(&created, false)?;
        }

        // Ensure base + target are stacked if neither had a groupID yet, then join created as pinned Primary `vN+1`
        let target_for_join = if let Some(gid) = existing_group_id {
            gid
        } else {
            let created_stack = self
                .manage_version_stack(VersionStackMutation::create(
                    vec![base_asset.id, target_asset.id],
                    None,
                    None,
                    None,
                ))
                .await?;
            created_stack
                .first()
                .and_then(AssetRecord::version_group_id)
                .unwrap_or(target_asset.id)
        };

        // Leave `change_note` as `None` when left blank (zero boilerplate!)
        let clean_editor = non_empty_trimmed(editor_name);
        let clean_note = non_empty_trimmed(change_note);

        let updated_stack = self
            .manage_version_stack(VersionStackMutation::join(
                created.id,
                target_for_join,
                clean_editor,
                clean_note,
                None,
                true,
                true,
            ))
            .await?;

        let final_created = updated_stack
            .iter()
            .find(|a| a.id == created.id)
            .cloned()
            .unwrap_or(created);

        Ok(SynthesizeDocumentResult {
            created_asset: final_created,
            updated_stack_assets: updated_stack,
        })
    }
}
