package com.charkle.android.core

import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import org.json.JSONArray
import uniffi.charkle_android_ffi.AndroidDocumentTreeBridge
import uniffi.charkle_android_ffi.AndroidTreeDocument
import uniffi.charkle_android_ffi.CharkleFfiException
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.util.UUID

internal fun persistSyncTreePermission(resolver: ContentResolver, tree: Uri) {
    require(tree.scheme == ContentResolver.SCHEME_CONTENT && DocumentsContract.isTreeUri(tree)) {
        "请选择一个可读写的同步目录"
    }
    resolver.takePersistableUriPermission(
        tree, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
    )
}

internal data class SafDocNode(
    val handle: String,
    val name: String,
    val mimeType: String,
    val size: Long?,
    val modifiedAtMs: Long?,
    val isDirectory: Boolean,
    val supportsRename: Boolean,
    val supportsMove: Boolean,
)

internal interface SafMoveRenameOps {
    fun childNamed(parentHandle: String, name: String): SafDocNode?
    fun renameDocument(handle: String, requestedName: String): SafDocNode
    fun moveDocument(handle: String, fromParentHandle: String, targetParentHandle: String): SafDocNode
    fun copyDocument(targetParentHandle: String, requestedName: String, source: SafDocNode): SafDocNode
    fun deleteDocument(handle: String): Boolean
}

internal object SafMoveRenameCoordinator {
    /**
     * Executes SAF move/rename with explicit `FLAG_SUPPORTS_RENAME` checks,
     * re-querying provider-returned URIs and preserving provider-adjusted display names.
     */
    fun moveOrRename(
        source: SafDocNode,
        fromParentHandle: String,
        targetParentHandle: String,
        requestedName: String,
        ops: SafMoveRenameOps,
    ): SafDocNode {
        if (fromParentHandle == targetParentHandle && requestedName == source.name) {
            return source
        }
        check(ops.childNamed(targetParentHandle, requestedName) == null) {
            "同步目录中已存在同名文件 $requestedName"
        }
        if (fromParentHandle == targetParentHandle) {
            check(source.supportsRename) { "此目录提供方不支持重命名文件" }
            return ops.renameDocument(source.handle, requestedName)
        }
        if (!source.supportsMove || ops.childNamed(targetParentHandle, source.name) != null) {
            check(!source.isDirectory) { "此目录提供方不支持移动文件夹" }
            val copied = ops.copyDocument(targetParentHandle, requestedName, source)
            try {
                check(ops.deleteDocument(source.handle)) { "无法删除原始文件" }
            } catch (error: Exception) {
                runCatching { ops.deleteDocument(copied.handle) }
                throw error
            }
            return copied
        }
        val moved = ops.moveDocument(source.handle, fromParentHandle, targetParentHandle)
        return try {
            if (requestedName == moved.name) {
                moved
            } else {
                check(moved.supportsRename) { "此目录提供方不支持重命名文件" }
                ops.renameDocument(moved.handle, requestedName)
            }
        } catch (error: Exception) {
            runCatching { ops.moveDocument(moved.handle, targetParentHandle, fromParentHandle) }
            throw error
        }
    }
}

/** Maps paths inside the selected tree to provider document IDs without using raw storage paths. */
internal class AndroidDocumentTreeBridgeImpl(context: Context) : AndroidDocumentTreeBridge {
    private val resolver = context.contentResolver
    private val pendingWrites = context.getSharedPreferences("sync_document_tree_writes", Context.MODE_PRIVATE)

    private data class Entry(val uri: Uri, val document: AndroidTreeDocument, val flags: Int) {
        val isDirectory get() = document.mimeType == Document.MIME_TYPE_DIR

        fun toSafNode(): SafDocNode = SafDocNode(
            handle = uri.toString(),
            name = document.name,
            mimeType = document.mimeType,
            size = document.size,
            modifiedAtMs = document.modifiedAtMs,
            isDirectory = isDirectory,
            supportsRename = flags and Document.FLAG_SUPPORTS_RENAME != 0,
            supportsMove = flags and Document.FLAG_SUPPORTS_MOVE != 0,
        )
    }

    private class MissingDocument(path: String) : IOException(path)

    override fun root(tree: String): AndroidTreeDocument = fromProvider {
        val grant = Uri.parse(tree)
        check(resolver.persistedUriPermissions.any { it.uri == grant && it.isReadPermission && it.isWritePermission }) {
            "同步目录授权已失效，请在设置中重新选择目录"
        }
        val entry = entry(rootUri(grant))
        check(entry.isDirectory && entry.flags and Document.FLAG_DIR_SUPPORTS_CREATE != 0) {
            "所选同步目录不支持写入"
        }
        recoverPendingWrite(grant)
        entry.document
    }

    override fun list(tree: String, folder: String): List<AndroidTreeDocument> = fromProvider {
        val grant = Uri.parse(tree)
        children(grant, resolve(grant, folder).uri).map(Entry::document)
    }

    override fun ensureFolder(tree: String, folder: String, name: String): AndroidTreeDocument = fromProvider {
        val grant = Uri.parse(tree)
        val parent = resolve(grant, folder).uri
        val entry = child(grant, parent, name)
            ?: entry(create(parent, Document.MIME_TYPE_DIR, name))
        check(entry.isDirectory && entry.document.name == name) { "无法创建同步目录 $name" }
        entry.document
    }

    override fun read(tree: String, file: String): ByteArray = fromProvider {
        readStream(resolve(Uri.parse(tree), file).uri).use { it.readBytes() }
    }

    override fun download(tree: String, file: String, destination: String): Unit = fromProvider {
        val source = resolve(Uri.parse(tree), file).uri
        val target = File(destination)
        target.parentFile?.mkdirs()
        try {
            readStream(source).use { input ->
                target.outputStream().use { output -> input.copyTo(output) }
            }
        } catch (error: Exception) {
            target.delete()
            throw error
        }
    }

    override fun upload(
        tree: String,
        folder: String,
        name: String,
        mimeType: String,
        bytes: ByteArray?,
        localPath: String?
    ): AndroidTreeDocument = fromProvider {
        val grant = Uri.parse(tree)
        val parent = resolve(grant, folder).uri
        write(grant, parent, name, mimeType) {
            if (bytes != null) bytes.inputStream() else File(checkNotNull(localPath)).inputStream()
        }.document
    }

    override fun moveDocument(
        tree: String, source: String, targetFolder: String, newName: String?
    ): AndroidTreeDocument = fromProvider {
        val grant = Uri.parse(tree)
        val current = resolve(grant, source)
        val from = resolve(grant, source.substringBeforeLast('/', "")).uri
        val target = resolve(grant, targetFolder).uri
        val name = newName ?: current.document.name
        val result = SafMoveRenameCoordinator.moveOrRename(
            source = current.toSafNode(),
            fromParentHandle = from.toString(),
            targetParentHandle = target.toString(),
            requestedName = name,
            ops = object : SafMoveRenameOps {
                override fun childNamed(parentHandle: String, name: String): SafDocNode? =
                    child(grant, Uri.parse(parentHandle), name)?.toSafNode()

                override fun renameDocument(handle: String, requestedName: String): SafDocNode =
                    renameUserDocument(Uri.parse(handle), requestedName).toSafNode()

                override fun moveDocument(
                    handle: String,
                    fromParentHandle: String,
                    targetParentHandle: String,
                ): SafDocNode {
                    val moved = DocumentsContract.moveDocument(
                        resolver,
                        Uri.parse(handle),
                        Uri.parse(fromParentHandle),
                        Uri.parse(targetParentHandle),
                    ) ?: throw IOException("无法移动 $source")
                    return entry(moved).toSafNode()
                }

                override fun copyDocument(
                    targetParentHandle: String,
                    requestedName: String,
                    source: SafDocNode,
                ): SafDocNode = write(
                    grant = grant,
                    parent = Uri.parse(targetParentHandle),
                    name = requestedName,
                    mimeType = source.mimeType,
                    requireExactName = false,
                ) { readStream(Uri.parse(source.handle)) }.toSafNode()

                override fun deleteDocument(handle: String): Boolean =
                    DocumentsContract.deleteDocument(resolver, Uri.parse(handle))
            },
        )
        AndroidTreeDocument(
            name = result.name,
            mimeType = result.mimeType,
            size = result.size,
            modifiedAtMs = result.modifiedAtMs,
        )
    }

    override fun delete(tree: String, file: String) = fromProvider {
        val document = resolve(Uri.parse(tree), file)
        check(DocumentsContract.deleteDocument(resolver, document.uri)) { "无法删除 $file" }
    }

    private fun write(
        grant: Uri,
        parent: Uri,
        name: String,
        mimeType: String,
        requireExactName: Boolean = true,
        openInput: () -> InputStream,
    ): Entry {
        recoverPendingWrite(grant)
        val existing = child(grant, parent, name)
        check(existing?.isDirectory != true) { "同步目录中已存在同名文件夹 $name" }
        val stagingName = "$TEMP_PREFIX${UUID.randomUUID()}"
        val backupName = "$stagingName-backup"
        val journal = JSONArray().put(parent.toString()).put(name).put(stagingName).toString()
        check(pendingWrites.edit().putString(grant.toString(), journal).commit()) { "无法记录同步文件写入" }
        try {
            val staged = create(parent, mimeType, stagingName)
            openInput().use { input ->
                val output = resolver.openOutputStream(staged, "wt") ?: throw IOException("无法写入 $name")
                output.use { input.copyTo(it) }
            }
            if (existing != null) renameExact(existing.uri, backupName)
            val published = renameUri(staged, name)
            val result = entry(published)
            if (requireExactName && result.document.name != name) {
                DocumentsContract.deleteDocument(resolver, published)
                throw IOException("目录提供方修改了同步文件名 $name")
            }
            check(result.document.name.isNotBlank() && !result.document.name.startsWith(TEMP_PREFIX)) {
                "目录提供方返回了无效的文件名"
            }
            return result
        } finally {
            recoverPendingWrite(grant)
        }
    }

    private fun recoverPendingWrite(grant: Uri) {
        val key = grant.toString()
        val recorded = pendingWrites.getString(key, null) ?: return
        val journal = JSONArray(recorded)
        val parent = Uri.parse(journal.getString(0))
        val targetName = journal.getString(1)
        val stagingName = journal.getString(2)
        val entries = children(grant, parent, includeTemporary = true)
        val backup = entries.singleOrNull { it.document.name == "$stagingName-backup" }
        if (backup != null) {
            if (entries.any { it.document.name == targetName }) {
                check(DocumentsContract.deleteDocument(resolver, backup.uri)) { "无法清理同步文件备份" }
            } else {
                renameExact(backup.uri, targetName)
            }
        }
        for (staged in entries.filter {
            it.document.name == stagingName || it.document.name.startsWith("$stagingName.")
        }) {
            check(DocumentsContract.deleteDocument(resolver, staged.uri)) { "无法清理同步临时文件" }
        }
        check(pendingWrites.edit().remove(key).commit()) { "无法清理同步文件写入记录" }
    }

    private fun resolve(grant: Uri, path: String): Entry {
        var uri = rootUri(grant)
        var result: Entry? = null
        if (path.isNotEmpty()) {
            for (segment in path.split('/')) {
                require(segment.isNotEmpty() && segment != "." && segment != "..")
                result = child(grant, uri, segment) ?: throw MissingDocument(path)
                uri = result.uri
            }
        }
        return result ?: entry(uri)
    }

    private fun rootUri(tree: Uri): Uri =
        DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))

    private fun children(tree: Uri, parent: Uri, includeTemporary: Boolean = false): List<Entry> {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getDocumentId(parent))
        return query(children) { cursor ->
            buildList {
                while (cursor.moveToNext()) {
                    if (includeTemporary || !cursor.getString(1).startsWith(TEMP_PREFIX)) {
                        add(cursor.toEntry(DocumentsContract.buildDocumentUriUsingTree(tree, cursor.getString(0))))
                    }
                }
            }
        }
    }

    private fun child(tree: Uri, parent: Uri, name: String): Entry? {
        val matches = children(tree, parent).filter { it.document.name == name }
        check(matches.size <= 1) { "同步目录中存在多个同名文件 $name" }
        return matches.firstOrNull()
    }

    private fun entry(uri: Uri): Entry = query(uri) { cursor ->
        if (!cursor.moveToFirst()) throw MissingDocument(uri.lastPathSegment.orEmpty())
        cursor.toEntry(uri)
    }

    private fun Cursor.toEntry(uri: Uri) = Entry(
        uri,
        AndroidTreeDocument(
            name = getString(1),
            mimeType = getString(2) ?: "application/octet-stream",
            size = if (isNull(3)) null else getLong(3),
            modifiedAtMs = if (isNull(4)) null else getLong(4)
        ),
        getInt(5)
    )

    private fun <T> query(uri: Uri, read: (Cursor) -> T): T =
        resolver.query(uri, COLUMNS, null, null, null)?.use { cursor ->
            val extras = cursor.extras
            extras.getString(DocumentsContract.EXTRA_ERROR)?.let { throw IOException(it) }
            check(!extras.getBoolean(DocumentsContract.EXTRA_LOADING)) { "同步目录仍在加载" }
            read(cursor)
        }
            ?: throw IOException("无法读取同步目录，请检查目录授权")

    private fun readStream(uri: Uri): InputStream =
        resolver.openInputStream(uri) ?: throw IOException("无法打开同步文件")

    private fun create(parent: Uri, mime: String, name: String): Uri =
        DocumentsContract.createDocument(resolver, parent, mime, name) ?: throw IOException("无法创建 $name")

    private fun renameUri(uri: Uri, name: String): Uri =
        DocumentsContract.renameDocument(resolver, uri, name) ?: throw IOException("无法重命名为 $name")

    private fun renameExact(uri: Uri, name: String): Entry {
        val renamed = entry(renameUri(uri, name))
        check(renamed.document.name == name) { "目录提供方修改了同步文件名 $name" }
        return renamed
    }

    private fun renameUserDocument(uri: Uri, name: String): Entry {
        val renamedUri = renameUri(uri, name)
        val renamed = entry(renamedUri)
        check(renamed.document.name.isNotBlank() && !renamed.document.name.startsWith(TEMP_PREFIX)) {
            "目录提供方返回了无效的文件名"
        }
        return renamed
    }

    private inline fun <T> fromProvider(block: () -> T): T = try {
        synchronized(providerLock) { block() }
    } catch (missing: MissingDocument) {
        throw CharkleFfiException.NotFound(missing.message.orEmpty())
    } catch (error: Exception) {
        throw CharkleFfiException.Core(error.message ?: "同步目录访问失败")
    }

    companion object {
        private val providerLock = Any()
        private const val TEMP_PREFIX = ".charkle-write-"
        private val COLUMNS = arrayOf(
            Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE,
            Document.COLUMN_SIZE, Document.COLUMN_LAST_MODIFIED, Document.COLUMN_FLAGS
        )
    }
}
