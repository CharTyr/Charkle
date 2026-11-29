//! End-to-end integration tests for Windows File & Document Version Management:
//! - Swift wire codec round-trip for `AssetVersionStackMetadata`, `DocumentRichMetadata`, `DocumentDiffSummary`
//! - Multi-format structured parsing (`.docx`, `.xlsx`, `.pptx`, `.md`, `GB18030` `.txt`) + SQLite cache + FTS5/Pinyin
//! - Version stack lifecycle (`create`, `join`, `setPrimary` anti-override, `updateMeta`, `unstack`),
//!   stack-folded `inbox_count`, stack-wide folder/trash propagation, and self-healing
//! - Multi-modal diff (Date-first High-Risk Radar, Move detection, Excel PK row insertion + formula diff)
//! - Scheme B surgical `.docx` 2-Way merge preserving non-document ZIP entries & XML formatting

use std::io::Write;
use std::path::Path;

use charkle_core::engine::LiveCharkleEngine;
use charkle_core::media::{compare_documents, DocumentSimHash, VersionStemNormalizer};
use charkle_core::models::core::{
    AssetBatchPatch, AssetRecord, AssetRichMetadata, AssetVersionStackMetadata,
    DocumentDiffSummary, DocumentRichMetadata, FilterCriteria, FolderAssignment, GalleryLayoutMode,
    MediaKind,
};
use charkle_core::models::document::{
    DocumentDiffChangeKind, DocumentMergeChoice, DocumentMergeDecision, VersionStackAction,
    VersionStackMutation,
};
use charkle_core::models::media::CaptureInput;
use charkle_core::wire::swift_codec::format_swift_uuid;
use tempfile::tempdir;
use uuid::Uuid;
use zip::write::SimpleFileOptions;
use zip::ZipWriter;

fn build_minimal_docx(paragraphs: &[&str], extra_media_bytes: Option<&[u8]>) -> Vec<u8> {
    let mut cursor = std::io::Cursor::new(Vec::new());
    {
        let mut zw = ZipWriter::new(&mut cursor);
        let opts = SimpleFileOptions::default();

        zw.start_file("[Content_Types].xml", opts).unwrap();
        zw.write_all(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
  <Override PartName="/word/comments.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.comments+xml"/>
</Types>"#
                .as_bytes(),
        )
        .unwrap();

        zw.start_file("_rels/.rels", opts).unwrap();
        zw.write_all(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
</Relationships>"#
                .as_bytes(),
        )
        .unwrap();

        let mut body = String::new();
        for (i, text) in paragraphs.iter().enumerate() {
            let escaped = text
                .replace('&', "&amp;")
                .replace('<', "&lt;")
                .replace('>', "&gt;");
            if i == 0 {
                body.push_str(&format!(
                    r#"<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:rPr><w:b/></w:rPr><w:t>{escaped}</w:t></w:r></w:p>"#
                ));
            } else {
                body.push_str(&format!(
                    r#"<w:p><w:pPr><w:jc w:val="left"/></w:pPr><w:r><w:rPr><w:sz w:val="22"/></w:rPr><w:t>{escaped}</w:t></w:r></w:p>"#
                ));
            }
        }
        let doc_xml = format!(
            r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:body>{body}<w:sectPr/></w:body>
</w:document>"#
        );
        zw.start_file("word/document.xml", opts).unwrap();
        zw.write_all(doc_xml.as_bytes()).unwrap();

        zw.start_file("word/comments.xml", opts).unwrap();
        zw.write_all(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<w:comments xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:comment w:id="1" w:author="法务部" w:date="2026-11-28T10:00:00Z">
    <w:p><w:r><w:t>请确认最终验收日期与尾款金额。</w:t></w:r></w:p>
  </w:comment>
</w:comments>"#
                .as_bytes(),
        )
        .unwrap();

        if let Some(media) = extra_media_bytes {
            zw.start_file("word/media/logo.bin", opts).unwrap();
            zw.write_all(media).unwrap();
        }
        zw.finish().unwrap();
    }
    cursor.into_inner()
}

fn build_minimal_xlsx(rows: &[(&str, &str, Option<&str>)]) -> Vec<u8> {
    let mut cursor = std::io::Cursor::new(Vec::new());
    {
        let mut zw = ZipWriter::new(&mut cursor);
        let opts = SimpleFileOptions::default();

        zw.start_file("xl/workbook.xml", opts).unwrap();
        zw.write_all(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
          xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets>
    <sheet name="报价明细" sheetId="1" r:id="rId1"/>
  </sheets>
</workbook>"#
                .as_bytes(),
        )
        .unwrap();

        zw.start_file("xl/_rels/workbook.xml.rels", opts).unwrap();
        zw.write_all(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
</Relationships>"#
                .as_bytes(),
        )
        .unwrap();

        let mut sheet_rows = String::from(
            r#"<row r="1"><c r="A1" t="inlineStr"><is><t>SKU</t></is></c><c r="B1" t="inlineStr"><is><t>单价</t></is></c></row>"#,
        );
        for (idx, (sku, price, formula)) in rows.iter().enumerate() {
            let r = idx + 2;
            let b_cell = if let Some(f) = formula {
                format!(r#"<c r="B{r}"><f>{f}</f><v>{price}</v></c>"#)
            } else {
                format!(r#"<c r="B{r}"><v>{price}</v></c>"#)
            };
            sheet_rows.push_str(&format!(
                r#"<row r="{r}"><c r="A{r}" t="inlineStr"><is><t>{sku}</t></is></c>{b_cell}</row>"#
            ));
        }

        let sheet_xml = format!(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetData>{sheet_rows}</sheetData>
</worksheet>"#
        );
        zw.start_file("xl/worksheets/sheet1.xml", opts).unwrap();
        zw.write_all(sheet_xml.as_bytes()).unwrap();
        zw.finish().unwrap();
    }
    cursor.into_inner()
}

fn build_minimal_pptx(slides: &[&str]) -> Vec<u8> {
    let mut cursor = std::io::Cursor::new(Vec::new());
    {
        let mut zw = ZipWriter::new(&mut cursor);
        let opts = SimpleFileOptions::default();
        for (idx, text) in slides.iter().enumerate() {
            let n = idx + 1;
            zw.start_file(format!("ppt/slides/slide{n}.xml"), opts)
                .unwrap();
            let xml = format!(
                r#"<?xml version="1.0" encoding="UTF-8"?>
<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
       xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
  <p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>{text}</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld>
</p:sld>"#
            );
            zw.write_all(xml.as_bytes()).unwrap();
        }
        zw.finish().unwrap();
    }
    cursor.into_inner()
}

fn write_file(dir: &Path, name: &str, bytes: &[u8]) -> std::path::PathBuf {
    let path = dir.join(name);
    std::fs::write(&path, bytes).unwrap();
    path
}

#[test]
fn wire_codec_round_trip_version_stack_and_document_metadata() {
    let group_id = Uuid::parse_str("550E8400-E29B-41D4-A716-4466554400AA").unwrap();
    let parent_id = Uuid::parse_str("550E8400-E29B-41D4-A716-4466554400BB").unwrap();

    let summary = DocumentDiffSummary {
        compared_to_asset_id: parent_id,
        added_blocks: 2,
        removed_blocks: 1,
        modified_blocks: 3,
        moved_blocks: 1,
        high_risk_number_changes: 2,
        high_risk_date_changes: 1,
        // Intentionally pass 4 buckets to verify normalization to exact 12 buckets
        minimap_buckets: vec![0, 1, 2, 3],
    };

    let mut asset = AssetRecord::new("年度合作协议", "年度合作协议_v2.docx");
    asset.content_hash = "hash-doc-v2".to_string();
    asset.media_kind = MediaKind::Document;
    asset.mime_type =
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document".to_string();
    asset.file_size_bytes = 2048;
    asset.rich_metadata = Some(AssetRichMetadata {
        version_stack: Some(AssetVersionStackMetadata {
            group_id,
            version_number: 2,
            parent_asset_id: Some(parent_id),
            version_label: Some("法务修订".to_string()),
            editor_name: Some("张三".to_string()),
            change_note: Some("更新付款节点与验收日期".to_string()),
            is_pinned_primary: true,
        }),
        document: Some(DocumentRichMetadata {
            format_family: "docx".to_string(),
            page_count: 6,
            word_count: 3200,
            sheet_names: vec![],
            has_native_revisions: false,
            has_text_layer: true,
            diff_summary: Some(summary),
        }),
        ..AssetRichMetadata::default()
    });

    let encoded = serde_json::to_string(&asset).unwrap();
    assert!(encoded.contains("\"groupID\":\"550E8400-E29B-41D4-A716-4466554400AA\""));
    assert!(encoded.contains("\"parentAssetID\":\"550E8400-E29B-41D4-A716-4466554400BB\""));
    assert!(encoded.contains("\"isPinnedPrimary\":true"));

    let decoded: AssetRecord = serde_json::from_str(&encoded).unwrap();
    let stack = decoded.version_stack().expect("versionStack preserved");
    assert_eq!(stack.group_id, group_id);
    assert_eq!(stack.version_number, 2);
    assert!(stack.is_pinned_primary);

    let doc = decoded
        .rich_metadata
        .as_ref()
        .and_then(|m| m.document.as_ref())
        .expect("document metadata preserved");
    let diff = doc.diff_summary.as_ref().expect("diffSummary preserved");
    assert_eq!(diff.minimap_buckets.len(), 12);
    assert_eq!(diff.total_changed_blocks(), 7);
    assert_eq!(diff.total_high_risk_changes(), 3);

    // CompactList layout mode wire compatibility
    assert_eq!(
        serde_json::to_string(&GalleryLayoutMode::CompactList).unwrap(),
        "\"compactList\""
    );
    // AssetBatchPatch defaults to propagating folder/trash mutations across stack siblings
    assert!(AssetBatchPatch::default().propagate_to_version_stack);
}

#[tokio::test]
async fn structured_parsing_cache_fts_and_gb18030_round_trip() {
    let tmp = tempdir().unwrap();
    let files_dir = tmp.path().join("fixtures");
    std::fs::create_dir_all(&files_dir).unwrap();
    let engine = LiveCharkleEngine::open(tmp.path().join("lib")).unwrap();

    // 1. DOCX with comments + heading
    let docx_path = write_file(
        &files_dir,
        "架构评审纪要_v1.docx",
        &build_minimal_docx(&["架构评审纪要", "系统目标延迟控制在 120ms 以内。"], None),
    );
    // 2. XLSX with sheet + formula
    let xlsx_path = write_file(
        &files_dir,
        "季度报价表.xlsx",
        &build_minimal_xlsx(&[
            ("SKU-101", "1200", None),
            ("TOTAL", "1200", Some("SUM(B2:B2)")),
        ]),
    );
    // 3. PPTX with 2 slides
    let pptx_path = write_file(
        &files_dir,
        "产品路线图.pptx",
        &build_minimal_pptx(&["第一页：核心版本管理能力", "第二页：多端同步架构"]),
    );
    // 4. GB18030-encoded legacy Chinese TXT
    let (gb_bytes, _, _) = encoding_rs::GB18030
        .encode("风控审计条款：单笔额度上限为五万元整。\r\n第二条：双人复核生效。");
    let txt_path = write_file(&files_dir, "风控说明.txt", &gb_bytes);

    let ingested = engine
        .ingest(
            vec![
                CaptureInput::FilePath(docx_path),
                CaptureInput::FilePath(xlsx_path),
                CaptureInput::FilePath(pptx_path),
                CaptureInput::FilePath(txt_path),
            ],
            None,
            None,
        )
        .await
        .unwrap();
    assert_eq!(ingested.len(), 4);

    let sync_ops_before = engine
        .database()
        .pending_ops::<serde_json::Value>(1000)
        .unwrap()
        .len();

    let docx_payload = engine
        .read_structured_document(ingested[0].id)
        .await
        .unwrap();
    assert_eq!(docx_payload.format_family, "docx");
    assert!(docx_payload.plain_text.contains("120ms"));
    assert_eq!(docx_payload.comments.len(), 1);
    assert!(docx_payload.comments[0].author.contains("法务部"));

    // Second read should hit SQLite document_content_cache cleanly
    let (cached, _simhash) = engine
        .database()
        .cached_structured_document(ingested[0].id, &ingested[0].content_hash)
        .unwrap()
        .expect("document_content_cache populated");
    assert_eq!(cached.plain_text, docx_payload.plain_text);

    // Content hash mismatch invalidates cache cleanly
    assert!(engine
        .database()
        .cached_structured_document(ingested[0].id, "different-content-hash")
        .unwrap()
        .is_none());

    let xlsx_payload = engine
        .read_structured_document(ingested[1].id)
        .await
        .unwrap();
    assert_eq!(xlsx_payload.format_family, "xlsx");
    assert_eq!(xlsx_payload.sheets.len(), 1);
    assert_eq!(xlsx_payload.sheets[0].name, "报价明细");
    assert_eq!(
        xlsx_payload.sheets[0].rows[1]
            .formulas_by_col
            .get(&1)
            .map(String::as_str),
        Some("=SUM(B2:B2)")
    );

    let pptx_payload = engine
        .read_structured_document(ingested[2].id)
        .await
        .unwrap();
    assert_eq!(pptx_payload.format_family, "pptx");
    assert!(pptx_payload.plain_text.contains("多端同步架构"));

    let txt_payload = engine
        .read_structured_document(ingested[3].id)
        .await
        .unwrap();
    assert!(txt_payload.plain_text.contains("风控审计条款"));
    assert!(txt_payload.plain_text.contains("双人复核生效"));

    // Local document_content_cache upsert MUST NOT append sync_ops
    let sync_ops_after = engine
        .database()
        .pending_ops::<serde_json::Value>(1000)
        .unwrap()
        .len();
    assert_eq!(sync_ops_before, sync_ops_after);

    // FTS5 Chinese + Pinyin search finds cached DOCX body text
    let found_cn = engine
        .fetch_assets(&FilterCriteria {
            search_query: "120ms".to_string(),
            ..FilterCriteria::default()
        })
        .unwrap();
    assert!(found_cn.iter().any(|a| a.id == ingested[0].id));

    let found_gb = engine
        .fetch_assets(&FilterCriteria {
            search_query: "风控审计条款".to_string(),
            ..FilterCriteria::default()
        })
        .unwrap();
    assert!(found_gb.iter().any(|a| a.id == ingested[3].id));

    // High-bit u64 -> signed i64 SimHash64 round-trip
    let high_bit_hash: i64 = (0x8000_0000_0000_0001_u64) as i64;
    assert!(high_bit_hash < 0);
    assert!((DocumentSimHash::similarity(high_bit_hash, high_bit_hash) - 1.0).abs() < 1e-9);
}

#[tokio::test]
async fn version_stack_lifecycle_pinned_primary_propagation_and_self_heal() {
    // 1. Stem normalization on real Chinese office naming conventions
    let s1 = VersionStemNormalizer::normalize("季度报价单_v1_初稿.docx");
    let s2 = VersionStemNormalizer::normalize("季度报价单_v2_张三修订.docx");
    let s3 = VersionStemNormalizer::normalize("季度报价单_最终版_定稿.docx");
    assert_eq!(s1.canonical_stem, s2.canonical_stem);
    assert_eq!(s2.canonical_stem, s3.canonical_stem);
    assert_eq!(s2.suggested_editor_name.as_deref(), Some("张三"));

    let tmp = tempdir().unwrap();
    let files_dir = tmp.path().join("docs");
    std::fs::create_dir_all(&files_dir).unwrap();
    let engine = LiveCharkleEngine::open(tmp.path().join("lib")).unwrap();
    let folder = engine.create_folder("合同归档", None).unwrap();

    let p1 = write_file(
        &files_dir,
        "年度合同_v1.md",
        "# 年度合同\n\n第一条：合作期限为 2026年1月1日 至 2026年12月31日。\n\n第二条：合同金额为 ¥100,000。\n".as_bytes(),
    );
    let p2 = write_file(
        &files_dir,
        "年度合同_v2_李四修改.md",
        "# 年度合同\n\n第一条：合作期限为 2026年1月1日 至 2027年01月15日。\n\n第二条：合同金额为 ¥120,000。\n".as_bytes(),
    );
    let p3 = write_file(
        &files_dir,
        "年度合同_v3_最终版.md",
        "# 年度合同\n\n第一条：合作期限为 2026年1月1日 至 2027年02月01日。\n\n第二条：合同金额为 ¥135,000。\n".as_bytes(),
    );

    let a1 = engine
        .ingest(vec![CaptureInput::FilePath(p1)], None, None)
        .await
        .unwrap()
        .remove(0);

    // Candidate detection BEFORE ingesting p2
    let path_cand = engine
        .detect_version_stack_candidate_for_path(&p2, None)
        .await
        .unwrap()
        .expect("should detect stem candidate for p2");
    assert_eq!(path_cand.target_asset_id, a1.id);
    assert_eq!(path_cand.next_version_number, 2);

    let a2 = engine
        .ingest(vec![CaptureInput::FilePath(p2)], None, None)
        .await
        .unwrap()
        .remove(0);

    // Candidate detection for already-ingested standalone asset a2 -> matches a1
    let asset_cand = engine
        .detect_version_stack_candidate_for_asset(a2.id)
        .await
        .unwrap()
        .expect("should detect candidate for a2");
    assert_eq!(asset_cand.target_asset_id, a1.id);

    // Initially 2 separate inbox assets
    assert_eq!(engine.inbox_count().unwrap(), 2);

    // Join a2 onto a1 -> creates a 2-version stack; inbox_count folds to 1!
    let stacked = engine
        .manage_version_stack(VersionStackMutation {
            action: VersionStackAction::Join,
            asset_ids: vec![a2.id],
            target_asset_or_group_id: Some(a1.id),
            primary_asset_id: None,
            editor_name: Some("李四".to_string()),
            change_note: Some("调整合同金额".to_string()),
            version_label: None,
            pin_as_primary: false,
            adopt_target_folder: true,
        })
        .await
        .unwrap();
    assert_eq!(stacked.len(), 2);
    assert_eq!(engine.inbox_count().unwrap(), 1);
    let group_id = stacked[0].version_group_id().unwrap();
    assert_eq!(stacked[1].version_group_id(), Some(group_id));

    // Pin v1 (a1) as Primary Version (`isPinnedPrimary = true`)
    let pinned_stack = engine
        .manage_version_stack(VersionStackMutation {
            action: VersionStackAction::SetPrimary,
            asset_ids: vec![a1.id],
            target_asset_or_group_id: Some(group_id),
            primary_asset_id: Some(a1.id),
            editor_name: None,
            change_note: None,
            version_label: None,
            pin_as_primary: true,
            adopt_target_folder: true,
        })
        .await
        .unwrap();
    let primary_now = AssetVersionStackMetadata::resolve_primary_asset(&pinned_stack).unwrap();
    assert_eq!(primary_now.id, a1.id);
    assert!(primary_now.version_stack().unwrap().is_pinned_primary);

    // Join a newer v3 (a3) with pin_as_primary = false -> MUST NOT override pinned v1!
    let a3 = engine
        .ingest(vec![CaptureInput::FilePath(p3)], None, None)
        .await
        .unwrap()
        .remove(0);
    let stack3 = engine
        .manage_version_stack(VersionStackMutation {
            action: VersionStackAction::Join,
            asset_ids: vec![a3.id],
            target_asset_or_group_id: Some(group_id),
            primary_asset_id: None,
            editor_name: Some("王五".to_string()),
            change_note: Some("补充审批稿".to_string()),
            version_label: None,
            pin_as_primary: false,
            adopt_target_folder: true,
        })
        .await
        .unwrap();
    assert_eq!(stack3.len(), 3);
    assert_eq!(engine.inbox_count().unwrap(), 1);

    // Primary must STILL be pinned v1, and newer_than_primary_count == 2!
    let resolved_primary = engine.resolve_primary_stack_asset(a3.id).unwrap().unwrap();
    assert_eq!(resolved_primary.id, a1.id);
    assert_eq!(
        AssetVersionStackMetadata::newer_than_primary_count(&stack3),
        2
    );

    // Update metadata inline on a2
    engine
        .manage_version_stack(VersionStackMutation {
            action: VersionStackAction::UpdateMeta,
            asset_ids: vec![a2.id],
            target_asset_or_group_id: None,
            primary_asset_id: None,
            editor_name: Some("赵六".to_string()),
            change_note: Some("二次核价备注".to_string()),
            version_label: None,
            pin_as_primary: false,
            adopt_target_folder: true,
        })
        .await
        .unwrap();
    let a2_fresh = engine.database().asset(a2.id).unwrap().unwrap();
    assert_eq!(
        a2_fresh.version_stack().unwrap().editor_name.as_deref(),
        Some("赵六")
    );
    assert_eq!(
        a2_fresh.version_stack().unwrap().change_note.as_deref(),
        Some("二次核价备注")
    );

    // Stack-wide folder propagation: moving ONLY a1 moves a2 & a3 into `合同归档` too!
    engine
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![a1.id],
            folder_assignment: FolderAssignment::Folder(folder.id),
            ..AssetBatchPatch::default()
        })
        .unwrap();
    assert_eq!(engine.inbox_count().unwrap(), 0);
    for id in [a1.id, a2.id, a3.id] {
        assert_eq!(
            engine.database().asset(id).unwrap().unwrap().folder_id,
            Some(folder.id)
        );
    }

    // Unstack a3 -> leaves a1+a2 stacked and a3 standalone
    engine
        .manage_version_stack(VersionStackMutation {
            action: VersionStackAction::Unstack,
            asset_ids: vec![a3.id],
            target_asset_or_group_id: None,
            primary_asset_id: None,
            editor_name: None,
            change_note: None,
            version_label: None,
            pin_as_primary: false,
            adopt_target_folder: true,
        })
        .await
        .unwrap();
    assert!(engine
        .database()
        .asset(a3.id)
        .unwrap()
        .unwrap()
        .version_stack()
        .is_none());
    assert_eq!(
        engine
            .database()
            .fetch_version_stack_siblings(group_id)
            .unwrap()
            .len(),
        2
    );

    // Self-heal split stack on cold start: corrupt a2's folder to None directly in DB, reopen engine, then fetch
    let mut split_a2 = engine.database().asset(a2.id).unwrap().unwrap();
    split_a2.folder_id = None;
    engine.database().upsert_assets(&[split_a2]).unwrap();
    drop(engine);
    let reopened = LiveCharkleEngine::open(tmp.path().join("lib")).unwrap();
    let _ = reopened.fetch_assets(&FilterCriteria::default()).unwrap();
    let healed_a2 = reopened.database().asset(a2.id).unwrap().unwrap();
    assert_eq!(healed_a2.folder_id, Some(folder.id));
}

#[tokio::test]
async fn multimodal_diff_date_first_high_risk_radar_move_and_excel_pk() {
    let tmp = tempdir().unwrap();
    let files_dir = tmp.path().join("diff");
    std::fs::create_dir_all(&files_dir).unwrap();
    let engine = LiveCharkleEngine::open(tmp.path().join("lib")).unwrap();

    // 1. Date-first High-Risk Radar + Move detection on Markdown contracts
    let v1_md = write_file(
        &files_dir,
        "交付协议_v1.md",
        concat!(
            "第一条：项目交付日期为 2026年12月31日 14:30。\n\n",
            "第二条：合同总金额为 ¥50,000，违约金比例为 5%。\n\n",
            "第三条：双方保密义务在合同终止后继续有效三年，涵盖全部源代码与技术方案文档。\n\n",
            "第四条：补充说明段落。\n"
        )
        .as_bytes(),
    );
    let v2_md = write_file(
        &files_dir,
        "交付协议_v2.md",
        concat!(
            "第一条：项目交付日期为 2027年01月15日 16:00。\n\n",
            "第二条：合同总金额为 ¥58,000，违约金比例为 5%。\n\n",
            "第四条：补充说明段落。\n\n",
            "第三条：双方保密义务在合同终止后继续有效三年，涵盖全部源代码与技术方案文档。\n"
        )
        .as_bytes(),
    );
    let docs = engine
        .ingest(
            vec![CaptureInput::FilePath(v1_md), CaptureInput::FilePath(v2_md)],
            None,
            None,
        )
        .await
        .unwrap();

    let report = engine
        .compare_document_versions(docs[0].id, docs[1].id, None, None, false)
        .await
        .unwrap();

    // Date + time changes are classified strictly as date changes (never double-counted into numbers!)
    assert!(
        report.summary.high_risk_date_changes >= 2,
        "expected >=2 date/time changes, got {}",
        report.summary.high_risk_date_changes
    );
    // Only ¥50,000 -> ¥58,000 changed among pure numeric tokens (5% is unchanged)
    assert_eq!(
        report.summary.high_risk_number_changes,
        1,
        "dates/times must NOT leak into high_risk_number_changes; pairs={:?}",
        report
            .hunks
            .iter()
            .flat_map(|h| h.high_risk_pairs.iter())
            .collect::<Vec<_>>()
    );
    // Moved paragraph detected
    assert!(
        report
            .hunks
            .iter()
            .any(|h| h.change_kind == DocumentDiffChangeKind::Moved),
        "expected moved block hunk, got {:?}",
        report
            .hunks
            .iter()
            .map(|h| h.change_kind)
            .collect::<Vec<_>>()
    );
    assert_eq!(report.summary.minimap_buckets.len(), 12);

    // 2. Excel PK row insertion alignment + formula change detection
    let xls1 = write_file(
        &files_dir,
        "物料清单_v1.xlsx",
        &build_minimal_xlsx(&[
            ("SKU-A", "100", None),
            ("SKU-B", "200", None),
            ("SUM-ROW", "300", Some("SUM(B2:B3)")),
        ]),
    );
    let xls2 = write_file(
        &files_dir,
        "物料清单_v2.xlsx",
        &build_minimal_xlsx(&[
            ("SKU-A", "100", None),
            ("SKU-NEW", "150", None),
            ("SKU-B", "200", None),
            ("SUM-ROW", "450", Some("SUM(B2:B4)")),
        ]),
    );
    let sheets = engine
        .ingest(
            vec![CaptureInput::FilePath(xls1), CaptureInput::FilePath(xls2)],
            None,
            None,
        )
        .await
        .unwrap();
    let xls_report = engine
        .compare_document_versions(sheets[0].id, sheets[1].id, Some("报价明细"), Some(0), false)
        .await
        .unwrap();
    assert_eq!(xls_report.sheet_diffs.len(), 1);
    let sheet_diff = &xls_report.sheet_diffs[0];
    // SKU-NEW is Added, SKU-B remains aligned (not cascade-modified), SUM-ROW has formula + value change
    assert!(sheet_diff.row_diffs.iter().any(
        |r| r.primary_key_value == "SKU-NEW" && r.change_kind == DocumentDiffChangeKind::Added
    ));
    assert!(sheet_diff
        .row_diffs
        .iter()
        .any(|r| r.primary_key_value == "SUM-ROW"
            && r.change_kind == DocumentDiffChangeKind::Modified));
    let sum_row = sheet_diff
        .row_diffs
        .iter()
        .find(|r| r.primary_key_value == "SUM-ROW")
        .unwrap();
    assert!(sum_row.cell_diffs.iter().any(|c| {
        c.old_formula.as_deref() == Some("=SUM(B2:B3)")
            && c.new_formula.as_deref() == Some("=SUM(B2:B4)")
    }));

    // Verify compare_documents direct helper matches engine report
    let p_base = engine.read_structured_document(docs[0].id).await.unwrap();
    let p_target = engine.read_structured_document(docs[1].id).await.unwrap();
    let direct = compare_documents(&p_base, &p_target, None, None, false);
    assert_eq!(direct.summary, report.summary);
}

#[tokio::test]
async fn scheme_b_docx_surgical_two_way_merge_preserves_zip_and_styles() {
    let tmp = tempdir().unwrap();
    let files_dir = tmp.path().join("merge");
    std::fs::create_dir_all(&files_dir).unwrap();
    let engine = LiveCharkleEngine::open(tmp.path().join("lib")).unwrap();

    let logo_bytes = b"\x89PNG\r\n\x1a\nFAKE_LOGO_PAYLOAD_BYTES_1234567890";
    let d1 = write_file(
        &files_dir,
        "合作框架_v1.docx",
        &build_minimal_docx(
            &[
                "合作框架协议",
                "付款比例：首付款 30%，验收后支付 70%。",
                "交付周期：合同签署后 15 个工作日内完成。",
            ],
            Some(logo_bytes),
        ),
    );
    let d2 = write_file(
        &files_dir,
        "合作框架_v2.docx",
        &build_minimal_docx(
            &[
                "合作框架协议",
                "付款比例：首付款 40%，验收后支付 60%。",
                "交付周期：合同签署后 20 个工作日内完成。",
            ],
            Some(logo_bytes),
        ),
    );

    let ingested = engine
        .ingest(
            vec![CaptureInput::FilePath(d1), CaptureInput::FilePath(d2)],
            None,
            None,
        )
        .await
        .unwrap();
    let base_id = ingested[0].id;
    let target_id = ingested[1].id;

    // Stack them first
    engine
        .manage_version_stack(VersionStackMutation {
            action: VersionStackAction::Join,
            asset_ids: vec![target_id],
            target_asset_or_group_id: Some(base_id),
            primary_asset_id: None,
            editor_name: Some("法务".to_string()),
            change_note: Some("修改付款与交付".to_string()),
            version_label: None,
            pin_as_primary: false,
            adopt_target_folder: true,
        })
        .await
        .unwrap();

    let report = engine
        .compare_document_versions(base_id, target_id, None, None, false)
        .await
        .unwrap();
    assert!(report.can_synthesize_two_way);

    // Pick KeepBase for hunk 0 (付款比例 30%/70%), AcceptTarget for hunk 1 (交付周期 20 个工作日)
    let modified_hunks: Vec<_> = report
        .hunks
        .iter()
        .filter(|h| h.change_kind != DocumentDiffChangeKind::Unchanged)
        .collect();
    assert!(modified_hunks.len() >= 2);
    let decisions = vec![
        DocumentMergeDecision {
            hunk_id: modified_hunks[0].id.clone(),
            choice: DocumentMergeChoice::KeepBase,
            custom_text: None,
        },
        DocumentMergeDecision {
            hunk_id: modified_hunks[1].id.clone(),
            choice: DocumentMergeChoice::AcceptTarget,
            custom_text: None,
        },
    ];

    // Intentionally pass whitespace-only change_note -> MUST persist as None (no fake boilerplate!)
    let synth = engine
        .synthesize_document_version(
            base_id,
            target_id,
            true,
            &decisions,
            Some("合并人A"),
            Some("   "),
        )
        .await
        .unwrap();

    assert_eq!(synth.updated_stack_assets.len(), 3);
    let merged_asset = &synth.created_asset;
    let merged_meta = merged_asset.version_stack().unwrap();
    assert_eq!(merged_meta.version_number, 3);
    assert_eq!(merged_meta.editor_name.as_deref(), Some("合并人A"));
    assert_eq!(merged_meta.change_note, None);
    assert_eq!(
        AssetVersionStackMetadata::resolve_primary_asset(&synth.updated_stack_assets)
            .unwrap()
            .id,
        merged_asset.id
    );

    // Verify merged DOCX content & byte-for-byte non-document ZIP entry + preserved XML styles
    let merged_payload = engine
        .read_structured_document(merged_asset.id)
        .await
        .unwrap();
    assert!(merged_payload.plain_text.contains("首付款 30%"));
    assert!(merged_payload.plain_text.contains("20 个工作日"));

    let merged_original_path = engine.media().original_path(merged_asset);
    let file = std::fs::File::open(&merged_original_path).unwrap();
    let mut archive = zip::ZipArchive::new(file).unwrap();

    // Non-document media entry preserved byte-for-byte!
    let mut read_logo = Vec::new();
    std::io::Read::read_to_end(
        &mut archive.by_name("word/media/logo.bin").unwrap(),
        &mut read_logo,
    )
    .unwrap();
    assert_eq!(read_logo.as_slice(), logo_bytes);

    // word/document.xml preserves <w:pPr> & <w:rPr>
    let mut doc_xml = String::new();
    std::io::Read::read_to_string(
        &mut archive.by_name("word/document.xml").unwrap(),
        &mut doc_xml,
    )
    .unwrap();
    assert!(doc_xml.contains(r#"w:val="Heading1""#));
    assert!(doc_xml.contains("<w:pPr>"));
    assert!(doc_xml.contains("<w:rPr>"));

    // Original v1 & v2 remain intact on disk and in DB
    let base_again = engine.read_structured_document(base_id).await.unwrap();
    let target_again = engine.read_structured_document(target_id).await.unwrap();
    assert!(base_again.plain_text.contains("15 个工作日"));
    assert!(target_again.plain_text.contains("首付款 40%"));
    assert_eq!(
        format_swift_uuid(&merged_asset.version_group_id().unwrap()),
        format_swift_uuid(
            &engine
                .database()
                .asset(base_id)
                .unwrap()
                .unwrap()
                .version_group_id()
                .unwrap()
        )
    );
}
