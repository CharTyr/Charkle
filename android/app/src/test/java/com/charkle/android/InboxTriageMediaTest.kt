package com.charkle.android

import com.charkle.android.core.AssetDto
import com.charkle.android.core.AssetRichMetadataDto
import com.charkle.android.core.GitHubRepoDto
import com.charkle.android.core.SocialPostDto
import com.charkle.android.ui.inbox.InboxHeroMediaKind
import com.charkle.android.ui.inbox.InboxVideoPlaybackTier
import com.charkle.android.ui.inbox.classifyInboxHeroMedia
import com.charkle.android.ui.inbox.resolveInboxVideoPlaybackTier
import org.junit.Assert.assertEquals
import org.junit.Test

class InboxTriageMediaTest {

    @Test
    fun classifyInboxHeroMediaRoutesVideosImagesAndPosterAssetsCorrectly() {
        val bilibiliBookmark = AssetDto(
            id = "bili-1",
            title = "B站测试视频",
            fileName = "B站测试视频.md",
            mediaKind = "webBookmark",
            mimeType = "text/markdown",
            sourceUrl = "https://www.bilibili.com/video/BV1xx411c7mD",
            richMetadata = AssetRichMetadataDto(
                socialPost = SocialPostDto(
                    platform = "bilibili",
                    hasVideo = true,
                    videoId = "BV1xx411c7mD",
                    originalUrl = "https://www.bilibili.com/video/BV1xx411c7mD"
                )
            )
        )
        assertEquals(InboxHeroMediaKind.VideoBookmark, classifyInboxHeroMedia(bilibiliBookmark))

        val youtubeBookmark = AssetDto(
            id = "yt-1",
            title = "YouTube Video",
            fileName = "yt.url",
            mediaKind = "webBookmark",
            mimeType = "text/plain",
            sourceUrl = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        )
        assertEquals(InboxHeroMediaKind.VideoBookmark, classifyInboxHeroMedia(youtubeBookmark))

        val localVideo = AssetDto(
            id = "vid-1",
            title = "Motion Clip",
            fileName = "clip.mp4",
            mediaKind = "video",
            mimeType = "video/mp4"
        )
        assertEquals(InboxHeroMediaKind.LocalVideo, classifyInboxHeroMedia(localVideo))

        val image = AssetDto(
            id = "img-1",
            title = "Poster",
            fileName = "poster.png",
            mediaKind = "image",
            mimeType = "image/png"
        )
        assertEquals(InboxHeroMediaKind.DirectImage, classifyInboxHeroMedia(image))

        val gif = AssetDto(
            id = "gif-1",
            title = "Loop",
            fileName = "loop.gif",
            mediaKind = "animatedImage",
            mimeType = "image/gif"
        )
        assertEquals(InboxHeroMediaKind.DirectImage, classifyInboxHeroMedia(gif))

        val githubBookmark = AssetDto(
            id = "gh-1",
            title = "Repo",
            fileName = "repo.md",
            mediaKind = "webBookmark",
            mimeType = "text/markdown",
            sourceUrl = "https://github.com/example/repo",
            richMetadata = AssetRichMetadataDto(
                githubRepo = GitHubRepoDto(owner = "example", repo = "repo", fullName = "example/repo")
            )
        )
        assertEquals(InboxHeroMediaKind.PosterAsset, classifyInboxHeroMedia(githubBookmark))

        val pdfDoc = AssetDto(
            id = "doc-1",
            title = "Deck",
            fileName = "deck.pdf",
            mediaKind = "document",
            mimeType = "application/pdf"
        )
        assertEquals(InboxHeroMediaKind.PosterAsset, classifyInboxHeroMedia(pdfDoc))
    }

    @Test
    fun resolveInboxVideoPlaybackTierHandlesOnlineBookmarkAndEmbedFallback() {
        // Initial active state before playback plan returns -> Resolving
        assertEquals(
            InboxVideoPlaybackTier.Resolving,
            resolveInboxVideoPlaybackTier(
                isLocalOnlyVideo = false,
                hasBoundLocalVideo = false,
                localVideoResolved = false,
                loadingLocalVideo = false,
                preferEmbedPlayer = false,
                nativeOnlineFailed = false,
                hasNativeOnlineStreams = false,
                hasValidEmbed = false,
                resolvingOnlinePlan = false,
                hasOnlinePlanAttempted = false,
                isPlaybackActive = true
            )
        )

        // Native online DASH/HLS/progressive streams ready -> OnlineStream
        assertEquals(
            InboxVideoPlaybackTier.OnlineStream,
            resolveInboxVideoPlaybackTier(
                isLocalOnlyVideo = false,
                hasBoundLocalVideo = false,
                localVideoResolved = false,
                loadingLocalVideo = false,
                preferEmbedPlayer = false,
                nativeOnlineFailed = false,
                hasNativeOnlineStreams = true,
                hasValidEmbed = true,
                resolvingOnlinePlan = false,
                hasOnlinePlanAttempted = true,
                isPlaybackActive = true
            )
        )

        // Native online failed with official embed available -> EmbeddedWebView
        assertEquals(
            InboxVideoPlaybackTier.EmbeddedWebView,
            resolveInboxVideoPlaybackTier(
                isLocalOnlyVideo = false,
                hasBoundLocalVideo = false,
                localVideoResolved = false,
                loadingLocalVideo = false,
                preferEmbedPlayer = false,
                nativeOnlineFailed = true,
                hasNativeOnlineStreams = true,
                hasValidEmbed = true,
                resolvingOnlinePlan = false,
                hasOnlinePlanAttempted = true,
                isPlaybackActive = true
            )
        )

        // Attempted with neither native streams nor embed -> Fallback
        assertEquals(
            InboxVideoPlaybackTier.Fallback,
            resolveInboxVideoPlaybackTier(
                isLocalOnlyVideo = false,
                hasBoundLocalVideo = false,
                localVideoResolved = false,
                loadingLocalVideo = false,
                preferEmbedPlayer = false,
                nativeOnlineFailed = false,
                hasNativeOnlineStreams = false,
                hasValidEmbed = false,
                resolvingOnlinePlan = false,
                hasOnlinePlanAttempted = true,
                isPlaybackActive = true
            )
        )
    }

    @Test
    fun resolveInboxVideoPlaybackTierHandlesLocalVideosAndBoundFallback() {
        // Standalone local video loading -> Resolving
        assertEquals(
            InboxVideoPlaybackTier.Resolving,
            resolveInboxVideoPlaybackTier(
                isLocalOnlyVideo = true,
                hasBoundLocalVideo = false,
                localVideoResolved = false,
                loadingLocalVideo = true,
                preferEmbedPlayer = false,
                nativeOnlineFailed = false,
                hasNativeOnlineStreams = false,
                hasValidEmbed = false,
                resolvingOnlinePlan = false,
                hasOnlinePlanAttempted = false,
                isPlaybackActive = true
            )
        )

        // Standalone local video ready -> LocalFile
        assertEquals(
            InboxVideoPlaybackTier.LocalFile,
            resolveInboxVideoPlaybackTier(
                isLocalOnlyVideo = true,
                hasBoundLocalVideo = false,
                localVideoResolved = true,
                loadingLocalVideo = false,
                preferEmbedPlayer = false,
                nativeOnlineFailed = false,
                hasNativeOnlineStreams = false,
                hasValidEmbed = false,
                resolvingOnlinePlan = false,
                hasOnlinePlanAttempted = false,
                isPlaybackActive = true
            )
        )

        // Bound-local video bookmark falls back to OnlineStream if local original unavailable
        assertEquals(
            InboxVideoPlaybackTier.OnlineStream,
            resolveInboxVideoPlaybackTier(
                isLocalOnlyVideo = false,
                hasBoundLocalVideo = true,
                localVideoResolved = false,
                loadingLocalVideo = false,
                preferEmbedPlayer = false,
                nativeOnlineFailed = false,
                hasNativeOnlineStreams = true,
                hasValidEmbed = true,
                resolvingOnlinePlan = false,
                hasOnlinePlanAttempted = true,
                isPlaybackActive = true
            )
        )
    }
}
