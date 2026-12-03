package com.charkle.android.core

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.MediaStore
import android.provider.OpenableColumns
import java.io.File
import java.io.InputStream
import java.security.MessageDigest
import java.text.Normalizer
import java.util.Locale

internal const val LOCAL_IMPORT_MAX_RECURSION_DEPTH = 16

internal val LOCAL_IMPORT_SKIPPED_DIR_NAMES: Set<String> = setOf(
    ".git",
    ".svn",
    ".hg",
    "node_modules",
    "__MACOSX",
    ".Trash",
    ".build",
    "DerivedData",
)

internal val LOCAL_IMPORT_SPECIAL_BUNDLE_EXTENSIONS: Set<String> = setOf(
    "charkleboard",
    "pur",
    "eaglepack",
    "library",
)

internal data class ImportSourceCandidate(
    val uriString: String,
    val isTree: Boolean = false,
    val displayName: String? = null,
)

internal data class SourceEntrySnapshot(
    val uriString: String,
    val displayName: String,
    val sizeBytes: Long?,
    val lastModifiedMs: Long?,
    val isDirectory: Boolean,
    val isSymlinkOrSpecial: Boolean = false,
    val documentId: String? = null,
    val canRead: Boolean = true,
    val supportsDeleteOnly: Boolean = false,
    val mediaStoreRowUri: String? = null,
    val resolvedLocalPath: String? = null,
    val authority: String? = null,
)

internal data class ProtectedRootsConfig(
    val protectedPathPrefixes: Set<String> = emptySet(),
    val protectedAuthorities: Set<String> = emptySet(),
    val protectedTreeUris: Set<String> = emptySet(),
    val protectedTreeDocPrefixes: Set<Pair<String, String>> = emptySet(),
) {
    fun isProtected(snapshot: SourceEntrySnapshot): Boolean {
        val auth = snapshot.authority?.trim()?.lowercase(Locale.ROOT)
        if (!auth.isNullOrEmpty() && protectedAuthorities.any { it.equals(auth, ignoreCase = true) }) {
            return true
        }
        val normalizedUri = normalizeUriKey(snapshot.uriString)
        if (protectedTreeUris.any { tree ->
                val normTree = normalizeUriKey(tree)
                normalizedUri == normTree || normalizedUri.startsWith("$normTree/")
            }
        ) {
            return true
        }
        val docId = snapshot.documentId
        if (!auth.isNullOrEmpty() && !docId.isNullOrEmpty()) {
            val normDoc = normalizeDocumentIdPath(docId)
            for ((treeAuth, treeDocId) in protectedTreeDocPrefixes) {
                if (!treeAuth.equals(auth, ignoreCase = true)) continue
                val normTreeDoc = normalizeDocumentIdPath(treeDocId)
                if (pathsOverlap(normDoc, normTreeDoc)) {
                    return true
                }
            }
        }
        val localPath = snapshot.resolvedLocalPath?.takeIf { it.isNotBlank() }
        if (localPath != null) {
            val normCandidate = normalizeFsPath(localPath)
            for (root in protectedPathPrefixes) {
                val normRoot = normalizeFsPath(root)
                if (normRoot.isNotEmpty() && pathsOverlap(normCandidate, normRoot)) {
                    return true
                }
            }
        }
        return false
    }
}

internal interface AndroidImportSourceProvider {
    fun snapshot(uriString: String, isTree: Boolean): SourceEntrySnapshot?
    fun listChildren(directoryUriString: String): List<SourceEntrySnapshot>?
    fun openInputStream(uriString: String): InputStream?
    fun supportsRecoverableWholeTreeTrash(directory: SourceEntrySnapshot): Boolean = false
}

internal data class FilteredImportSources(
    val movableCandidates: List<ImportSourceCandidate>,
    val rejectedMoveCount: Int,
    val promptItemCount: Int,
)

internal data class MoveVerificationPlan(
    val trashableMediaStoreUris: List<String>,
    val unverifiedCount: Int,
    val preFailedCount: Int,
)

data class MoveImportResultSummary(
    val movedCount: Int,
    val unverifiedCount: Int,
    val failedCount: Int,
) {
    val hasWarnings: Boolean get() = unverifiedCount > 0 || failedCount > 0

    fun formatMessage(): String {
        val parts = mutableListOf("已把 ${movedCount} 项原文件移到回收站")
        if (unverifiedCount > 0) {
            parts.add("${unverifiedCount} 项与导入内容不一致，已保留原文件")
        }
        if (failedCount > 0) {
            parts.add("${failedCount} 项无法移到回收站，已保留原文件")
        }
        return parts.joinToString("；")
    }
}

internal object AndroidLocalImportTransfer {
    fun isIgnoredSystemJunkRegularFile(displayName: String, isDirectory: Boolean): Boolean {
        if (isDirectory) return false
        return displayName == ".DS_Store" ||
            displayName.startsWith("._") ||
            displayName == "Icon\r" ||
            displayName == ".localized"
    }

    fun isSkippedDirectoryName(displayName: String): Boolean =
        LOCAL_IMPORT_SKIPPED_DIR_NAMES.contains(displayName)

    fun isSpecialBundleOrSceneName(displayName: String?): Boolean {
        val name = displayName?.trim().orEmpty()
        if (name.isEmpty()) return false
        val dot = name.lastIndexOf('.')
        if (dot <= 0 || dot >= name.lastIndex) return false
        val ext = name.substring(dot + 1).lowercase(Locale.ROOT)
        return ext in LOCAL_IMPORT_SPECIAL_BUNDLE_EXTENSIONS
    }

    /**
     * Deduplicates requested candidates and excludes scene/bundle files from move prompts,
     * while rejecting protected or special/symlink roots into `rejectedMoveCount`.
     */
    fun filterMovableSources(
        requested: List<ImportSourceCandidate>,
        provider: AndroidImportSourceProvider,
        protectedRoots: ProtectedRootsConfig,
    ): FilteredImportSources {
        val deduped = linkedMapOf<String, ImportSourceCandidate>()
        for (item in requested) {
            val key = normalizeUriKey(item.uriString)
            if (key.isEmpty()) continue
            val existing = deduped[key]
            if (existing == null || (!existing.isTree && item.isTree)) {
                deduped[key] = item
            }
        }

        val nonScene = deduped.values.filterNot { candidate ->
            val snapName = candidate.displayName
                ?: provider.snapshot(candidate.uriString, candidate.isTree)?.displayName
            isSpecialBundleOrSceneName(snapName)
        }

        val movable = mutableListOf<ImportSourceCandidate>()
        var rejected = 0
        for (candidate in nonScene) {
            val snap = provider.snapshot(candidate.uriString, candidate.isTree)
            if (snap == null) {
                rejected += 1
                continue
            }
            if (snap.isSymlinkOrSpecial ||
                isSpecialBundleOrSceneName(snap.displayName) ||
                protectedRoots.isProtected(snap)
            ) {
                rejected += 1
                continue
            }
            movable.add(candidate.copy(displayName = snap.displayName))
        }
        return FilteredImportSources(
            movableCandidates = movable,
            rejectedMoveCount = rejected,
            promptItemCount = nonScene.size,
        )
    }

    /**
     * Verifies original URIs directly against `createdAssets` SHA-256 digests and snapshot
     * stability, producing the exact list of recoverable MediaStore URIs plus unverified/failed counts.
     *
     * Never plans permanent `DocumentsContract.deleteDocument` deletions.
     */
    fun planPostIngestMove(
        requested: List<ImportSourceCandidate>,
        createdAssets: List<AssetDto>,
        provider: AndroidImportSourceProvider,
        protectedRoots: ProtectedRootsConfig,
        supportsMediaStoreTrash: Boolean,
    ): MoveVerificationPlan {
        if (createdAssets.isEmpty()) {
            return MoveVerificationPlan(
                trashableMediaStoreUris = emptyList(),
                unverifiedCount = 0,
                preFailedCount = 0,
            )
        }
        val createdHashes = createdAssets
            .map { it.contentHash.trim().lowercase(Locale.ROOT) }
            .filter { it.isNotEmpty() }
            .toSet()
        if (createdHashes.isEmpty()) {
            return MoveVerificationPlan(
                trashableMediaStoreUris = emptyList(),
                unverifiedCount = 0,
                preFailedCount = 0,
            )
        }

        val filtered = filterMovableSources(requested, provider, protectedRoots)
        val trashUris = LinkedHashSet<String>()
        var unverified = 0
        var failed = filtered.rejectedMoveCount

        for (candidate in filtered.movableCandidates) {
            val rootSnap = provider.snapshot(candidate.uriString, candidate.isTree)
            if (rootSnap == null || !rootSnap.canRead) {
                unverified += 1
                continue
            }
            if (protectedRoots.isProtected(rootSnap) || rootSnap.isSymlinkOrSpecial) {
                failed += 1
                continue
            }
            if (rootSnap.isDirectory || candidate.isTree) {
                val outcome = verifyDirectoryTree(
                    dirSnap = rootSnap,
                    createdHashes = createdHashes,
                    provider = provider,
                    protectedRoots = protectedRoots,
                    supportsMediaStoreTrash = supportsMediaStoreTrash,
                )
                trashUris.addAll(outcome.trashableUris)
                unverified += outcome.unverifiedCount
                failed += outcome.failedCount
            } else {
                when (verifyRegularFile(rootSnap, createdHashes, provider, supportsMediaStoreTrash)) {
                    is FileVerifyOutcome.VerifiedTrashable -> {
                        val target = rootSnap.mediaStoreRowUri
                        if (target != null) {
                            trashUris.add(target)
                        } else {
                            failed += 1
                        }
                    }
                    FileVerifyOutcome.VerifiedNotRecoverablyTrashable -> failed += 1
                    FileVerifyOutcome.Unverified -> unverified += 1
                }
            }
        }

        return MoveVerificationPlan(
            trashableMediaStoreUris = trashUris.toList(),
            unverifiedCount = unverified,
            preFailedCount = failed,
        )
    }

    fun finalizeMoveResult(
        plan: MoveVerificationPlan,
        trashConfirmedBySystem: Boolean,
    ): MoveImportResultSummary {
        val pendingTrashCount = plan.trashableMediaStoreUris.size
        return if (pendingTrashCount == 0) {
            MoveImportResultSummary(
                movedCount = 0,
                unverifiedCount = plan.unverifiedCount,
                failedCount = plan.preFailedCount,
            )
        } else if (trashConfirmedBySystem) {
            MoveImportResultSummary(
                movedCount = pendingTrashCount,
                unverifiedCount = plan.unverifiedCount,
                failedCount = plan.preFailedCount,
            )
        } else {
            MoveImportResultSummary(
                movedCount = 0,
                unverifiedCount = plan.unverifiedCount,
                failedCount = plan.preFailedCount + pendingTrashCount,
            )
        }
    }

    private sealed interface FileVerifyOutcome {
        data class VerifiedTrashable(val trashUri: String) : FileVerifyOutcome
        data object VerifiedNotRecoverablyTrashable : FileVerifyOutcome
        data object Unverified : FileVerifyOutcome
    }

    private data class DirVerifyOutcome(
        val trashableUris: List<String>,
        val unverifiedCount: Int,
        val failedCount: Int,
    )

    private data class VerifiedChildRecord(
        val snapshot: SourceEntrySnapshot,
        val sha256: String,
    )

    private data class TraversalAccumulator(
        var wholeTreeBlocked: Boolean = false,
        val verifiedFiles: MutableList<VerifiedChildRecord> = mutableListOf(),
        val unverifiedFiles: MutableList<SourceEntrySnapshot> = mutableListOf(),
        val seenRelativeSignatures: MutableList<String> = mutableListOf(),
    )

    private fun verifyDirectoryTree(
        dirSnap: SourceEntrySnapshot,
        createdHashes: Set<String>,
        provider: AndroidImportSourceProvider,
        protectedRoots: ProtectedRootsConfig,
        supportsMediaStoreTrash: Boolean,
    ): DirVerifyOutcome {
        val acc = TraversalAccumulator()
        if (!provider.supportsRecoverableWholeTreeTrash(dirSnap)) {
            acc.wholeTreeBlocked = true
        }
        walkDirectory(
            current = dirSnap,
            depth = 0,
            relativePrefix = "",
            createdHashes = createdHashes,
            provider = provider,
            protectedRoots = protectedRoots,
            acc = acc,
        )

        // Empty or junk-only directory -> unverified (never trash an empty/junk-only folder).
        if (acc.verifiedFiles.isEmpty() && acc.unverifiedFiles.isEmpty()) {
            return DirVerifyOutcome(
                trashableUris = emptyList(),
                unverifiedCount = 1,
                failedCount = 0,
            )
        }

        // Whole-tree recoverable move only when every check passed and rescan matches!
        if (!acc.wholeTreeBlocked &&
            acc.verifiedFiles.isNotEmpty() &&
            acc.unverifiedFiles.isEmpty()
        ) {
            val afterRoot = provider.snapshot(dirSnap.uriString, isTree = true)
            val rescan = mutableListOf<String>()
            val rescanOk = afterRoot != null &&
                snapshotsEqual(dirSnap, afterRoot) &&
                collectRescanSignatures(dirSnap, 0, "", provider, rescan) &&
                rescan == acc.seenRelativeSignatures
            if (rescanOk) {
                val wholeTarget = dirSnap.mediaStoreRowUri ?: dirSnap.uriString
                return DirVerifyOutcome(
                    trashableUris = listOf(wholeTarget),
                    unverifiedCount = 0,
                    failedCount = 0,
                )
            }
        }

        // Partial mode: keep directory in place and trash only individually verified recoverable files.
        val individualTrash = mutableListOf<String>()
        var unverified = acc.unverifiedFiles.size
        var failed = 0
        for (verified in acc.verifiedFiles) {
            val latest = provider.snapshot(verified.snapshot.uriString, isTree = false)
            if (latest == null || !snapshotsEqual(verified.snapshot, latest)) {
                unverified += 1
                continue
            }
            val rowUri = latest.mediaStoreRowUri
            if (supportsMediaStoreTrash && !rowUri.isNullOrBlank()) {
                individualTrash.add(rowUri)
            } else {
                failed += 1
            }
        }
        return DirVerifyOutcome(
            trashableUris = individualTrash,
            unverifiedCount = unverified,
            failedCount = failed,
        )
    }

    private fun walkDirectory(
        current: SourceEntrySnapshot,
        depth: Int,
        relativePrefix: String,
        createdHashes: Set<String>,
        provider: AndroidImportSourceProvider,
        protectedRoots: ProtectedRootsConfig,
        acc: TraversalAccumulator,
    ) {
        if (depth >= LOCAL_IMPORT_MAX_RECURSION_DEPTH) {
            acc.wholeTreeBlocked = true
            acc.unverifiedFiles.add(current)
            return
        }
        val children = provider.listChildren(current.uriString)
        if (children == null) {
            acc.wholeTreeBlocked = true
            return
        }
        for (child in children.sortedBy { it.displayName }) {
            val relPath = if (relativePrefix.isEmpty()) child.displayName else "$relativePrefix/${child.displayName}"
            if (protectedRoots.isProtected(child)) {
                acc.wholeTreeBlocked = true
                continue
            }
            if (child.isSymlinkOrSpecial || isSpecialBundleOrSceneName(child.displayName)) {
                acc.wholeTreeBlocked = true
                continue
            }
            if (isIgnoredSystemJunkRegularFile(child.displayName, child.isDirectory)) {
                continue
            }
            if (child.isDirectory) {
                if (isSkippedDirectoryName(child.displayName) || child.displayName.startsWith(".")) {
                    acc.wholeTreeBlocked = true
                    continue
                }
                acc.seenRelativeSignatures.add("D:$relPath:${child.lastModifiedMs}")
                walkDirectory(
                    current = child,
                    depth = depth + 1,
                    relativePrefix = relPath,
                    createdHashes = createdHashes,
                    provider = provider,
                    protectedRoots = protectedRoots,
                    acc = acc,
                )
            } else {
                if (child.displayName.startsWith(".")) {
                    acc.wholeTreeBlocked = true
                    continue
                }
                val hash = readAndVerifyOriginalBytes(child, createdHashes, provider)
                if (hash != null) {
                    acc.seenRelativeSignatures.add("F:$relPath:${child.sizeBytes}:${child.lastModifiedMs}")
                    acc.verifiedFiles.add(VerifiedChildRecord(child, hash))
                } else {
                    acc.wholeTreeBlocked = true
                    acc.unverifiedFiles.add(child)
                }
            }
        }
    }

    private fun collectRescanSignatures(
        current: SourceEntrySnapshot,
        depth: Int,
        relativePrefix: String,
        provider: AndroidImportSourceProvider,
        out: MutableList<String>,
    ): Boolean {
        if (depth >= LOCAL_IMPORT_MAX_RECURSION_DEPTH) return false
        val children = provider.listChildren(current.uriString) ?: return false
        for (child in children.sortedBy { it.displayName }) {
            val relPath = if (relativePrefix.isEmpty()) child.displayName else "$relativePrefix/${child.displayName}"
            if (isIgnoredSystemJunkRegularFile(child.displayName, child.isDirectory)) {
                continue
            }
            if (child.isSymlinkOrSpecial || isSpecialBundleOrSceneName(child.displayName)) {
                return false
            }
            if (child.isDirectory) {
                if (isSkippedDirectoryName(child.displayName) || child.displayName.startsWith(".")) {
                    return false
                }
                out.add("D:$relPath:${child.lastModifiedMs}")
                if (!collectRescanSignatures(child, depth + 1, relPath, provider, out)) {
                    return false
                }
            } else {
                if (child.displayName.startsWith(".")) return false
                out.add("F:$relPath:${child.sizeBytes}:${child.lastModifiedMs}")
            }
        }
        return true
    }

    private fun verifyRegularFile(
        initialSnap: SourceEntrySnapshot,
        createdHashes: Set<String>,
        provider: AndroidImportSourceProvider,
        supportsMediaStoreTrash: Boolean,
    ): FileVerifyOutcome {
        val hash = readAndVerifyOriginalBytes(initialSnap, createdHashes, provider)
            ?: return FileVerifyOutcome.Unverified
        if (hash !in createdHashes) return FileVerifyOutcome.Unverified
        val mediaStoreUri = initialSnap.mediaStoreRowUri
        return if (supportsMediaStoreTrash && !mediaStoreUri.isNullOrBlank()) {
            FileVerifyOutcome.VerifiedTrashable(mediaStoreUri)
        } else {
            FileVerifyOutcome.VerifiedNotRecoverablyTrashable
        }
    }

    private fun readAndVerifyOriginalBytes(
        expectedSnap: SourceEntrySnapshot,
        createdHashes: Set<String>,
        provider: AndroidImportSourceProvider,
    ): String? {
        if (!expectedSnap.canRead || expectedSnap.isDirectory) return null
        val before = provider.snapshot(expectedSnap.uriString, isTree = false) ?: return null
        if (!before.canRead || !snapshotsEqual(expectedSnap, before)) return null
        val digest = MessageDigest.getInstance("SHA-256")
        var bytesRead = 0L
        val readOk = runCatching {
            val input = provider.openInputStream(expectedSnap.uriString) ?: return@runCatching false
            input.use { stream ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = stream.read(buf)
                    if (n < 0) break
                    if (n > 0) {
                        digest.update(buf, 0, n)
                        bytesRead += n
                    }
                }
            }
            true
        }.getOrDefault(false)
        if (!readOk) return null
        val after = provider.snapshot(expectedSnap.uriString, isTree = false) ?: return null
        if (!snapshotsEqual(before, after)) return null
        if (before.sizeBytes != null && before.sizeBytes >= 0L && bytesRead != before.sizeBytes) {
            return null
        }
        val shaHex = digest.digest().joinToString("") { "%02x".format(it) }
        return shaHex.takeIf { it in createdHashes }
    }

    private fun snapshotsEqual(a: SourceEntrySnapshot, b: SourceEntrySnapshot): Boolean =
        a.isDirectory == b.isDirectory &&
            a.displayName == b.displayName &&
            a.sizeBytes == b.sizeBytes &&
            a.lastModifiedMs == b.lastModifiedMs &&
            a.documentId == b.documentId
}

internal fun normalizeUriKey(raw: String): String =
    Normalizer.normalize(raw.trim(), Normalizer.Form.NFC)

internal fun normalizeFsPath(raw: String): String {
    val nfc = Normalizer.normalize(raw.trim(), Normalizer.Form.NFC)
        .replace('\\', '/')
        .replace(Regex("/+"), "/")
    return if (nfc.length > 1) nfc.trimEnd('/') else nfc
}

internal fun normalizeDocumentIdPath(raw: String): String {
    val nfc = Normalizer.normalize(raw.trim(), Normalizer.Form.NFC)
        .replace('\\', '/')
        .replace(Regex("/+"), "/")
    return if (nfc.length > 1) nfc.trimEnd('/') else nfc
}

/**
 * Segment-aware overlap check in both directions (Spec §5.2 #1):
 * returns true if `candidate` is equal to `root`, inside `root`, OR an ancestor containing `root`.
 */
internal fun pathsOverlap(candidate: String, root: String): Boolean {
    if (candidate.isEmpty() || root.isEmpty()) return false
    if (candidate == root) return true
    if (candidate == "/" || root == "/") return true
    if (candidate.startsWith("$root/")) return true
    if (root.startsWith("$candidate/")) return true
    // Handle Android primary:/foo vs primary:foo document ID roots
    if (root.endsWith(":") && candidate.startsWith(root)) return true
    if (candidate.endsWith(":") && root.startsWith(candidate)) return true
    return false
}

internal class ContentResolverImportSourceProvider(
    private val context: Context,
) : AndroidImportSourceProvider {
    private val resolver: ContentResolver = context.contentResolver

    override fun snapshot(uriString: String, isTree: Boolean): SourceEntrySnapshot? {
        val rawUri = runCatching { Uri.parse(uriString) }.getOrNull() ?: return null
        val queryUri = if (isTree && DocumentsContract.isTreeUri(rawUri)) {
            runCatching {
                DocumentsContract.buildDocumentUriUsingTree(
                    rawUri,
                    DocumentsContract.getTreeDocumentId(rawUri),
                )
            }.getOrElse { rawUri }
        } else {
            rawUri
        }
        return querySnapshot(originalUri = rawUri, queryUri = queryUri, isTreeRoot = isTree)
    }

    override fun listChildren(directoryUriString: String): List<SourceEntrySnapshot>? {
        val dirUri = runCatching { Uri.parse(directoryUriString) }.getOrNull() ?: return null
        if (!DocumentsContract.isTreeUri(dirUri)) return null
        val parentDocId = runCatching {
            if (DocumentsContract.isDocumentUri(context, dirUri)) {
                DocumentsContract.getDocumentId(dirUri)
            } else {
                DocumentsContract.getTreeDocumentId(dirUri)
            }
        }.getOrNull() ?: return null
        val childrenUri = runCatching {
            DocumentsContract.buildChildDocumentsUriUsingTree(dirUri, parentDocId)
        }.getOrNull() ?: return null
        return runCatching {
            val cols = arrayOf(
                Document.COLUMN_DOCUMENT_ID,
                Document.COLUMN_DISPLAY_NAME,
                Document.COLUMN_MIME_TYPE,
                Document.COLUMN_SIZE,
                Document.COLUMN_LAST_MODIFIED,
                Document.COLUMN_FLAGS,
            )
            resolver.query(childrenUri, cols, null, null, null)?.use { cursor ->
                val idIdx = cursor.getColumnIndex(Document.COLUMN_DOCUMENT_ID)
                val nameIdx = cursor.getColumnIndex(Document.COLUMN_DISPLAY_NAME)
                val mimeIdx = cursor.getColumnIndex(Document.COLUMN_MIME_TYPE)
                val sizeIdx = cursor.getColumnIndex(Document.COLUMN_SIZE)
                val modIdx = cursor.getColumnIndex(Document.COLUMN_LAST_MODIFIED)
                val flagsIdx = cursor.getColumnIndex(Document.COLUMN_FLAGS)
                buildList {
                    while (cursor.moveToNext()) {
                        val docId = if (idIdx >= 0 && !cursor.isNull(idIdx)) cursor.getString(idIdx) else continue
                        val name = if (nameIdx >= 0 && !cursor.isNull(nameIdx)) cursor.getString(nameIdx) else docId
                        val mime = if (mimeIdx >= 0 && !cursor.isNull(mimeIdx)) cursor.getString(mimeIdx) else ""
                        val size = if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) cursor.getLong(sizeIdx) else null
                        val mod = if (modIdx >= 0 && !cursor.isNull(modIdx)) cursor.getLong(modIdx) else null
                        val flags = if (flagsIdx >= 0 && !cursor.isNull(flagsIdx)) cursor.getInt(flagsIdx) else 0
                        val childUri = DocumentsContract.buildDocumentUriUsingTree(dirUri, docId)
                        val isDir = mime == Document.MIME_TYPE_DIR
                        val mediaStoreUri = if (!isDir) resolveMediaStoreRowUri(childUri) else null
                        add(
                            SourceEntrySnapshot(
                                uriString = childUri.toString(),
                                displayName = name,
                                sizeBytes = size,
                                lastModifiedMs = mod,
                                isDirectory = isDir,
                                isSymlinkOrSpecial = (flags and Document.FLAG_VIRTUAL_DOCUMENT) != 0,
                                documentId = docId,
                                canRead = true,
                                supportsDeleteOnly = (flags and Document.FLAG_SUPPORTS_DELETE) != 0 && mediaStoreUri == null,
                                mediaStoreRowUri = mediaStoreUri,
                                resolvedLocalPath = resolveLocalFilePathIfAny(childUri, docId),
                                authority = childUri.authority,
                            )
                        )
                    }
                }
            }
        }.getOrNull()
    }

    override fun openInputStream(uriString: String): InputStream? {
        val uri = runCatching { Uri.parse(uriString) }.getOrNull() ?: return null
        return runCatching { resolver.openInputStream(uri) }.getOrNull()
    }

    /**
     * Collects all readable non-junk regular file URIs inside a granted SAF tree (depth < 16)
     * so staging and ingest can import directory trees cleanly while keeping the root tree candidate.
     */
    fun collectStageableFileUris(
        uris: List<Uri>,
        treeUris: List<Uri>,
    ): List<Uri> {
        val result = mutableListOf<Uri>()
        result.addAll(uris)
        for (tree in treeUris) {
            collectTreeFilesForStaging(tree.toString(), depth = 0, out = result)
        }
        return result
    }

    private fun collectTreeFilesForStaging(dirUri: String, depth: Int, out: MutableList<Uri>) {
        if (depth >= LOCAL_IMPORT_MAX_RECURSION_DEPTH) return
        val children = listChildren(dirUri) ?: return
        for (child in children) {
            if (child.isSymlinkOrSpecial) continue
            if (AndroidLocalImportTransfer.isIgnoredSystemJunkRegularFile(child.displayName, child.isDirectory)) {
                continue
            }
            if (child.isDirectory) {
                if (AndroidLocalImportTransfer.isSkippedDirectoryName(child.displayName) ||
                    child.displayName.startsWith(".")
                ) {
                    continue
                }
                collectTreeFilesForStaging(child.uriString, depth + 1, out)
            } else {
                if (child.displayName.startsWith(".")) continue
                runCatching { Uri.parse(child.uriString) }.getOrNull()?.let(out::add)
            }
        }
    }

    private fun querySnapshot(
        originalUri: Uri,
        queryUri: Uri,
        isTreeRoot: Boolean,
    ): SourceEntrySnapshot? {
        if (queryUri.scheme == ContentResolver.SCHEME_FILE) {
            val file = queryUri.path?.let(::File) ?: return null
            if (!file.exists()) return null
            val canonical = runCatching { file.canonicalFile }.getOrNull()
            val isSymlink = canonical != null && canonical.absolutePath != file.absolutePath
            return SourceEntrySnapshot(
                uriString = originalUri.toString(),
                displayName = file.name,
                sizeBytes = if (file.isFile) file.length() else null,
                lastModifiedMs = file.lastModified(),
                isDirectory = file.isDirectory,
                isSymlinkOrSpecial = isSymlink,
                canRead = file.canRead(),
                mediaStoreRowUri = null,
                resolvedLocalPath = canonical?.absolutePath ?: file.absolutePath,
                authority = null,
            )
        }

        val docId = runCatching {
            when {
                DocumentsContract.isDocumentUri(context, queryUri) -> DocumentsContract.getDocumentId(queryUri)
                DocumentsContract.isTreeUri(originalUri) -> DocumentsContract.getTreeDocumentId(originalUri)
                else -> null
            }
        }.getOrNull()

        val queried = runCatching {
            resolver.query(queryUri, null, null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) return@use null
                val name = cursor.stringOrNull(Document.COLUMN_DISPLAY_NAME)
                    ?: cursor.stringOrNull(OpenableColumns.DISPLAY_NAME)
                    ?: queryUri.lastPathSegment
                    ?: "file"
                val size = cursor.longOrNull(Document.COLUMN_SIZE)
                    ?: cursor.longOrNull(OpenableColumns.SIZE)
                val mime = cursor.stringOrNull(Document.COLUMN_MIME_TYPE)
                    ?: runCatching { resolver.getType(queryUri) }.getOrNull()
                    ?: ""
                val mod = cursor.longOrNull(Document.COLUMN_LAST_MODIFIED)
                    ?: cursor.longOrNull(MediaStore.MediaColumns.DATE_MODIFIED)?.times(1000L)
                val flags = cursor.intOrNull(Document.COLUMN_FLAGS) ?: 0
                val isDir = isTreeRoot || mime == Document.MIME_TYPE_DIR
                val mediaStoreUri = if (!isDir) resolveMediaStoreRowUri(queryUri) else null
                SourceEntrySnapshot(
                    uriString = originalUri.toString(),
                    displayName = name,
                    sizeBytes = size,
                    lastModifiedMs = mod,
                    isDirectory = isDir,
                    isSymlinkOrSpecial = (flags and Document.FLAG_VIRTUAL_DOCUMENT) != 0,
                    documentId = docId,
                    canRead = true,
                    supportsDeleteOnly = (flags and Document.FLAG_SUPPORTS_DELETE) != 0 && mediaStoreUri == null,
                    mediaStoreRowUri = mediaStoreUri,
                    resolvedLocalPath = resolveLocalFilePathIfAny(queryUri, docId),
                    authority = queryUri.authority,
                )
            }
        }.getOrNull()
        return queried
    }

    private fun resolveMediaStoreRowUri(uri: Uri): String? {
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) return null
        if (uri.authority == MediaStore.AUTHORITY) {
            val last = uri.lastPathSegment?.trim().orEmpty()
            return if (last.all(Char::isDigit) && last.isNotEmpty()) uri.toString() else null
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolved = runCatching { MediaStore.getMediaUri(context, uri) }.getOrNull()
            if (resolved != null && resolved.authority == MediaStore.AUTHORITY) {
                val last = resolved.lastPathSegment?.trim().orEmpty()
                if (last.all(Char::isDigit) && last.isNotEmpty()) {
                    return resolved.toString()
                }
            }
        }
        return null
    }

    private fun resolveLocalFilePathIfAny(uri: Uri, docId: String?): String? {
        if (uri.scheme == ContentResolver.SCHEME_FILE) return uri.path
        if (uri.authority == "com.android.externalstorage.documents" && docId != null) {
            val parts = docId.split(':', limit = 2)
            if (parts.size == 2 && parts[0].equals("primary", ignoreCase = true)) {
                return "/storage/emulated/0/${parts[1].trimStart('/')}"
            }
        }
        return null
    }

    private fun android.database.Cursor.stringOrNull(column: String): String? {
        val idx = getColumnIndex(column)
        return if (idx >= 0 && !isNull(idx)) getString(idx) else null
    }

    private fun android.database.Cursor.longOrNull(column: String): Long? {
        val idx = getColumnIndex(column)
        return if (idx >= 0 && !isNull(idx)) getLong(idx) else null
    }

    private fun android.database.Cursor.intOrNull(column: String): Int? {
        val idx = getColumnIndex(column)
        return if (idx >= 0 && !isNull(idx)) getInt(idx) else null
    }

    companion object {
        fun buildProtectedRoots(context: Context, syncConfig: DriveSyncConfigDto): ProtectedRootsConfig {
            val paths = linkedSetOf<String>()
            fun addDir(dir: File?) {
                if (dir == null) return
                paths.add(dir.absolutePath)
                runCatching { dir.canonicalPath }.getOrNull()?.let(paths::add)
            }
            addDir(context.filesDir)
            addDir(File(context.filesDir, "Charkle"))
            addDir(context.cacheDir)
            addDir(context.codeCacheDir)
            addDir(context.noBackupFilesDir)
            addDir(context.externalCacheDir)
            addDir(context.getExternalFilesDir(null))

            val treeUris = linkedSetOf<String>()
            val treeDocPrefixes = linkedSetOf<Pair<String, String>>()
            val candidateSyncPaths = buildList {
                add(syncConfig.localLibraryPath)
                syncConfig.resolvedBackends().forEach { add(it.localLibraryPath) }
            }.map { it.trim() }.filter { it.isNotEmpty() && !isPlaceholderLocalSyncPath(it) }

            for (raw in candidateSyncPaths) {
                if (raw.startsWith("content://")) {
                    treeUris.add(raw)
                    runCatching {
                        val parsed = Uri.parse(raw)
                        val auth = parsed.authority
                        if (!auth.isNullOrBlank() && DocumentsContract.isTreeUri(parsed)) {
                            treeDocPrefixes.add(auth to DocumentsContract.getTreeDocumentId(parsed))
                        }
                    }
                } else {
                    addDir(File(raw))
                }
            }

            return ProtectedRootsConfig(
                protectedPathPrefixes = paths,
                protectedAuthorities = setOf("${context.packageName}.fileprovider"),
                protectedTreeUris = treeUris,
                protectedTreeDocPrefixes = treeDocPrefixes,
            )
        }
    }
}
