/**
 * Pure URL detection, bookmark collection page detection, canonical deduplication keys,
 * server URL normalization, hex color & filename utilities.
 * Shared across Chrome and Safari extension builds.
 */

import {
  buildCreatorRootFolderName,
  detectBlueskyProfileUrl,
  detectInstagramProfileUrl,
  detectPixivCollectionUrl,
  detectThreadsProfileUrl,
  detectXAuthorProfileUrl,
} from './social-collectors.js';

const X_HOSTS = new Set([
  'x.com',
  'twitter.com',
  'mobile.x.com',
  'mobile.twitter.com',
  'www.x.com',
  'www.twitter.com',
  'fxtwitter.com',
  'www.fxtwitter.com',
  'vxtwitter.com',
  'www.vxtwitter.com',
  'fixupx.com',
  'www.fixupx.com',
  'fixvx.com',
  'www.fixvx.com',
]);

const BSKY_HOSTS = new Set(['bsky.app', 'www.bsky.app']);

const THREADS_HOSTS = new Set([
  'threads.net',
  'www.threads.net',
  'threads.com',
  'www.threads.com',
]);

const XHS_HOSTS = new Set([
  'xiaohongshu.com',
  'www.xiaohongshu.com',
  'm.xiaohongshu.com',
]);

const XHS_SHORT_HOSTS = new Set(['xhslink.com', 'www.xhslink.com']);

const DOUYIN_HOSTS = new Set([
  'douyin.com',
  'www.douyin.com',
  'm.douyin.com',
  'iesdouyin.com',
  'www.iesdouyin.com',
]);

const DOUYIN_SHORT_HOSTS = new Set(['v.douyin.com', 'www.v.douyin.com']);

const PIXIV_HOSTS = new Set(['pixiv.net', 'www.pixiv.net', 'touch.pixiv.net']);

const INSTAGRAM_HOSTS = new Set(['instagram.com', 'www.instagram.com', 'm.instagram.com']);

const YOUTUBE_HOSTS = new Set([
  'youtube.com',
  'www.youtube.com',
  'm.youtube.com',
  'music.youtube.com',
  'youtu.be',
  'www.youtu.be',
  'youtube-nocookie.com',
  'www.youtube-nocookie.com',
]);

const BILIBILI_HOSTS = new Set(['bilibili.com', 'www.bilibili.com', 'm.bilibili.com']);
const BILIBILI_SHORT_HOSTS = new Set(['b23.tv', 'www.b23.tv', 'bili2233.cn', 'www.bili2233.cn']);

const GITHUB_HOSTS = new Set(['github.com', 'www.github.com']);

const GITHUB_RESERVED_OWNERS = new Set([
  'settings',
  'explore',
  'issues',
  'pulls',
  'gist',
  'orgs',
  'marketplace',
  'sponsors',
  'topics',
  'trending',
  'collections',
  'events',
  'notifications',
  'login',
  'signup',
  'join',
  'about',
  'pricing',
  'features',
  'enterprise',
  'team',
  'security',
  'customer-stories',
  'readme',
  'codespaces',
  'copilot',
  'apps',
  'new',
  'search',
  'stars',
  'watching',
  'organizations',
  'users',
]);

const DIRECT_IMAGE_EXTS = new Set([
  'jpg',
  'jpeg',
  'png',
  'webp',
  'gif',
  'apng',
  'avif',
  'bmp',
  'svg',
  'heic',
  'heif',
]);

const MIME_TO_EXT = {
  'image/jpeg': 'jpg',
  'image/jpg': 'jpg',
  'image/png': 'png',
  'image/webp': 'webp',
  'image/gif': 'gif',
  'image/apng': 'apng',
  'image/avif': 'avif',
  'image/svg+xml': 'svg',
  'image/bmp': 'bmp',
  'image/tiff': 'tiff',
  'image/heic': 'heic',
  'image/heif': 'heif',
};

export function isValidXhsNoteId(candidate) {
  return typeof candidate === 'string' && /^[a-zA-Z0-9]{16,40}$/.test(candidate);
}

export function isValidDouyinAwemeId(candidate) {
  return typeof candidate === 'string' && /^\d{15,22}$/.test(candidate.trim());
}

export function isValidYouTubeVideoId(candidate) {
  return typeof candidate === 'string' && /^[a-zA-Z0-9_-]{11}$/.test(candidate.trim());
}

export function extractBilibiliBvid(segment) {
  const clean = String(segment ?? '').trim().replace(/^\/+|\/+$/g, '');
  if (/^[bB][vV][a-zA-Z0-9]{10}$/.test(clean)) {
    return `BV${clean.slice(2)}`;
  }
  return null;
}

export function extractBilibiliAid(segment) {
  const clean = String(segment ?? '').trim().replace(/^\/+|\/+$/g, '').toLowerCase();
  if (/^av\d+$/.test(clean)) {
    return clean.slice(2);
  }
  return null;
}

/**
 * Normalizes a user-supplied Charkle server URL (Desktop loopback or self-hosted Web).
 */
export function normalizeServerUrl(raw) {
  const trimmed = String(raw ?? '').trim();
  if (!trimmed) return '';

  let candidate = trimmed;
  const hasExplicitScheme = /^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(candidate);
  const hasNonHttpColonScheme = /^[a-zA-Z][a-zA-Z0-9+.-]*:(?!\d)/.test(candidate);

  if (!hasExplicitScheme && !hasNonHttpColonScheme) {
    const looksLocal =
      /^(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/i.test(
        candidate,
      );
    candidate = `${looksLocal ? 'http' : 'https'}://${candidate}`;
  }

  try {
    const u = new URL(candidate);
    if (u.protocol !== 'http:' && u.protocol !== 'https:') return '';
    if (!u.hostname) return '';
    const pathname = u.pathname.replace(/\/+$/, '');
    return `${u.origin}${pathname}`;
  } catch {
    return '';
  }
}

export function isCapturablePageUrl(rawUrl) {
  try {
    const u = new URL(String(rawUrl ?? '').trim());
    return u.protocol === 'http:' || u.protocol === 'https:';
  } catch {
    return false;
  }
}

export function isSameOriginUrl(urlA, urlB) {
  try {
    const a = new URL(String(urlA ?? '').trim());
    const b = new URL(String(urlB ?? '').trim());
    return a.origin === b.origin;
  } catch {
    return false;
  }
}

function normalizeCandidateWebUrl(rawUrl) {
  const trimmed = String(rawUrl ?? '').trim();
  if (!trimmed) return '';
  if (trimmed.startsWith('//')) return `https:${trimmed}`;
  return trimmed;
}

/**
 * Classifies a URL into rich Charkle sources (X, Xiaohongshu, Douyin, Threads, Bluesky, GitHub Repo, or Web Bookmark).
 */
export function detectSpecialSource(rawUrl) {
  let u;
  try {
    u = new URL(normalizeCandidateWebUrl(rawUrl));
  } catch {
    return {
      kind: 'unknown',
      label: '网页书签',
      badgeText: '网页',
      actionLabel: '收藏当前网页',
      hostname: '',
    };
  }

  if (u.protocol !== 'http:' && u.protocol !== 'https:') {
    return {
      kind: 'unsupported',
      label: '不支持的页面',
      badgeText: '内部页面',
      actionLabel: '无法收藏此页面',
      hostname: u.protocol.replace(/:$/, ''),
    };
  }

  const host = u.hostname.toLowerCase();
  const parts = u.pathname.split('/').filter(Boolean);

  // X / Twitter status
  if (X_HOSTS.has(host)) {
    if (
      parts.length >= 4 &&
      parts[0].toLowerCase() === 'i' &&
      parts[1].toLowerCase() === 'web' &&
      parts[2].toLowerCase() === 'status' &&
      /^\d{1,24}$/.test(parts[3])
    ) {
      return {
        kind: 'x',
        label: 'X 推文',
        badgeText: 'X 推文',
        actionLabel: '收藏 X 推文',
        hostname: 'x.com',
        handle: 'i',
        postID: parts[3],
      };
    }
    if (
      parts.length >= 3 &&
      (parts[1].toLowerCase() === 'status' || parts[1].toLowerCase() === 'statuses') &&
      /^\d{1,24}$/.test(parts[2])
    ) {
      return {
        kind: 'x',
        label: 'X 推文',
        badgeText: 'X 推文',
        actionLabel: '收藏 X 推文',
        hostname: 'x.com',
        handle: parts[0].replace(/^@/, ''),
        postID: parts[2],
      };
    }
  }

  // Xiaohongshu note or short share link
  if (XHS_SHORT_HOSTS.has(host) && parts.length >= 1) {
    return {
      kind: 'xiaohongshu',
      label: '小红书笔记',
      badgeText: '小红书笔记',
      actionLabel: '收藏小红书笔记',
      hostname: 'xhslink.com',
      postID: parts.join('/'),
    };
  }
  if (XHS_HOSTS.has(host)) {
    let noteID = null;
    if (parts.length >= 2 && parts[0].toLowerCase() === 'explore' && isValidXhsNoteId(parts[1])) {
      noteID = parts[1];
    } else if (
      parts.length >= 3 &&
      parts[0].toLowerCase() === 'discovery' &&
      parts[1].toLowerCase() === 'item' &&
      isValidXhsNoteId(parts[2])
    ) {
      noteID = parts[2];
    } else if (
      parts.length >= 4 &&
      parts[0].toLowerCase() === 'user' &&
      parts[1].toLowerCase() === 'profile' &&
      isValidXhsNoteId(parts[3])
    ) {
      noteID = parts[3];
    }
    if (noteID) {
      return {
        kind: 'xiaohongshu',
        label: '小红书笔记',
        badgeText: '小红书笔记',
        actionLabel: '收藏小红书笔记',
        hostname: 'xiaohongshu.com',
        postID: noteID,
      };
    }
  }

  // Douyin video / photo-note / modal post or v.douyin.com short share link
  if (DOUYIN_SHORT_HOSTS.has(host) && parts.length >= 1) {
    return {
      kind: 'douyin',
      label: '抖音作品',
      badgeText: '抖音作品',
      actionLabel: '收藏抖音作品',
      hostname: 'v.douyin.com',
      postID: parts.join('/'),
    };
  }
  if (DOUYIN_HOSTS.has(host)) {
    let awemeID = null;
    if (
      parts.length >= 2 &&
      (parts[0].toLowerCase() === 'video' || parts[0].toLowerCase() === 'note') &&
      isValidDouyinAwemeId(parts[1])
    ) {
      awemeID = parts[1];
    } else if (
      parts.length >= 3 &&
      parts[0].toLowerCase() === 'share' &&
      (parts[1].toLowerCase() === 'video' || parts[1].toLowerCase() === 'note') &&
      isValidDouyinAwemeId(parts[2])
    ) {
      awemeID = parts[2];
    } else {
      const modalId = (u.searchParams.get('modal_id') || '').trim();
      if (isValidDouyinAwemeId(modalId)) {
        awemeID = modalId;
      }
    }
    if (awemeID) {
      return {
        kind: 'douyin',
        label: '抖音作品',
        badgeText: '抖音作品',
        actionLabel: '收藏抖音作品',
        hostname: 'douyin.com',
        postID: awemeID,
      };
    }
  }

  // Bluesky post
  if (BSKY_HOSTS.has(host)) {
    if (parts.length >= 4 && parts[0] === 'profile' && parts[2] === 'post') {
      return {
        kind: 'bluesky',
        label: 'Bluesky 贴文',
        badgeText: 'Bluesky',
        actionLabel: '收藏 Bluesky 贴文',
        hostname: 'bsky.app',
        handle: parts[1].replace(/^@/, ''),
        postID: parts[3],
      };
    }
  }

  // Threads post
  if (THREADS_HOSTS.has(host)) {
    if (parts.length >= 3 && parts[0].startsWith('@') && parts[1] === 'post') {
      return {
        kind: 'threads',
        label: 'Threads 贴文',
        badgeText: 'Threads',
        actionLabel: '收藏 Threads 贴文',
        hostname: 'threads.net',
        handle: parts[0].slice(1),
        postID: parts[2],
      };
    }
    if (parts.length >= 2 && parts[0] === 't') {
      return {
        kind: 'threads',
        label: 'Threads 贴文',
        badgeText: 'Threads',
        actionLabel: '收藏 Threads 贴文',
        hostname: 'threads.net',
        handle: 'threads',
        postID: parts[1],
      };
    }
  }

  // Pixiv artwork
  if (PIXIV_HOSTS.has(host)) {
    const artIdx = parts.findIndex((seg) => seg.toLowerCase() === 'artworks');
    if (artIdx >= 0 && parts[artIdx + 1] && /^\d{1,16}$/.test(parts[artIdx + 1])) {
      return {
        kind: 'pixiv',
        label: 'Pixiv 作品',
        badgeText: 'Pixiv 作品',
        actionLabel: '收藏 Pixiv 作品',
        hostname: 'pixiv.net',
        postID: parts[artIdx + 1],
      };
    }
    if (parts[0]?.toLowerCase() === 'member_illust.php') {
      const id = (u.searchParams.get('illust_id') || '').trim();
      if (/^\d{1,16}$/.test(id)) {
        return {
          kind: 'pixiv',
          label: 'Pixiv 作品',
          badgeText: 'Pixiv 作品',
          actionLabel: '收藏 Pixiv 作品',
          hostname: 'pixiv.net',
          postID: id,
        };
      }
    }
  }

  // Instagram post / reel
  if (INSTAGRAM_HOSTS.has(host)) {
    const igIdx = parts.findIndex((seg) => ['p', 'reel', 'reels', 'tv'].includes(seg.toLowerCase()));
    if (igIdx >= 0 && parts[igIdx + 1] && /^[a-zA-Z0-9_-]{4,40}$/.test(parts[igIdx + 1])) {
      return {
        kind: 'instagram',
        label: 'Instagram 贴文',
        badgeText: 'Instagram',
        actionLabel: '收藏 Instagram 贴文',
        hostname: 'instagram.com',
        postID: parts[igIdx + 1],
      };
    }
  }

  // YouTube video (watch, youtu.be, shorts, live, embed)
  if (YOUTUBE_HOSTS.has(host)) {
    let ytId = null;
    if (host === 'youtu.be' || host === 'www.youtu.be') {
      if (parts[0] && isValidYouTubeVideoId(parts[0])) ytId = parts[0];
    } else {
      const qv = (u.searchParams.get('v') || '').trim();
      if (isValidYouTubeVideoId(qv)) {
        ytId = qv;
      } else if (
        parts.length >= 2 &&
        ['shorts', 'live', 'embed', 'v'].includes(parts[0].toLowerCase()) &&
        isValidYouTubeVideoId(parts[1])
      ) {
        ytId = parts[1];
      }
    }
    if (ytId) {
      return {
        kind: 'youtube',
        label: 'YouTube 视频',
        badgeText: 'YouTube 视频',
        actionLabel: '收藏 YouTube 视频',
        hostname: 'youtube.com',
        postID: ytId,
      };
    }
  }

  // Bilibili video (/video/BV..., /video/av..., ?bvid=BV..., b23.tv/...)
  if (BILIBILI_SHORT_HOSTS.has(host) && parts.length >= 1) {
    const code = parts[0];
    const bvid = extractBilibiliBvid(code);
    const aid = extractBilibiliAid(code);
    return {
      kind: 'bilibili',
      label: 'B 站视频',
      badgeText: 'B站视频',
      actionLabel: '收藏 B 站视频',
      hostname: bvid || aid ? 'bilibili.com' : 'b23.tv',
      postID: bvid || (aid ? `av${aid}` : code),
      isShortLink: !bvid && !aid,
    };
  }
  if (BILIBILI_HOSTS.has(host)) {
    const rawPage = Number.parseInt(u.searchParams.get('p') || '', 10);
    const page = Number.isFinite(rawPage) && rawPage > 1 ? rawPage : null;
    let bvid = null;
    let aid = null;
    for (const seg of parts) {
      bvid = extractBilibiliBvid(seg);
      if (bvid) break;
      aid = extractBilibiliAid(seg);
      if (aid) break;
    }
    if (!bvid && !aid) {
      const qBvid = u.searchParams.get('bvid');
      if (qBvid) bvid = extractBilibiliBvid(qBvid);
    }
    if (!bvid && !aid) {
      const qAid = (u.searchParams.get('aid') || u.searchParams.get('avid') || '').trim();
      aid = extractBilibiliAid(qAid) || (/^\d+$/.test(qAid) ? qAid : null);
    }
    if (bvid || aid) {
      return {
        kind: 'bilibili',
        label: 'B 站视频',
        badgeText: 'B站视频',
        actionLabel: '收藏 B 站视频',
        hostname: 'bilibili.com',
        postID: bvid || `av${aid}`,
        page,
      };
    }
    // Bilibili Bangumi / Cheese watch pages
    if (
      parts.length >= 3 &&
      ['bangumi', 'cheese'].includes(parts[0].toLowerCase()) &&
      parts[1].toLowerCase() === 'play' &&
      /^(ep|ss)\d+/i.test(parts[2])
    ) {
      return {
        kind: 'video',
        label: '在线视频',
        badgeText: '视频',
        actionLabel: '收藏在线视频',
        hostname: 'bilibili.com',
        postID: parts[2],
      };
    }
  }

  // Generic dedicated video watch pages (Vimeo, Dailymotion, Twitch, Niconico, AcFun, Tencent/iQiyi/Youku, TikTok)
  const isGenericVideoWatchPage =
    ((host === 'vimeo.com' || host === 'www.vimeo.com') &&
      parts.some((seg) => /^\d{5,14}$/.test(seg))) ||
    (host === 'player.vimeo.com' &&
      parts.length >= 2 &&
      parts[0].toLowerCase() === 'video' &&
      /^\d+$/.test(parts[1])) ||
    ((host === 'dailymotion.com' || host === 'www.dailymotion.com' || host === 'm.dailymotion.com') &&
      parts.length >= 2 &&
      parts[0].toLowerCase() === 'video') ||
    ((host === 'dai.ly' || host === 'www.dai.ly') && parts.length >= 1) ||
    ((host === 'twitch.tv' || host === 'www.twitch.tv' || host === 'm.twitch.tv') &&
      parts.length >= 2 &&
      parts[0].toLowerCase() === 'videos' &&
      /^\d+$/.test(parts[1])) ||
    (host === 'clips.twitch.tv' && parts.length >= 1) ||
    ((host === 'nicovideo.jp' || host === 'www.nicovideo.jp' || host === 'sp.nicovideo.jp') &&
      parts.length >= 2 &&
      parts[0].toLowerCase() === 'watch') ||
    (host === 'nico.ms' && parts.length >= 1 && /^(sm|nm|so)/i.test(parts[0])) ||
    ((host === 'acfun.cn' || host === 'www.acfun.cn' || host === 'm.acfun.cn') &&
      parts.length >= 2 &&
      parts[0].toLowerCase() === 'v' &&
      /^ac/i.test(parts[1])) ||
    (host === 'v.qq.com' &&
      parts.length >= 2 &&
      parts[0].toLowerCase() === 'x' &&
      ['cover', 'page'].includes(parts[1].toLowerCase())) ||
    ((host === 'iqiyi.com' || host === 'www.iqiyi.com' || host === 'm.iqiyi.com') &&
      parts.length >= 1 &&
      /^v_/i.test(parts[0])) ||
    (host === 'v.youku.com' && parts.length >= 1 && parts[0].toLowerCase() === 'v_show') ||
    ((host === 'tiktok.com' || host === 'www.tiktok.com' || host === 'm.tiktok.com') &&
      parts.some((seg) => seg.toLowerCase() === 'video'));
  if (isGenericVideoWatchPage) {
    return {
      kind: 'video',
      label: '在线视频',
      badgeText: '视频',
      actionLabel: '收藏在线视频',
      hostname: host.replace(/^www\./, ''),
    };
  }

  // GitHub repository
  if (GITHUB_HOSTS.has(host) && parts.length >= 2) {
    const owner = parts[0];
    const repo = parts[1].replace(/\.git$/i, '');
    const isValidRepoPath =
      parts.length === 2 || (parts.length >= 4 && parts[2].toLowerCase() === 'tree');
    if (
      !GITHUB_RESERVED_OWNERS.has(owner.toLowerCase()) &&
      repo &&
      !repo.startsWith('.') &&
      isValidRepoPath
    ) {
      return {
        kind: 'github',
        label: 'GitHub 仓库',
        badgeText: 'GitHub 仓库',
        actionLabel: '收藏 GitHub 仓库',
        hostname: 'github.com',
        owner,
        repo,
      };
    }
  }

  return {
    kind: 'web',
    label: '网页书签',
    badgeText: '网页书签',
    actionLabel: '收藏当前网页',
    hostname: host.replace(/^www\./, ''),
  };
}

/**
 * Detects whether the active page is a supported X Bookmarks / History / Likes or Xiaohongshu Collection / Board page
 * eligible for one-click batch bookmark import.
 */
export function detectBookmarkCollectionPage(rawUrl) {
  let u;
  try {
    u = new URL(normalizeCandidateWebUrl(rawUrl));
  } catch {
    return {
      supported: false,
      isCollectionRoute: false,
      platform: null,
      pageKind: null,
      label: '',
      suggestedFolderName: '',
    };
  }
  if (u.protocol !== 'http:' && u.protocol !== 'https:') {
    return {
      supported: false,
      isCollectionRoute: false,
      platform: null,
      pageKind: null,
      label: '',
      suggestedFolderName: '',
    };
  }

  const host = u.hostname.toLowerCase();
  const parts = u.pathname.split('/').filter(Boolean);
  const p0 = (parts[0] || '').toLowerCase();
  const p1 = (parts[1] || '').toLowerCase();
  const p2 = (parts[2] || '').toLowerCase();

  if (X_HOSTS.has(host)) {
    // Classic & folder bookmarks: /i/bookmarks, /i/bookmarks/all, /i/bookmarks/<folderId>
    if (parts.length >= 2 && p0 === 'i' && p1 === 'bookmarks') {
      const folderId = parts[2] && p2 !== 'all' ? parts[2] : null;
      return {
        supported: true,
        isCollectionRoute: true,
        platform: 'x',
        pageKind: folderId ? 'bookmark_folder' : 'bookmarks',
        label: folderId ? 'X 书签文件夹' : 'X 书签收藏页',
        suggestedFolderName: 'X 书签',
      };
    }
    // X 2026 unified History hub (Bookmarks / Likes / Videos / Articles): /i/history*
    if (parts.length >= 2 && p0 === 'i' && p1 === 'history') {
      if (p2 === 'likes') {
        return {
          supported: true,
          isCollectionRoute: true,
          platform: 'x',
          pageKind: 'likes',
          label: 'X 历史 · 喜欢',
          suggestedFolderName: 'X 喜欢',
        };
      }
      if (p2 === 'bookmarks' || !p2) {
        return {
          supported: true,
          isCollectionRoute: true,
          platform: 'x',
          pageKind: p2 === 'bookmarks' ? 'bookmarks' : 'history',
          label: p2 === 'bookmarks' ? 'X 书签收藏页' : 'X 历史 · 书签',
          suggestedFolderName: 'X 书签',
        };
      }
      return {
        supported: true,
        isCollectionRoute: true,
        platform: 'x',
        pageKind: 'history',
        label: 'X 历史列表',
        suggestedFolderName: 'X 书签',
      };
    }
    // Profile-scoped bookmarks / likes / history: /<handle>/bookmarks, /<handle>/likes, /<handle>/history
    if (parts.length >= 2 && p1 === 'bookmarks') {
      return {
        supported: true,
        isCollectionRoute: true,
        platform: 'x',
        pageKind: 'bookmarks',
        label: 'X 书签收藏页',
        suggestedFolderName: 'X 书签',
      };
    }
    if (parts.length >= 2 && p1 === 'likes') {
      return {
        supported: true,
        isCollectionRoute: true,
        platform: 'x',
        pageKind: 'likes',
        label: 'X 喜欢列表',
        suggestedFolderName: 'X 喜欢',
      };
    }
    if (parts.length >= 2 && p1 === 'history') {
      return {
        supported: true,
        isCollectionRoute: true,
        platform: 'x',
        pageKind: 'history',
        label: 'X 历史 · 书签',
        suggestedFolderName: 'X 书签',
      };
    }
    // Lists: /i/lists/<listId>
    if (parts.length >= 3 && p0 === 'i' && p1 === 'lists') {
      return {
        supported: true,
        isCollectionRoute: true,
        platform: 'x',
        pageKind: 'list',
        label: 'X 列表',
        suggestedFolderName: 'X 书签',
      };
    }
    // Author profile / media pages: /<handle>, /<handle>/media, /<handle>/highlights, /<handle>/with_replies
    const authorProfile = detectXAuthorProfileUrl(u.href);
    if (authorProfile) {
      return {
        supported: true,
        isCollectionRoute: true,
        platform: 'x',
        pageKind: 'author_media',
        authorHandle: authorProfile.handle,
        isMediaTab: authorProfile.isMediaTab,
        label: `X 作者媒体 · @${authorProfile.handle}`,
        suggestedFolderName: `@${authorProfile.handle}`,
      };
    }
  }

  if (XHS_HOSTS.has(host)) {
    // Profile pages: /user/profile/<uid> (with optional ?tab=collect|like or non-note sub-route)
    if (
      parts.length >= 3 &&
      p0 === 'user' &&
      p1 === 'profile' &&
      !(parts.length >= 4 && isValidXhsNoteId(parts[3]))
    ) {
      const tab = (u.searchParams.get('tab') || parts[3] || '').toLowerCase();
      if (tab === 'collect' || tab === 'fav' || tab === 'favorite' || tab === 'favorites') {
        return {
          supported: true,
          isCollectionRoute: true,
          platform: 'xiaohongshu',
          pageKind: 'collect',
          label: '小红书收藏页',
          suggestedFolderName: '小红书收藏',
        };
      }
      if (tab === 'like' || tab === 'likes') {
        return {
          supported: true,
          isCollectionRoute: true,
          platform: 'xiaohongshu',
          pageKind: 'likes',
          label: '小红书点赞页',
          suggestedFolderName: '小红书点赞',
        };
      }
      return {
        supported: true,
        isCollectionRoute: true,
        platform: 'xiaohongshu',
        pageKind: 'profile',
        label: '小红书个人主页（自动切至收藏）',
        suggestedFolderName: '小红书收藏',
      };
    }
    if (
      parts.length >= 1 &&
      (p0 === 'board' || p0 === 'collection' || p0 === 'collections' || p0 === 'collect')
    ) {
      return {
        supported: true,
        isCollectionRoute: true,
        platform: 'xiaohongshu',
        pageKind: 'board',
        label: '小红书收藏专辑',
        suggestedFolderName: '小红书收藏',
      };
    }
  }

  // Douyin favorites, collection folders, likes & author profile (1:1 aligned with Xiaohongshu)
  if (DOUYIN_HOSTS.has(host)) {
    const isSingleDouyinPost =
      (parts.length >= 2 && (p0 === 'video' || p0 === 'note') && isValidDouyinAwemeId(parts[1])) ||
      (parts.length >= 3 && p0 === 'share' && (p1 === 'video' || p1 === 'note') && isValidDouyinAwemeId(parts[2]));
    if (!isSingleDouyinPost) {
      const showTab = (u.searchParams.get('showTab') || u.searchParams.get('tab') || '').toLowerCase();
      const collectsId = (u.searchParams.get('collects_id') || u.searchParams.get('collection_id') || '').trim();
      if (parts.length >= 2 && p0 === 'user') {
        const userSeg = parts[1];
        if (
          showTab === 'favorite_collection' ||
          showTab === 'collect' ||
          showTab === 'collection' ||
          showTab === 'favorites' ||
          Boolean(collectsId)
        ) {
          return {
            supported: true,
            isCollectionRoute: true,
            platform: 'douyin',
            pageKind: collectsId ? 'board' : 'collect',
            authorHandle: userSeg === 'self' ? '' : userSeg,
            collectionId: collectsId || null,
            label: collectsId ? '抖音收藏夹' : '抖音收藏页',
            suggestedFolderName: '抖音收藏',
          };
        }
        if (showTab === 'like' || showTab === 'likes') {
          return {
            supported: true,
            isCollectionRoute: true,
            platform: 'douyin',
            pageKind: 'likes',
            authorHandle: userSeg === 'self' ? '' : userSeg,
            label: '抖音喜欢页',
            suggestedFolderName: '抖音喜欢',
          };
        }
        return {
          supported: true,
          isCollectionRoute: true,
          platform: 'douyin',
          pageKind: 'profile',
          authorHandle: userSeg === 'self' ? '' : userSeg,
          label: userSeg === 'self' ? '抖音个人主页（自动切至收藏）' : '抖音作者主页',
          suggestedFolderName: '抖音收藏',
        };
      }
      if (parts.length >= 1 && (p0 === 'collection' || p0 === 'collects' || p0 === 'favorites')) {
        return {
          supported: true,
          isCollectionRoute: true,
          platform: 'douyin',
          pageKind: 'board',
          collectionId: parts[1] || collectsId || null,
          label: '抖音收藏夹',
          suggestedFolderName: '抖音收藏',
        };
      }
    }
  }

  // Bluesky author profile / media / likes
  const bskyProfile = detectBlueskyProfileUrl(u.href);
  if (bskyProfile) {
    return {
      supported: true,
      isCollectionRoute: true,
      platform: 'bluesky',
      pageKind: bskyProfile.pageKind,
      authorHandle: bskyProfile.handle,
      isMediaTab: bskyProfile.isMediaTab,
      label: bskyProfile.isLikes
        ? `Bluesky 喜欢 · @${bskyProfile.handle}`
        : `Bluesky 作者媒体 · @${bskyProfile.handle}`,
      suggestedFolderName: bskyProfile.isLikes
        ? 'Bluesky 喜欢'
        : buildCreatorRootFolderName('bluesky', bskyProfile.handle),
    };
  }

  // Pixiv artist works & bookmarks
  const pixivPage = detectPixivCollectionUrl(u.href);
  if (pixivPage) {
    const isBookmarks = pixivPage.pageKind === 'bookmarks';
    const filterLabel =
      pixivPage.workFilter === 'illusts'
        ? '插画'
        : pixivPage.workFilter === 'manga'
          ? '漫画'
          : '全部作品';
    return {
      supported: true,
      isCollectionRoute: true,
      platform: 'pixiv',
      pageKind: pixivPage.pageKind,
      authorHandle: pixivPage.userId,
      workFilter: pixivPage.workFilter,
      bookmarkTag: pixivPage.bookmarkTag,
      rest: pixivPage.rest,
      label: isBookmarks
        ? pixivPage.bookmarkTag
          ? `Pixiv 收藏 · #${pixivPage.bookmarkTag}`
          : 'Pixiv 收藏作品'
        : `Pixiv 画师${filterLabel}`,
      suggestedFolderName: isBookmarks
        ? pixivPage.bookmarkTag
          ? `Pixiv 收藏 · ${pixivPage.bookmarkTag}`
          : 'Pixiv 收藏'
        : `Pixiv #${pixivPage.userId}`,
    };
  }

  // Threads author profile / saved / liked
  const threadsPage = detectThreadsProfileUrl(u.href);
  if (threadsPage) {
    const isAuthor = threadsPage.pageKind === 'author_media';
    return {
      supported: true,
      isCollectionRoute: true,
      platform: 'threads',
      pageKind: threadsPage.pageKind,
      authorHandle: threadsPage.handle,
      isMediaTab: Boolean(threadsPage.isMediaTab),
      label: isAuthor
        ? `Threads 作者媒体 · @${threadsPage.handle}`
        : threadsPage.pageKind === 'likes'
          ? 'Threads 喜欢列表'
          : 'Threads 已保存列表',
      suggestedFolderName: isAuthor
        ? buildCreatorRootFolderName('threads', threadsPage.handle)
        : threadsPage.pageKind === 'likes'
          ? 'Threads 喜欢'
          : 'Threads 收藏',
    };
  }

  // Instagram author profile / reels / saved
  const igPage = detectInstagramProfileUrl(u.href);
  if (igPage) {
    const isAuthor = igPage.pageKind === 'author_media';
    return {
      supported: true,
      isCollectionRoute: true,
      platform: 'instagram',
      pageKind: igPage.pageKind,
      authorHandle: igPage.handle,
      label: isAuthor
        ? `Instagram 作者媒体 · @${igPage.handle}`
        : `Instagram 收藏 · @${igPage.handle}`,
      suggestedFolderName: isAuthor
        ? buildCreatorRootFolderName('instagram', igPage.handle)
        : 'Instagram 收藏',
    };
  }

  return {
    supported: false,
    isCollectionRoute: false,
    platform: null,
    pageKind: null,
    label: '',
    suggestedFolderName: '',
  };
}

/**
 * Computes a stable canonical deduplication key matching Charkle macOS `SocialPostResolver.canonicalDedupKey`.
 */
export function canonicalDedupKey(rawUrl) {
  const trimmed = normalizeCandidateWebUrl(rawUrl);
  if (!trimmed) return null;
  const info = detectSpecialSource(trimmed);
  if (info.kind === 'x' && info.postID) {
    return `x:${info.postID}`;
  }
  if (info.kind === 'xiaohongshu' && info.postID && info.hostname === 'xiaohongshu.com') {
    return `xhs:${info.postID.toLowerCase()}`;
  }
  if (info.kind === 'douyin' && info.postID && info.hostname === 'douyin.com') {
    return `douyin:${info.postID}`;
  }
  if (info.kind === 'threads' && info.postID) {
    return `threads:${info.postID}`;
  }
  if (info.kind === 'bluesky' && info.handle && info.postID) {
    return `bsky:${info.handle.toLowerCase()}:${info.postID}`;
  }
  if (info.kind === 'pixiv' && info.postID) {
    return `pixiv:${info.postID}`;
  }
  if (info.kind === 'instagram' && info.postID) {
    return `ig:${info.postID}`;
  }
  if (info.kind === 'youtube' && info.postID) {
    return `yt:${info.postID}`;
  }
  if (info.kind === 'bilibili' && info.postID) {
    if (info.isShortLink) {
      return `bili:short:${info.postID}`;
    }
    const pageSuffix = info.page && info.page > 1 ? `:p${info.page}` : '';
    return `bili:${info.postID}${pageSuffix}`;
  }
  return `url:${trimmed.toLowerCase()}`;
}

export function isDirectImageUrl(rawUrl) {
  if (!rawUrl) return false;
  if (String(rawUrl).startsWith('data:image/')) return true;
  try {
    const u = new URL(String(rawUrl).trim());
    if (u.protocol !== 'http:' && u.protocol !== 'https:') return false;
    const pathname = u.pathname.toLowerCase();
    const dot = pathname.lastIndexOf('.');
    if (dot >= 0) {
      const ext = pathname.slice(dot + 1);
      if (DIRECT_IMAGE_EXTS.has(ext)) return true;
    }
    const formatParam = (u.searchParams.get('format') || '').toLowerCase();
    if (DIRECT_IMAGE_EXTS.has(formatParam)) return true;
    return false;
  } catch {
    return false;
  }
}

export function normalizeHexColor(raw) {
  const cleaned = String(raw ?? '')
    .trim()
    .replace(/^#/, '');
  if (/^[0-9a-fA-F]{3}$/.test(cleaned)) {
    const expanded = cleaned
      .split('')
      .map((ch) => ch + ch)
      .join('')
      .toUpperCase();
    return `#${expanded}`;
  }
  if (/^[0-9a-fA-F]{6}$/.test(cleaned)) {
    return `#${cleaned.toUpperCase()}`;
  }
  return null;
}

export function isLightHex(hex) {
  const normalized = normalizeHexColor(hex);
  if (!normalized) return false;
  const r = Number.parseInt(normalized.slice(1, 3), 16);
  const g = Number.parseInt(normalized.slice(3, 5), 16);
  const b = Number.parseInt(normalized.slice(5, 7), 16);
  const luminance = (0.299 * r + 0.587 * g + 0.114 * b) / 255;
  return luminance > 0.62;
}

export function extensionFromMime(mimeType) {
  const clean = String(mimeType ?? '')
    .split(';')[0]
    .trim()
    .toLowerCase();
  return MIME_TO_EXT[clean] || '';
}

export function sanitizeBaseName(raw, fallback = 'charkle-image') {
  const cleaned = String(raw ?? '')
    .trim()
    .replace(/[\\/:*?"<>|\x00-\x1f]/g, '_')
    .replace(/\s+/g, ' ')
    .replace(/^\.+/, '')
    .trim();
  return cleaned ? cleaned.slice(0, 120) : fallback;
}

export function deriveImageFileName(imageUrl, preferredTitle = '', mimeType = '') {
  let urlBase = '';
  let urlExt = '';

  if (imageUrl && !String(imageUrl).startsWith('data:')) {
    try {
      const u = new URL(imageUrl);
      const segments = u.pathname.split('/').filter(Boolean);
      const last = segments.length > 0 ? decodeURIComponent(segments[segments.length - 1]) : '';
      const dot = last.lastIndexOf('.');
      if (dot > 0) {
        const candidateExt = last.slice(dot + 1).toLowerCase();
        if (DIRECT_IMAGE_EXTS.has(candidateExt)) {
          urlExt = candidateExt === 'jpeg' ? 'jpg' : candidateExt;
          urlBase = last.slice(0, dot);
        } else {
          urlBase = last;
        }
      } else {
        urlBase = last;
      }
      if (!urlExt) {
        const formatParam = (u.searchParams.get('format') || '').toLowerCase();
        if (DIRECT_IMAGE_EXTS.has(formatParam)) {
          urlExt = formatParam === 'jpeg' ? 'jpg' : formatParam;
        }
      }
    } catch {
      // ignore invalid URL
    }
  }

  const mimeExt = extensionFromMime(mimeType);
  const ext = mimeExt || urlExt || 'png';
  const strippedTitle = String(preferredTitle ?? '')
    .trim()
    .replace(/\.(jpe?g|png|webp|gif|apng|avif|svg|bmp)$/i, '');
  const base = sanitizeBaseName(strippedTitle || urlBase, 'charkle-image');
  return `${base}.${ext}`;
}
