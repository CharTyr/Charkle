package com.charkle.android

import com.charkle.android.core.AssetDto
import com.charkle.android.core.AssetRichMetadataDto
import com.charkle.android.core.AssetVersionStackMetadataDto
import com.charkle.android.core.DocumentComparisonReportDto
import com.charkle.android.core.DocumentDiffHunkDto
import com.charkle.android.core.DocumentMergeDecisionDto
import com.charkle.android.core.DocumentRichMetadataDto
import com.charkle.android.core.Model3DMeshParser
import com.charkle.android.core.StructuredDocumentPayloadDto
import com.charkle.android.core.VersionStackMutationDto
import com.charkle.android.core.areMediaKindsStackCompatible
import com.charkle.android.core.cleanVersionEditorName
import com.charkle.android.core.cleanVersionTimelineNote
import com.charkle.android.core.documentFormatLabel
import com.charkle.android.core.extensionFromMimeFallback
import com.charkle.android.core.extractDocumentPreviewSummary
import com.charkle.android.core.foldVersionStackedAssets
import com.charkle.android.core.formatCompactSpecText
import com.charkle.android.core.isAlphaCapableMediaAsset
import com.charkle.android.core.isInlineDocumentCardAsset
import com.charkle.android.core.isPdfDocument
import com.charkle.android.core.isSwatchAsset
import com.charkle.android.core.newerThanPrimaryCount
import com.charkle.android.core.previewMergedDocumentText
import com.charkle.android.core.resolveDocumentFormatVisual
import com.charkle.android.core.resolvePrimaryVersionAsset
import com.charkle.android.core.sanitizeImportedFileName
import com.charkle.android.core.sortedVersionStack
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalSerializationApi::class)
class DocumentAndVersionModelsTest {

    private val wireJson = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
        explicitNulls = false
        isLenient = true
        coerceInputValues = true
    }

    @Test
    fun versionStackAndDocumentMetadataWireRoundTrip() {
        val rawAsset = """
            {
              "id": "11111111-2222-3333-4444-555555555555",
              "title": "设计规范_v2",
              "fileName": "设计规范_v2.docx",
              "mediaKind": "document",
              "mimeType": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
              "fileSizeBytes": 48200,
              "richMetadata": {
                "versionStack": {
                  "groupID": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                  "versionNumber": 2,
                  "parentAssetID": "00000000-1111-2222-3333-444444444444",
                  "editorName": "林夏",
                  "changeNote": "补充色彩对比度标准",
                  "isPinnedPrimary": true
                },
                "document": {
                  "formatFamily": "docx",
                  "wordCount": 2450,
                  "pageCount": 6,
                  "sheetNames": [],
                  "hasNativeRevisions": true,
                  "hasTextLayer": true,
                  "diffSummary": {
                    "comparedToAssetID": "00000000-1111-2222-3333-444444444444",
                    "addedBlocks": 2,
                    "removedBlocks": 1,
                    "modifiedBlocks": 3,
                    "movedBlocks": 0,
                    "highRiskNumberChanges": 1,
                    "highRiskDateChanges": 1,
                    "minimapBuckets": [0, 1, 2, 0, 0, 1, 0, 0, 0, 0, 0, 0]
                  }
                }
              }
            }
        """.trimIndent()

        val asset = wireJson.decodeFromString<AssetDto>(rawAsset)
        val stack = asset.richMetadata?.versionStack
        val doc = asset.richMetadata?.document
        assertNotNull(stack)
        assertNotNull(doc)
        assertEquals("AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE", stack!!.groupId)
        assertEquals(2, stack.versionNumber)
        assertEquals("v2", stack.displayVersionTag)
        assertTrue(stack.isPinnedPrimary)
        assertEquals("docx", doc!!.formatFamily)
        assertEquals(2450, doc.wordCount)
        assertEquals(6, doc.diffSummary?.totalChangedBlocks)
        assertEquals(2, doc.diffSummary?.totalHighRiskChanges)

        val spec = formatCompactSpecText(asset)
        assertTrue(spec.contains("DOCX"))
        assertTrue(spec.contains("2450 字"))
        assertFalse("UI spec strings must never contain middle dot", spec.contains('·'))
    }

    @Test
    fun structuredDocumentAndComparisonReportDecodeBothOcrKeyVariants() {
        val structuredRaw = """
            {
              "assetID": "11111111-2222-3333-4444-555555555555",
              "formatFamily": "xlsx",
              "title": "预算明细",
              "wordCount": 320,
              "pageCount": 1,
              "hasTextLayer": true,
              "hasNativeRevisions": false,
              "isRedHeaderStyle": false,
              "blocks": [],
              "sheets": [
                {
                  "name": "Q4预算",
                  "sheetIndex": 0,
                  "headers": ["编号", "项目", "金额"],
                  "rows": [
                    {"id": "r1", "rowNumber": 2, "values": ["A1", "设计外包", "12000"], "formulasByCol": {"2": "=SUM(C2:C2)"}}
                  ],
                  "columnCount": 3,
                  "suggestedPrimaryKeyCol": 0
                }
              ],
              "comments": [],
              "plainText": "编号 项目 金额"
            }
        """.trimIndent()
        val payload = wireJson.decodeFromString<StructuredDocumentPayloadDto>(structuredRaw)
        assertEquals("xlsx", payload.formatFamily)
        assertEquals(1, payload.sheets.size)
        assertEquals("=SUM(C2:C2)", payload.sheets[0].rows[0].formulasByCol[2])

        val rustReportRaw = """
            {
              "baseAssetID": "00000000-1111-2222-3333-444444444444",
              "targetAssetID": "11111111-2222-3333-4444-555555555555",
              "baseTitle": "v1",
              "targetTitle": "v2",
              "formatFamily": "docx",
              "summary": {"comparedToAssetID": "00000000-1111-2222-3333-444444444444", "modifiedBlocks": 1},
              "hunks": [],
              "sheetDiffs": [],
              "commentDiffs": [],
              "usedOcr": true,
              "supportsVisualPageOverlay": false,
              "canSynthesizeTwoWay": true
            }
        """.trimIndent()
        val swiftReportRaw = rustReportRaw.replace("\"usedOcr\"", "\"usedOCR\"")
        assertTrue(wireJson.decodeFromString<DocumentComparisonReportDto>(rustReportRaw).usedOcr)
        assertTrue(wireJson.decodeFromString<DocumentComparisonReportDto>(swiftReportRaw).usedOcr)

        val mutationEncoded = wireJson.encodeToString(
            VersionStackMutationDto.join(
                assetId = "11111111-2222-3333-4444-555555555555",
                targetAssetOrGroupId = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                pinAsPrimary = true
            )
        )
        assertTrue(mutationEncoded.contains("\"assetIDs\""))
        assertTrue(mutationEncoded.contains("\"targetAssetOrGroupID\""))
    }

    @Test
    fun versionStackFoldingSortingAndBoilerplateCleaningMatchWindows() {
        val gid = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        val v1 = AssetDto(
            id = "ID-1",
            title = "合同_v1",
            fileName = "合同_v1.docx",
            mediaKind = "document",
            createdAt = 100.0,
            richMetadata = AssetRichMetadataDto(
                versionStack = AssetVersionStackMetadataDto(groupId = gid, versionNumber = 1, isPinnedPrimary = false)
            )
        )
        val v2 = AssetDto(
            id = "ID-2",
            title = "合同_v2",
            fileName = "合同_v2.docx",
            mediaKind = "document",
            createdAt = 200.0,
            richMetadata = AssetRichMetadataDto(
                versionStack = AssetVersionStackMetadataDto(groupId = gid, versionNumber = 2, isPinnedPrimary = true)
            )
        )
        val v3 = AssetDto(
            id = "ID-3",
            title = "合同_v3",
            fileName = "合同_v3.docx",
            mediaKind = "document",
            createdAt = 300.0,
            richMetadata = AssetRichMetadataDto(
                versionStack = AssetVersionStackMetadataDto(groupId = gid, versionNumber = 3, isPinnedPrimary = false)
            )
        )
        val standalone = AssetDto(id = "ID-9", title = "独立海报", fileName = "poster.png", mediaKind = "image")

        val sorted = sortedVersionStack(listOf(v3, v1, v2))
        assertEquals(listOf("ID-1", "ID-2", "ID-3"), sorted.map { it.id })
        assertEquals("ID-2", resolvePrimaryVersionAsset(sorted)?.id)
        assertEquals(1, newerThanPrimaryCount(sorted))

        val folded = foldVersionStackedAssets(
            rawAssets = listOf(v3, standalone, v1, v2),
            allAssets = listOf(v1, v2, v3, standalone),
            scope = "allItems"
        )
        assertEquals(listOf("ID-2", "ID-9"), folded.map { it.id })

        assertNull(cleanVersionTimelineNote("基于差异审阅合成", "初稿"))
        assertNull(cleanVersionTimelineNote("v2 · 净版", null))
        assertEquals("修正条款金额", cleanVersionTimelineNote("v3 · （修正条款金额）", null))
        assertNull(cleanVersionEditorName("本机", null))
        assertNull(cleanVersionEditorName("林夏", "林夏"))
        assertEquals("林夏", cleanVersionEditorName("林夏", "终稿确认"))

        assertTrue(areMediaKindsStackCompatible("image", "designFile"))
        assertFalse(areMediaKindsStackCompatible("document", "image"))
    }

    @Test
    fun schemeBPreviewMergedDocumentTextRespectsChoicesAndProtectedBlocks() {
        val report = DocumentComparisonReportDto(
            hunks = listOf(
                DocumentDiffHunkDto(id = "h1", changeKind = "unchanged", baseText = "总则", targetText = "总则"),
                DocumentDiffHunkDto(id = "h2", changeKind = "modified", baseText = "预算 1 万", targetText = "预算 2 万"),
                DocumentDiffHunkDto(
                    id = "h3",
                    changeKind = "modified",
                    baseText = "旧表格",
                    targetText = "新表格",
                    isProtectedComplex = true
                )
            )
        )
        val merged = previewMergedDocumentText(
            report = report,
            preferTargetAsTemplate = true,
            decisions = listOf(
                DocumentMergeDecisionDto(hunkId = "h2", choice = "customText", customText = "预算 1.5 万"),
                DocumentMergeDecisionDto(hunkId = "h3", choice = "keepBase") // protected -> ignores override
            )
        )
        assertEquals("总则\n\n预算 1.5 万\n\n新表格", merged)
    }

    @Test
    fun formatDetectionPreviewSummaryAndMimeFallbacksWorkAcrossAllFormats() {
        val docx = AssetDto(id = "1", title = "需求文档", fileName = "需求文档.docx", mediaKind = "document")
        val pdf = AssetDto(id = "2", title = "手册", fileName = "手册.pdf", mediaKind = "document", mimeType = "application/pdf")
        val swatch = AssetDto(id = "3", title = "#2A60E0", fileName = "cobalt.swatch", mediaKind = "document")
        val psd = AssetDto(id = "4", title = "KV主视觉", fileName = "kv.psd", mediaKind = "designFile")

        assertTrue(isInlineDocumentCardAsset(docx))
        assertFalse(isInlineDocumentCardAsset(pdf))
        assertFalse(isInlineDocumentCardAsset(swatch))
        assertTrue(isPdfDocument(pdf))
        assertTrue(isSwatchAsset(swatch))
        assertTrue(isAlphaCapableMediaAsset(psd))
        assertEquals("DOCX", documentFormatLabel(docx))
        assertTrue(resolveDocumentFormatVisual(docx).isWord)

        val summary = extractDocumentPreviewSummary(
            rawText = "需求文档\n# 概要目标\n**核心功能**支持多版本对比。\n- 自动折叠版本栈",
            assetTitle = "需求文档",
            isMarkdown = true
        )
        assertEquals("概要目标", summary.articleHeading)
        assertEquals(listOf("核心功能支持多版本对比。", "• 自动折叠版本栈"), summary.paragraphs)

        assertEquals(
            "docx",
            extensionFromMimeFallback("application/vnd.openxmlformats-officedocument.wordprocessingml.document")
        )
        assertEquals("xlsx", extensionFromMimeFallback("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"))
        assertEquals("glb", extensionFromMimeFallback("model/gltf-binary"))
        assertEquals(
            "季度报告.docx",
            sanitizeImportedFileName("季度报告", "application/vnd.openxmlformats-officedocument.wordprocessingml.document")
        )
    }

    @Test
    fun offline3DMeshParserHandlesObjAndBinaryAsciiStl() {
        val objSource = """
            # Unit square quad
            v 0 0 0
            v 2 0 0
            v 2 2 0
            v 0 2 0
            f 1 2 3 4
        """.trimIndent()
        val objMesh = Model3DMeshParser.parseObj(objSource)
        assertNotNull(objMesh)
        assertEquals("OBJ", objMesh!!.formatLabel)
        assertEquals(4, objMesh.vertexCount)
        assertEquals(2, objMesh.triangleCount)

        val asciiStl = """
            solid tri
              facet normal 0 0 1
                outer loop
                  vertex 0 0 0
                  vertex 1 0 0
                  vertex 0 1 0
                endloop
              endfacet
            endsolid tri
        """.trimIndent()
        val stlMesh = Model3DMeshParser.parseStl(asciiStl.toByteArray(Charsets.UTF_8))
        assertNotNull(stlMesh)
        assertEquals("STL", stlMesh!!.formatLabel)
        assertEquals(1, stlMesh.triangleCount)

        // Binary STL with 1 triangle (80 header + 4 count + 50 bytes)
        val binBuf = ByteBuffer.allocate(84 + 50).order(ByteOrder.LITTLE_ENDIAN)
        binBuf.position(80)
        binBuf.putInt(1)
        // normal
        binBuf.putFloat(0f); binBuf.putFloat(0f); binBuf.putFloat(1f)
        // 3 vertices
        binBuf.putFloat(0f); binBuf.putFloat(0f); binBuf.putFloat(0f)
        binBuf.putFloat(1f); binBuf.putFloat(0f); binBuf.putFloat(0f)
        binBuf.putFloat(0f); binBuf.putFloat(1f); binBuf.putFloat(0f)
        binBuf.putShort(0)
        val binStlMesh = Model3DMeshParser.parseStl(binBuf.array())
        assertNotNull(binStlMesh)
        assertEquals(1, binStlMesh!!.triangleCount)
    }
}
