package com.charkle.android.core

import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.int
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.sqrt

/**
 * Compact normalized triangle mesh (`[-1, 1]` centered) parsed offline on IO threads from
 * `.obj`, `.stl` (binary & ASCII), and `.glb` (glTF 2.0 binary) files.
 */
data class Parsed3DMesh(
    /** Packed xyz vertex positions: `[x0, y0, z0, x1, y1, z1, ...]` normalized into `[-1, 1]`. */
    val vertices: FloatArray,
    /** Triangle index triples `[a0, b0, c0, ...]`. */
    val indices: IntArray,
    val formatLabel: String,
    val originalTriangleCount: Int
) {
    val vertexCount: Int get() = vertices.size / 3
    val triangleCount: Int get() = indices.size / 3
}

object Model3DMeshParser {
    private const val MAX_RENDER_TRIANGLES = 18_000
    private val gltfJson = Json { ignoreUnknownKeys = true; isLenient = true }

    fun parseFile(file: File, formatHint: String? = null): Parsed3DMesh? {
        if (!file.isFile || file.length() <= 0L || file.length() > 64L * 1024L * 1024L) {
            return null
        }
        val ext = (formatHint ?: file.extension).trim().trimStart('.').lowercase(Locale.ROOT)
        return runCatching {
            when (ext) {
                "obj" -> parseObj(file.readText(Charsets.UTF_8))
                "stl" -> parseStl(file.readBytes())
                "glb" -> parseGlb(file.readBytes())
                else -> null
            }
        }.getOrNull()
    }

    fun parseObj(source: String): Parsed3DMesh? {
        val rawVerts = ArrayList<Float>(1024)
        val rawIndices = ArrayList<Int>(2048)

        source.lineSequence().forEach { rawLine ->
            val line = rawLine.substringBefore('#').trim()
            if (line.isEmpty()) return@forEach
            if (line.startsWith("v ")) {
                val parts = line.split(Regex("\\s+"))
                if (parts.size >= 4) {
                    val x = parts[1].toFloatOrNull() ?: return@forEach
                    val y = parts[2].toFloatOrNull() ?: return@forEach
                    val z = parts[3].toFloatOrNull() ?: return@forEach
                    rawVerts.add(x)
                    rawVerts.add(y)
                    rawVerts.add(z)
                }
            } else if (line.startsWith("f ")) {
                val parts = line.split(Regex("\\s+"))
                val vertCount = rawVerts.size / 3
                if (parts.size >= 4 && vertCount > 0) {
                    val faceVerts = IntArray(parts.size - 1)
                    var valid = true
                    for (i in 1 until parts.size) {
                        val token = parts[i].substringBefore('/')
                        val rawIdx = token.toIntOrNull()
                        if (rawIdx == null || rawIdx == 0) {
                            valid = false
                            break
                        }
                        val resolved = if (rawIdx > 0) rawIdx - 1 else vertCount + rawIdx
                        if (resolved !in 0 until vertCount) {
                            valid = false
                            break
                        }
                        faceVerts[i - 1] = resolved
                    }
                    if (valid) {
                        for (i in 1 until faceVerts.size - 1) {
                            rawIndices.add(faceVerts[0])
                            rawIndices.add(faceVerts[i])
                            rawIndices.add(faceVerts[i + 1])
                        }
                    }
                }
            }
        }
        return normalizeMesh(rawVerts.toFloatArray(), rawIndices.toIntArray(), "OBJ")
    }

    fun parseStl(bytes: ByteArray): Parsed3DMesh? {
        if (bytes.size < 15) return null
        val isLikelyBinary = if (bytes.size >= 84) {
            val triCount = ByteBuffer.wrap(bytes, 80, 4).order(ByteOrder.LITTLE_ENDIAN).int.toLong() and 0xFFFFFFFFL
            val expectedLen = 84L + triCount * 50L
            triCount > 0L && (expectedLen == bytes.size.toLong() || expectedLen == bytes.size.toLong() - 1L)
        } else {
            false
        }
        return if (isLikelyBinary) {
            parseBinaryStl(bytes)
        } else {
            parseAsciiStl(bytes.toString(Charsets.UTF_8)) ?: if (bytes.size >= 84) parseBinaryStl(bytes) else null
        }
    }

    private fun parseBinaryStl(bytes: ByteArray): Parsed3DMesh? {
        if (bytes.size < 84) return null
        val buf = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        buf.position(80)
        val totalTris = (buf.int.toLong() and 0xFFFFFFFFL).toInt().coerceAtLeast(0)
        val maxAvailable = ((bytes.size - 84) / 50).coerceAtLeast(0)
        val triCount = minOf(totalTris, maxAvailable)
        if (triCount == 0) return null

        val stride = max(1, (triCount + MAX_RENDER_TRIANGLES - 1) / MAX_RENDER_TRIANGLES)
        val outTris = (triCount + stride - 1) / stride
        val verts = FloatArray(outTris * 9)
        val indices = IntArray(outTris * 3)
        var vCursor = 0
        var iCursor = 0

        for (t in 0 until triCount) {
            val offset = 84 + t * 50
            if (t % stride != 0) continue
            buf.position(offset + 12) // skip facet normal
            val baseVertexIdx = vCursor / 3
            repeat(3) {
                verts[vCursor++] = buf.float
                verts[vCursor++] = buf.float
                verts[vCursor++] = buf.float
            }
            indices[iCursor++] = baseVertexIdx
            indices[iCursor++] = baseVertexIdx + 1
            indices[iCursor++] = baseVertexIdx + 2
        }
        return normalizeMesh(verts.copyOf(vCursor), indices.copyOf(iCursor), "STL", triCount)
    }

    private fun parseAsciiStl(text: String): Parsed3DMesh? {
        val rawVerts = ArrayList<Float>(1024)
        text.lineSequence().forEach { rawLine ->
            val line = rawLine.trim()
            if (line.startsWith("vertex ", ignoreCase = true)) {
                val parts = line.split(Regex("\\s+"))
                if (parts.size >= 4) {
                    val x = parts[1].toFloatOrNull() ?: return@forEach
                    val y = parts[2].toFloatOrNull() ?: return@forEach
                    val z = parts[3].toFloatOrNull() ?: return@forEach
                    rawVerts.add(x)
                    rawVerts.add(y)
                    rawVerts.add(z)
                }
            }
        }
        val triCount = rawVerts.size / 9
        if (triCount == 0) return null
        val indices = IntArray(triCount * 3) { it }
        return normalizeMesh(rawVerts.toFloatArray(), indices, "STL", triCount)
    }

    fun parseGlb(bytes: ByteArray): Parsed3DMesh? {
        if (bytes.size < 20) return null
        val buf = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        val magic = buf.int
        if (magic != 0x46546C67) return null // "glTF"
        val version = buf.int
        if (version != 2) return null
        buf.int // total length

        var jsonText: String? = null
        var binChunk: ByteArray? = null
        while (buf.remaining() >= 8) {
            val chunkLen = buf.int
            val chunkType = buf.int
            if (chunkLen < 0 || chunkLen > buf.remaining()) break
            val chunkData = ByteArray(chunkLen)
            buf.get(chunkData)
            when (chunkType) {
                0x4E4F534A -> jsonText = String(chunkData, Charsets.UTF_8) // JSON
                0x004E4942 -> binChunk = chunkData // BIN
            }
        }
        val root = jsonText?.let { runCatching { gltfJson.parseToJsonElement(it).jsonObject }.getOrNull() }
            ?: return null
        val bin = binChunk ?: return null

        val accessors = root["accessors"]?.jsonArray ?: return null
        val bufferViews = root["bufferViews"]?.jsonArray ?: return null
        val meshes = root["meshes"]?.jsonArray ?: return null

        val allVerts = ArrayList<Float>(2048)
        val allIndices = ArrayList<Int>(4096)

        for (meshElem in meshes) {
            val primitives = meshElem.jsonObject["primitives"]?.jsonArray ?: continue
            for (primElem in primitives) {
                val primObj = primElem.jsonObject
                val mode = primObj["mode"]?.jsonPrimitive?.intOrNull ?: 4
                if (mode != 4) continue // TRIANGLES only
                val posAccIdx = primObj["attributes"]?.jsonObject?.get("POSITION")?.jsonPrimitive?.intOrNull
                    ?: continue
                val posAcc = accessors.getOrNull(posAccIdx)?.jsonObject ?: continue
                val posBvIdx = posAcc["bufferView"]?.jsonPrimitive?.intOrNull ?: continue
                val posCount = posAcc["count"]?.jsonPrimitive?.intOrNull ?: continue
                val posCompType = posAcc["componentType"]?.jsonPrimitive?.intOrNull ?: continue
                if (posCompType != 5126 || posCount <= 0) continue // FLOAT

                val posBv = bufferViews.getOrNull(posBvIdx)?.jsonObject ?: continue
                val posBvOffset = posBv["byteOffset"]?.jsonPrimitive?.intOrNull ?: 0
                val posAccOffset = posAcc["byteOffset"]?.jsonPrimitive?.intOrNull ?: 0
                val posStride = posBv["byteStride"]?.jsonPrimitive?.intOrNull ?: 12
                val baseOffset = posBvOffset + posAccOffset
                if (baseOffset < 0 || baseOffset + (posCount - 1) * posStride + 12 > bin.size) continue

                val baseVertexIndex = allVerts.size / 3
                val binBuf = ByteBuffer.wrap(bin).order(ByteOrder.LITTLE_ENDIAN)
                for (v in 0 until posCount) {
                    val o = baseOffset + v * posStride
                    allVerts.add(binBuf.getFloat(o))
                    allVerts.add(binBuf.getFloat(o + 4))
                    allVerts.add(binBuf.getFloat(o + 8))
                }

                val idxAccIdx = primObj["indices"]?.jsonPrimitive?.intOrNull
                if (idxAccIdx != null) {
                    val idxAcc = accessors.getOrNull(idxAccIdx)?.jsonObject ?: continue
                    val idxBvIdx = idxAcc["bufferView"]?.jsonPrimitive?.intOrNull ?: continue
                    val idxCount = idxAcc["count"]?.jsonPrimitive?.intOrNull ?: continue
                    val idxCompType = idxAcc["componentType"]?.jsonPrimitive?.intOrNull ?: continue
                    val idxBv = bufferViews.getOrNull(idxBvIdx)?.jsonObject ?: continue
                    val idxStart = (idxBv["byteOffset"]?.jsonPrimitive?.intOrNull ?: 0) +
                        (idxAcc["byteOffset"]?.jsonPrimitive?.intOrNull ?: 0)
                    val elemSize = when (idxCompType) {
                        5121 -> 1
                        5123 -> 2
                        5125 -> 4
                        else -> continue
                    }
                    if (idxStart < 0 || idxStart + idxCount * elemSize > bin.size) continue
                    for (k in 0 until (idxCount / 3) * 3) {
                        val o = idxStart + k * elemSize
                        val rawIdx = when (idxCompType) {
                            5121 -> bin[o].toInt() and 0xFF
                            5123 -> binBuf.getShort(o).toInt() and 0xFFFF
                            5125 -> binBuf.getInt(o)
                            else -> 0
                        }
                        if (rawIdx in 0 until posCount) {
                            allIndices.add(baseVertexIndex + rawIdx)
                        }
                    }
                } else {
                    for (k in 0 until (posCount / 3) * 3) {
                        allIndices.add(baseVertexIndex + k)
                    }
                }
            }
        }
        return normalizeMesh(allVerts.toFloatArray(), allIndices.toIntArray(), "GLB")
    }

    private fun normalizeMesh(
        vertices: FloatArray,
        indices: IntArray,
        formatLabel: String,
        originalTriangleCountOverride: Int? = null
    ): Parsed3DMesh? {
        if (vertices.size < 9 || indices.size < 3) return null
        val totalTris = indices.size / 3
        val decimatedIndices = if (totalTris > MAX_RENDER_TRIANGLES) {
            val stride = max(1, (totalTris + MAX_RENDER_TRIANGLES - 1) / MAX_RENDER_TRIANGLES)
            val kept = IntArray(((totalTris + stride - 1) / stride) * 3)
            var cursor = 0
            for (t in 0 until totalTris) {
                if (t % stride != 0) continue
                kept[cursor++] = indices[t * 3]
                kept[cursor++] = indices[t * 3 + 1]
                kept[cursor++] = indices[t * 3 + 2]
            }
            kept.copyOf(cursor)
        } else {
            indices
        }

        var minX = Float.POSITIVE_INFINITY
        var maxX = Float.NEGATIVE_INFINITY
        var minY = Float.POSITIVE_INFINITY
        var maxY = Float.NEGATIVE_INFINITY
        var minZ = Float.POSITIVE_INFINITY
        var maxZ = Float.NEGATIVE_INFINITY

        var i = 0
        while (i + 2 < vertices.size) {
            val x = vertices[i]
            val y = vertices[i + 1]
            val z = vertices[i + 2]
            if (x.isFinite() && y.isFinite() && z.isFinite()) {
                if (x < minX) minX = x
                if (x > maxX) maxX = x
                if (y < minY) minY = y
                if (y > maxY) maxY = y
                if (z < minZ) minZ = z
                if (z > maxZ) maxZ = z
            }
            i += 3
        }
        if (!minX.isFinite()) return null

        val cx = (minX + maxX) * 0.5f
        val cy = (minY + maxY) * 0.5f
        val cz = (minZ + maxZ) * 0.5f
        val span = maxOf(abs(maxX - minX), abs(maxY - minY), abs(maxZ - minZ), 1e-5f)
        val invScale = 1.65f / span

        val normalized = FloatArray(vertices.size)
        var v = 0
        while (v + 2 < vertices.size) {
            normalized[v] = ((vertices[v] - cx) * invScale).takeIf { it.isFinite() } ?: 0f
            normalized[v + 1] = ((vertices[v + 1] - cy) * invScale).takeIf { it.isFinite() } ?: 0f
            normalized[v + 2] = ((vertices[v + 2] - cz) * invScale).takeIf { it.isFinite() } ?: 0f
            v += 3
        }

        return Parsed3DMesh(
            vertices = normalized,
            indices = decimatedIndices,
            formatLabel = formatLabel,
            originalTriangleCount = originalTriangleCountOverride ?: totalTris
        )
    }
}

/** Utility helper to compute unit normal length safely. */
internal fun safeNormalize3(nx: Float, ny: Float, nz: Float): Triple<Float, Float, Float> {
    val len = sqrt(nx * nx + ny * ny + nz * nz)
    return if (len > 1e-6f) Triple(nx / len, ny / len, nz / len) else Triple(0f, 0f, 1f)
}
