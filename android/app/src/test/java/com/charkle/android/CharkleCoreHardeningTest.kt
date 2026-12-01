package com.charkle.android

import com.charkle.android.core.AndroidSecretVaultImpl
import com.charkle.android.core.AssetDto
import com.charkle.android.core.COCOA_EPOCH_OFFSET_SECONDS
import com.charkle.android.core.CachedMediaPathsDto
import com.charkle.android.core.DriveAccountInfoDto
import com.charkle.android.core.DriveSyncConfigDto
import com.charkle.android.core.FilterCriteriaDto
import com.charkle.android.core.FolderDto
import com.charkle.android.core.LEGACY_PRIMARY_BACKEND_ID
import com.charkle.android.core.SyncBackendProfileDto
import com.charkle.android.core.SyncBackendStatusDto
import com.charkle.android.core.SyncStatusDto
import com.charkle.android.core.VaultBackingStore
import com.charkle.android.core.VaultKeyProvider
import com.charkle.android.core.enabledBackends
import com.charkle.android.core.foregroundSyncCooldownMs
import com.charkle.android.core.formatRelativeCocoaTime
import com.charkle.android.core.hasOnlyUnauthenticatedGoogleBackends
import com.charkle.android.core.resolvedBackends
import com.charkle.android.store.CharkleUiState
import com.charkle.android.store.LibraryScope
import com.charkle.android.store.MediaPathCache
import com.charkle.android.store.OAuthRedirectResult
import com.charkle.android.store.PendingPkceSession
import com.charkle.android.store.applyPrimaryGoogleDriveSettings
import com.charkle.android.store.buildEffectiveCriteria
import com.charkle.android.store.collectFolderSubtreeIds
import com.charkle.android.store.evaluateOAuthRedirect
import com.charkle.android.store.isLoopbackReturnRedirect
import com.charkle.android.store.maskGoogleClientId
import com.charkle.android.store.mergeSyncBackendUpsert
import com.charkle.android.store.removeSyncBackendFromConfig
import com.charkle.android.store.sanitizeStagedFileName
import com.charkle.android.system.calculateWidgetInSampleSize
import com.charkle.android.system.hasActiveSyncTarget
import com.charkle.android.system.pickWidgetAsset
import com.charkle.android.system.shouldRetrySyncError
import com.charkle.android.ui.settings.formatDriveQuotaBytes
import com.charkle.android.ui.settings.resolveGoogleSharedFolderId
import com.charkle.android.ui.settings.validateGoogleClientId
import com.charkle.android.ui.shell.countActiveViewAndFilterBadges
import com.charkle.android.ui.shell.resolveSyncSummary
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.UnrecoverableKeyException
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

class CharkleCoreHardeningTest {

    private class InMemoryVaultStore : VaultBackingStore {
        val data = mutableMapOf<String, String>()
        override fun getString(key: String): String? = data[key]
        override fun putString(key: String, value: String) {
            data[key] = value
        }
        override fun remove(key: String) {
            data.remove(key)
        }
        override fun clearAll() {
            data.clear()
        }
    }

    private class TestAesKeyProvider : VaultKeyProvider {
        var failNextGetWithKeyError: Boolean = false
        var resetCount: Int = 0
        private var currentKey: SecretKey = generateAes256()

        override fun getOrCreateKey(): SecretKey {
            if (failNextGetWithKeyError) {
                failNextGetWithKeyError = false
                throw UnrecoverableKeyException("Simulated Keystore invalidation")
            }
            return currentKey
        }

        override fun resetAndCreateKey(): SecretKey {
            resetCount += 1
            currentKey = generateAes256()
            return currentKey
        }

        fun rotateKeySilently() {
            currentKey = generateAes256()
        }

        private fun generateAes256(): SecretKey {
            val gen = KeyGenerator.getInstance("AES")
            gen.init(256)
            return gen.generateKey()
        }
    }

    @Test
    fun secretVaultRoundTripsAndRecoversFromCorruptionAndKeyInvalidation() {
        val backing = InMemoryVaultStore()
        val keyProvider = TestAesKeyProvider()
        val vault = AndroidSecretVaultImpl(backing, keyProvider)

        vault.setSecret("oauth.token", "令牌-abc-123")
        assertEquals("令牌-abc-123", vault.getSecret("oauth.token"))

        // Corrupted Base64 or truncated payload returns null and cleans up dead entry
        backing.putString("bad.entry", "!!!not-base64!!!")
        assertNull(vault.getSecret("bad.entry"))
        assertFalse(backing.data.containsKey("bad.entry"))

        // Simulate Auto-Backup restored ciphertext encrypted under a different hardware key
        keyProvider.rotateKeySilently()
        assertNull(vault.getSecret("oauth.token"))
        assertFalse("Unreadable foreign ciphertext must be purged", backing.data.containsKey("oauth.token"))

        // Simulate Keystore invalidation during setSecret -> self-heals by rotating key once
        keyProvider.failNextGetWithKeyError = true
        vault.setSecret("webdav.pass", "s3cr3t!")
        assertEquals(1, keyProvider.resetCount)
        assertEquals("s3cr3t!", vault.getSecret("webdav.pass"))

        // Simulate Keystore invalidation during getSecret -> does not crash, clears & rotates cleanly
        keyProvider.failNextGetWithKeyError = true
        assertNull(vault.getSecret("webdav.pass"))
        assertEquals(2, keyProvider.resetCount)
        assertTrue(backing.data.isEmpty())
    }

    @Test
    fun mediaPathCacheNormalizesUuidCaseAndHandlesEviction() {
        val cache = MediaPathCache(maxEntries = 4)
        val upper = "11111111-2222-3333-4444-555555555555"
        val lower = upper.lowercase()

        cache.putAll(
            mapOf(
                upper to CachedMediaPathsDto(
                    gridThumbPath = "/cache/Thumbnails/$upper.jpg",
                    previewThumbPath = "/cache/Previews/$upper.jpg",
                    originalPath = "/cache/Originals/$upper.png"
                )
            )
        )

        assertTrue(cache.contains(lower))
        assertEquals("/cache/Thumbnails/$upper.jpg", cache.thumbnailPath(lower, previewTier = false))
        assertEquals("/cache/Previews/$upper.jpg", cache.thumbnailPath(lower, previewTier = true))
        assertEquals("/cache/Originals/$upper.png", cache.originalOrThumbPath(lower))

        cache.clearOriginalPaths()
        assertEquals("/cache/Previews/$upper.jpg", cache.originalOrThumbPath(lower))
        assertEquals("/cache/Thumbnails/$upper.jpg", cache.thumbnailPath(lower, previewTier = false))

        cache.markResolvedEmpty(listOf("22222222-2222-2222-2222-222222222222"), emptyMap())
        assertTrue(cache.contains("22222222-2222-2222-2222-222222222222"))
        assertNull(cache.thumbnailPath("22222222-2222-2222-2222-222222222222", false))
    }

    @Test
    fun effectiveCriteriaResetsStaleScopeFlagsAcrossScopes() {
        val dirtyBase = FilterCriteriaDto(
            searchQuery = "poster",
            selectedColorHex = "#D4A373",
            onlyInbox = true,
            onlyUntagged = true,
            onlyRecentDays = 7,
            onlyTrashed = true,
            includeTrashed = true,
            folderId = "OLD-FOLDER"
        )

        val all = buildEffectiveCriteria(LibraryScope.AllItems, dirtyBase)
        assertEquals("poster", all.searchQuery)
        assertEquals("#D4A373", all.selectedColorHex)
        assertFalse(all.onlyInbox)
        assertFalse(all.onlyUntagged)
        assertNull(all.onlyRecentDays)
        assertFalse(all.onlyTrashed)
        assertFalse(all.includeTrashed)
        assertNull(all.folderId)

        val trash = buildEffectiveCriteria(LibraryScope.Trash, dirtyBase)
        assertTrue(trash.onlyTrashed)
        assertTrue(trash.includeTrashed)
        assertFalse(trash.onlyInbox)
        assertNull(trash.onlyRecentDays)

        val smart = buildEffectiveCriteria(LibraryScope.SmartFolder("SF-1"), dirtyBase)
        assertFalse(smart.onlyTrashed)
        assertFalse(smart.includeTrashed)
        assertNull(smart.folderId)
        assertEquals("poster", smart.searchQuery)
    }

    @Test
    fun folderSubtreeCollectionHandlesCyclesAndNestedDescendants() {
        val folders = listOf(
            FolderDto(id = "aaa", name = "Root", parentId = null),
            FolderDto(id = "bbb", name = "Child", parentId = "AAA"),
            FolderDto(id = "ccc", name = "GrandChild", parentId = "bbb"),
            FolderDto(id = "ddd", name = "CycleBack", parentId = "CCC")
        )
        val subtree = collectFolderSubtreeIds("aaa", folders)
        assertEquals(setOf("AAA", "BBB", "CCC", "DDD"), subtree)
    }

    @Test
    fun oauthRedirectEvaluationCoversCancelExpiryMismatchAndSuccess() {
        val session = PendingPkceSession(
            codeVerifier = "verifier_123",
            state = "state_abc",
            redirectUri = "charkle-android://oauth/callback",
            expiresAtMs = 10_000L
        )

        val denied = evaluateOAuthRedirect(null, "state_abc", "access_denied", session, 5_000L)
        assertTrue(denied is OAuthRedirectResult.Failed && denied.clearSession)

        val mismatch = evaluateOAuthRedirect("code_1", "wrong_state", null, session, 5_000L)
        assertTrue(mismatch is OAuthRedirectResult.Failed && !mismatch.clearSession)

        val expired = evaluateOAuthRedirect("code_1", "state_abc", null, session, 20_000L)
        assertTrue(expired is OAuthRedirectResult.Failed && expired.clearSession)

        val missingSession = evaluateOAuthRedirect("code_1", "state_abc", null, null, 5_000L)
        assertTrue(missingSession is OAuthRedirectResult.Failed)

        val ok = evaluateOAuthRedirect(" code_1 ", "state_abc", null, session, 9_000L)
        assertTrue(ok is OAuthRedirectResult.Authorized)
        assertEquals("code_1", (ok as OAuthRedirectResult.Authorized).code)

        // Loopback completion return URI must NOT be misclassified as an OAuth cancellation
        assertTrue(isLoopbackReturnRedirect("/loopback-complete", null, null))
        assertTrue(isLoopbackReturnRedirect("/loopback-complete/", "", ""))
        assertFalse(isLoopbackReturnRedirect("/loopback-complete", "code_1", null))
        assertFalse(isLoopbackReturnRedirect("/loopback-complete", null, "access_denied"))
        assertFalse(isLoopbackReturnRedirect("/callback", null, null))
    }

    @Test
    fun googleDesktopCredentialValidationQuotaAndSharedFolderHelpersWork() {
        assertNull(validateGoogleClientId("1234567890-abcdef123456.apps.googleusercontent.com"))
        assertTrue(validateGoogleClientId("") != null)
        assertTrue(validateGoogleClientId("1234567890-bad space.apps.googleusercontent.com") != null)
        assertTrue(validateGoogleClientId("1234567890.example.com") != null)

        assertEquals(
            "1234567890-a…sercontent.com",
            maskGoogleClientId("1234567890-abcdef123456.apps.googleusercontent.com")
        )
        assertEquals("short-id", maskGoogleClientId("short-id"))

        assertEquals(
            "1AbCdEfGhIjKlMnOpQrStUvWx",
            resolveGoogleSharedFolderId("https://drive.google.com/drive/folders/1AbCdEfGhIjKlMnOpQrStUvWx?usp=sharing")
        )
        assertEquals(
            "1AbCdEfGhIjKlMnOpQrStUvWx",
            resolveGoogleSharedFolderId("https://drive.google.com/open?id=1AbCdEfGhIjKlMnOpQrStUvWx")
        )
        assertEquals(
            "1AbCdEfGhIjKlMnOpQrStUvWx",
            resolveGoogleSharedFolderId("1AbCdEfGhIjKlMnOpQrStUvWx")
        )
        assertNull(resolveGoogleSharedFolderId("https://example.com/not-a-drive-folder"))
        assertNull(resolveGoogleSharedFolderId("invalid link with spaces"))
        assertNull(resolveGoogleSharedFolderId("short"))

        assertEquals("0 B", formatDriveQuotaBytes(0L))
        assertEquals("7.0 GB", formatDriveQuotaBytes(7L * 1024L * 1024L * 1024L))
        assertEquals("5.0 TB", formatDriveQuotaBytes(5L * 1024L * 1024L * 1024L * 1024L))
    }

    @Test
    fun stagedFileNameSanitizationPreservesChineseAndDerivesExtension() {
        assertEquals("建筑参考.png", sanitizeStagedFileName("建筑参考.png", "jpeg"))
        assertEquals("海报参考.webp", sanitizeStagedFileName("海报参考", "webp"))
        assertEquals("evil.png", sanitizeStagedFileName("../../evil.png", "png"))
        assertEquals("capture_123.pdf", sanitizeStagedFileName(null, "pdf", fallbackTimestampMs = 123L))
    }

    @Test
    fun syncWorkerTargetAndRetryPoliciesAreAccurate() {
        assertFalse(hasActiveSyncTarget(DriveSyncConfigDto(mode = "localOnly", localLibraryPath = "")))
        assertTrue(hasActiveSyncTarget(DriveSyncConfigDto(mode = "localOnly", localLibraryPath = "/storage/emulated/0/Charkle")))
        assertTrue(
            hasActiveSyncTarget(
                DriveSyncConfigDto(
                    mode = "localOnly",
                    backends = listOf(
                        SyncBackendProfileDto(id = "1", mode = "webDAV", isEnabled = true)
                    )
                )
            )
        )
        assertFalse(
            hasActiveSyncTarget(
                DriveSyncConfigDto(
                    mode = "localOnly",
                    backends = listOf(
                        SyncBackendProfileDto(id = "1", mode = "webDAV", isEnabled = false)
                    )
                )
            )
        )

        assertTrue(shouldRetrySyncError(RuntimeException("Connection reset by peer"), runAttemptCount = 0))
        assertFalse(shouldRetrySyncError(RuntimeException("Connection reset by peer"), runAttemptCount = 3))
        assertFalse(shouldRetrySyncError(RuntimeException("Google 授权失败"), runAttemptCount = 0))
        assertFalse(shouldRetrySyncError(RuntimeException("Not configured"), runAttemptCount = 0))
        assertFalse(hasActiveSyncTarget(DriveSyncConfigDto(mode = "localOnly", localLibraryPath = "./Charkle")))
        assertTrue(hasActiveSyncTarget(DriveSyncConfigDto(mode = "directAPIWithGDirect", backends = emptyList())))
    }

    @Test
    fun resolvedBackendsAndMutationsPreserveImplicitGoogleDriveBackend() {
        val defaultGoogle = DriveSyncConfigDto(
            mode = "directAPIWithGDirect",
            rootFolderName = "Charkle",
            localLibraryPath = "./Charkle",
            backends = emptyList()
        )
        val resolved = defaultGoogle.resolvedBackends()
        assertEquals(1, resolved.size)
        assertEquals(LEGACY_PRIMARY_BACKEND_ID, resolved[0].id)
        assertEquals("directAPIWithGDirect", resolved[0].mode)
        assertTrue(resolved[0].isEnabled)
        assertTrue(resolved[0].isPrimary)
        assertEquals(1, defaultGoogle.enabledBackends().size)

        // Adding WebDAV preserves the legacy primary Google Drive backend instead of dropping it
        val webdav = SyncBackendProfileDto(
            id = "22222222-3333-4444-5555-666666666666",
            name = "Studio NAS",
            mode = "webDAV",
            isEnabled = true,
            isPrimary = false,
            webdavServerUrl = "https://dav.example.com/charkle"
        )
        val dual = mergeSyncBackendUpsert(defaultGoogle, webdav)
        assertEquals(2, dual.backends.size)
        assertEquals(LEGACY_PRIMARY_BACKEND_ID, dual.backends[0].id)
        assertTrue(dual.backends[0].isPrimary)
        assertEquals("directAPIWithGDirect", dual.mode)
        assertEquals(webdav.id, dual.backends[1].id)
        assertFalse(dual.backends[1].isPrimary)

        // Toggling the default Google backend OFF keeps it listed but yields 0 enabled backends
        val paused = mergeSyncBackendUpsert(defaultGoogle, resolved[0].copy(isEnabled = false))
        assertEquals(1, paused.backends.size)
        assertFalse(paused.backends[0].isEnabled)
        assertTrue(paused.enabledBackends().isEmpty())

        // Removing the sole backend cleanly resets to localOnly with empty path (no "./Charkle" leak)
        val cleared = removeSyncBackendFromConfig(defaultGoogle, LEGACY_PRIMARY_BACKEND_ID)
        assertEquals("localOnly", cleared.mode)
        assertEquals("", cleared.localLibraryPath)
        assertTrue(cleared.backends.isEmpty())
        assertTrue(cleared.resolvedBackends().isEmpty())
        assertFalse(hasActiveSyncTarget(cleared))

        // Updating rootFolderName / sharedFolder on legacy default materializes backend cleanly
        val updatedPath = applyPrimaryGoogleDriveSettings(
            current = defaultGoogle,
            rootFolderName = "Design/Charkle",
            sharedFolderUrlOrId = "1AbCdEfGhIjKlMnOpQrStUvWx"
        )
        assertEquals(1, updatedPath.backends.size)
        assertEquals(LEGACY_PRIMARY_BACKEND_ID, updatedPath.backends[0].id)
        assertEquals("Design/Charkle", updatedPath.rootFolderName)
        assertEquals("Design/Charkle", updatedPath.backends[0].rootFolderName)
        assertEquals("1AbCdEfGhIjKlMnOpQrStUvWx", updatedPath.sharedFolderUrlOrId)
        assertEquals("1AbCdEfGhIjKlMnOpQrStUvWx", updatedPath.backends[0].sharedFolderUrlOrId)
    }

    @Test
    fun syncSummaryAndGoogleAuthStateReflectSignedInDefaultBackend() {
        val defaultGoogle = DriveSyncConfigDto(
            mode = "directAPIWithGDirect",
            rootFolderName = "Charkle",
            backends = emptyList()
        )
        val signedOutStatus = SyncStatusDto(
            activeMode = "directAPIWithGDirect",
            account = null,
            backendStatuses = listOf(
                SyncBackendStatusDto(
                    backendId = LEGACY_PRIMARY_BACKEND_ID,
                    name = "Google Drive",
                    mode = "directAPIWithGDirect",
                    isEnabled = true,
                    isPrimary = true,
                    account = null
                )
            )
        )
        assertTrue(defaultGoogle.hasOnlyUnauthenticatedGoogleBackends(signedOutStatus))
        val (signedOutLabel, signedOutBusy, signedOutErr) = resolveSyncSummary(
            CharkleUiState(syncConfig = defaultGoogle, syncStatus = signedOutStatus)
        )
        assertEquals("Google Drive 未登录", signedOutLabel)
        assertFalse(signedOutBusy)
        assertFalse(signedOutErr)

        // Exact user scenario: signed in to Google Drive while syncConfig.backends is still empty
        val signedInAccount = DriveAccountInfoDto(
            displayName = "Designer",
            email = "designer@example.com",
            storageUsedBytes = 7_000_000_000L,
            storageLimitBytes = 5_000_000_000_000L,
            source = "Google Drive API v3"
        )
        val connectedStatus = signedOutStatus.copy(
            account = signedInAccount,
            backendStatuses = listOf(
                signedOutStatus.backendStatuses[0].copy(account = signedInAccount)
            )
        )
        assertFalse(defaultGoogle.hasOnlyUnauthenticatedGoogleBackends(connectedStatus))
        assertEquals(
            "Google Drive 已连接",
            resolveSyncSummary(CharkleUiState(syncConfig = defaultGoogle, syncStatus = connectedStatus)).first
        )

        val syncedStatus = connectedStatus.copy(lastSyncedAt = 780_000_000.0)
        assertEquals(
            "Google Drive 已同步",
            resolveSyncSummary(CharkleUiState(syncConfig = defaultGoogle, syncStatus = syncedStatus)).first
        )

        val pendingStatus = syncedStatus.copy(pendingOpCount = 4)
        assertEquals(
            "Google Drive 待传 4",
            resolveSyncSummary(CharkleUiState(syncConfig = defaultGoogle, syncStatus = pendingStatus)).first
        )

        // Relative Cocoa time & foreground cooldown helpers
        val nowUnixMs = 1_796_018_165_000L
        val nowCocoa = (nowUnixMs / 1000.0) - COCOA_EPOCH_OFFSET_SECONDS
        assertEquals("刚刚", formatRelativeCocoaTime(nowCocoa - 20.0, nowUnixMs))
        assertEquals("5 分钟前", formatRelativeCocoaTime(nowCocoa - 300.0, nowUnixMs))
        assertEquals("2 小时前", formatRelativeCocoaTime(nowCocoa - 7200.0, nowUnixMs))
        assertEquals("3 天前", formatRelativeCocoaTime(nowCocoa - 3 * 86400.0, nowUnixMs))
        assertNull(formatRelativeCocoaTime(null, nowUnixMs))
        assertNull(formatRelativeCocoaTime(Double.NaN, nowUnixMs))

        assertNull(foregroundSyncCooldownMs(0))
        assertEquals(120_000L, foregroundSyncCooldownMs(120))
        assertEquals(300_000L, foregroundSyncCooldownMs(600))
        assertEquals(600_000L, foregroundSyncCooldownMs(3600))
    }

    @Test
    fun widgetBitmapSamplingAndAssetSelectionPreventOomAndRepeats() {
        assertEquals(1, calculateWidgetInSampleSize(400, 300, maxSide = 480))
        assertEquals(2, calculateWidgetInSampleSize(1200, 900, maxSide = 480))
        assertEquals(4, calculateWidgetInSampleSize(3840, 2160, maxSide = 480))
        assertEquals(1, calculateWidgetInSampleSize(0, -10, maxSide = 480))

        val a = AssetDto(id = "AAAA", title = "A")
        val b = AssetDto(id = "BBBB", title = "B")
        assertNull(pickWidgetAsset(emptyList(), null))
        assertEquals(a, pickWidgetAsset(listOf(a), "AAAA"))
        assertEquals(b, pickWidgetAsset(listOf(a, b), "aaaa", picker = { it.first() }))
    }

    @Test
    fun viewAndFilterBadgeCountIncludesActiveBrowseScopeAndFilters() {
        val empty = FilterCriteriaDto()
        assertEquals(0, countActiveViewAndFilterBadges(LibraryScope.AllItems, empty))
        assertEquals(1, countActiveViewAndFilterBadges(LibraryScope.Recent, empty))
        assertEquals(1, countActiveViewAndFilterBadges(LibraryScope.Folder("folder-1"), empty))
        assertEquals(1, countActiveViewAndFilterBadges(LibraryScope.Trash, empty))

        val filtered = FilterCriteriaDto(
            selectedColorHex = "#2A60E0",
            kinds = setOf("image"),
            minRating = 4
        )
        assertEquals(3, countActiveViewAndFilterBadges(LibraryScope.AllItems, filtered))
        assertEquals(4, countActiveViewAndFilterBadges(LibraryScope.Folder("folder-1"), filtered))
    }
}
