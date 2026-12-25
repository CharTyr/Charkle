import DOMPurify from 'dompurify';
import { marked } from 'marked';
import { getTransport } from '../api/transport';

const BLOCKED_LOCAL_HOST_SUFFIXES = [
  '.localhost',
  '.local',
  '.localdomain',
  '.internal',
  '.home.arpa',
];
const BLOCKED_LOCAL_HOSTS = new Set([
  'localhost',
  'metadata.google.internal',
  '127.0.0.1',
  '0.0.0.0',
  '::1',
  '[::1]',
  'charkle-media.localhost',
  'ipc.localhost',
  'tauri.localhost',
]);

const ALLOWED_VIDEO_EMBED_HOSTS = new Set([
  'www.youtube.com',
  'www.youtube-nocookie.com',
  'player.bilibili.com',
  'player.vimeo.com',
  'geo.dailymotion.com',
  'www.dailymotion.com',
]);

const STRICT_RELEASE_NOTES_TAGS = [
  'h1',
  'h2',
  'h3',
  'h4',
  'p',
  'ul',
  'ol',
  'li',
  'strong',
  'em',
  'code',
  'pre',
  'blockquote',
  'hr',
  'br',
  'a',
];

function parseIpv4Octets(raw: string): [number, number, number, number] | null {
  const m = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(raw);
  if (!m) return null;
  const a = Number(m[1]);
  const b = Number(m[2]);
  const c = Number(m[3]);
  const d = Number(m[4]);
  if (a > 255 || b > 255 || c > 255 || d > 255) return null;
  return [a, b, c, d];
}

function isNonPublicIpv4(a: number, b: number, c: number, _d: number): boolean {
  // 0.0.0.0/8, 10.0.0.0/8, 127.0.0.0/8, multicast/reserved >= 224
  if (a === 0 || a === 10 || a === 127 || a >= 224) return true;
  // 100.64.0.0/10 (CGNAT)
  if (a === 100 && b >= 64 && b <= 127) return true;
  // 169.254.0.0/16 (link-local / cloud metadata)
  if (a === 169 && b === 254) return true;
  // 172.16.0.0/12 (RFC1918)
  if (a === 172 && b >= 16 && b <= 31) return true;
  // 192.0.0.0/24 (IETF Protocol Assignments) & 192.0.2.0/24 (TEST-NET-1)
  if (a === 192 && b === 0 && (c === 0 || c === 2)) return true;
  // 192.168.0.0/16 (RFC1918)
  if (a === 192 && b === 168) return true;
  // 198.18.0.0/15 (Benchmarking)
  if (a === 198 && (b === 18 || b === 19)) return true;
  // 198.51.100.0/24 (TEST-NET-2) & 203.0.113.0/24 (TEST-NET-3)
  if (a === 198 && b === 51 && c === 100) return true;
  if (a === 203 && b === 0 && c === 113) return true;
  return false;
}

function parseIpv6Segments(raw: string): number[] | null {
  if (!raw || raw.includes('%')) return null;
  const halves = raw.split('::');
  if (halves.length > 2) return null;

  const parseSide = (side: string, allowIpv4Tail: boolean): number[] | null => {
    if (!side) return [];
    const tokens = side.split(':');
    const out: number[] = [];
    for (let i = 0; i < tokens.length; i += 1) {
      const tok = tokens[i];
      if (!tok) return null;
      if (allowIpv4Tail && i === tokens.length - 1 && tok.includes('.')) {
        const v4 = parseIpv4Octets(tok);
        if (!v4) return null;
        out.push(((v4[0] << 8) | v4[1]) & 0xffff);
        out.push(((v4[2] << 8) | v4[3]) & 0xffff);
        continue;
      }
      if (!/^[0-9a-f]{1,4}$/i.test(tok)) return null;
      out.push(Number.parseInt(tok, 16));
    }
    return out;
  };

  if (halves.length === 1) {
    const segs = parseSide(halves[0], true);
    return segs && segs.length === 8 ? segs : null;
  }

  const left = parseSide(halves[0], false);
  const right = parseSide(halves[1], true);
  if (!left || !right) return null;
  const missing = 8 - (left.length + right.length);
  if (missing < 1) return null;
  return [...left, ...new Array<number>(missing).fill(0), ...right];
}

function isNonPublicIpv6(segs: number[]): boolean {
  const [s0, s1, s2, s3, s4, s5, s6, s7] = segs;
  // ::/96 (unspecified ::, loopback ::1, deprecated IPv4-compatible ::a.b.c.d / ::7f00:1)
  if (s0 === 0 && s1 === 0 && s2 === 0 && s3 === 0 && s4 === 0 && s5 === 0) {
    return true;
  }
  // ::ffff:0:0/96 (IPv4-mapped IPv6)
  if (s0 === 0 && s1 === 0 && s2 === 0 && s3 === 0 && s4 === 0 && s5 === 0xffff) {
    return isNonPublicIpv4((s6 >> 8) & 0xff, s6 & 0xff, (s7 >> 8) & 0xff, s7 & 0xff);
  }
  // 64:ff9b::/96 (NAT64 well-known prefix)
  if (s0 === 0x0064 && s1 === 0xff9b && s2 === 0 && s3 === 0 && s4 === 0 && s5 === 0) {
    return isNonPublicIpv4((s6 >> 8) & 0xff, s6 & 0xff, (s7 >> 8) & 0xff, s7 & 0xff);
  }
  // fc00::/7 (Unique local)
  if ((s0 & 0xfe00) === 0xfc00) return true;
  // fe80::/10 (Link-local) and fec0::/10 (deprecated Site-local)
  if ((s0 & 0xffc0) === 0xfe80 || (s0 & 0xffc0) === 0xfec0) return true;
  // ff00::/8 (Multicast)
  if ((s0 & 0xff00) === 0xff00) return true;
  // 2001:db8::/32 (Documentation)
  if (s0 === 0x2001 && s1 === 0x0db8) return true;
  return false;
}

function isPrivateOrNonPublicIpLiteral(host: string): boolean {
  const unbracketed =
    host.startsWith('[') && host.endsWith(']') ? host.slice(1, -1) : host;
  // IPv4 dotted quad
  const v4 = parseIpv4Octets(unbracketed);
  if (v4) {
    return isNonPublicIpv4(v4[0], v4[1], v4[2], v4[3]);
  }
  // IPv6 literal (fail closed on malformed or zoned literals)
  if (unbracketed.includes(':')) {
    const segs = parseIpv6Segments(unbracketed.toLowerCase());
    if (!segs) return true;
    return isNonPublicIpv6(segs);
  }
  return false;
}

export function isBlockedInternalHostname(hostname: string): boolean {
  const lower = hostname.trim().toLowerCase().replace(/\.+$/, '');
  if (!lower || lower.startsWith('.')) return true;
  if (BLOCKED_LOCAL_HOSTS.has(lower)) return true;
  if (BLOCKED_LOCAL_HOST_SUFFIXES.some((suffix) => lower.endsWith(suffix))) return true;
  if (isPrivateOrNonPublicIpLiteral(lower)) return true;
  // Reject single-label intranet hostnames without a dot (e.g. http://redis:6379/)
  if (!lower.includes('.') && !lower.includes(':')) return true;
  return false;
}

export interface SanitizeMarkdownOptions {
  allowImages?: boolean;
  breaks?: boolean;
  strictReleaseNotes?: boolean;
  baseLinkUrl?: string;
}

/**
 * Parses untrusted Markdown and sanitizes the resulting HTML through a hardened DOMPurify profile:
 * - Blocks inline `style`, `data-*`, `aria-*`, `<svg>`, `<math>`, `<form>`, media embeds, and event handlers
 * - Enforces `http:`/`https:`/`mailto:`/`#` URI allowlist and adds `rel="noopener noreferrer"` on anchors
 * - Strips internal/loopback/custom-protocol image probes (`charkle-media.localhost`, `localhost`, etc.)
 */
export function sanitizeMarkdownHtml(
  markdown: string,
  options: SanitizeMarkdownOptions = {},
): string {
  const source = markdown.trim();
  if (!source) return '';

  const { allowImages = true, breaks = false, strictReleaseNotes = false, baseLinkUrl } = options;

  let rawHtml: string;
  if (baseLinkUrl) {
    const renderer = new marked.Renderer();
    const originalLink = renderer.link.bind(renderer);
    renderer.link = (token) => {
      const href = token.href?.trim() ?? '';
      if (
        href &&
        !href.startsWith('#') &&
        !/^[a-z][a-z0-9+.-]*:/i.test(href)
      ) {
        try {
          const resolved = new URL(href.replace(/^\/+/, ''), baseLinkUrl).toString();
          return originalLink({ ...token, href: resolved });
        } catch {
          // Keep original token; DOMPurify will strip invalid schemes
        }
      }
      return originalLink(token);
    };
    rawHtml = marked.parse(source, { async: false, gfm: true, breaks, renderer }) as string;
  } else {
    rawHtml = marked.parse(source, { async: false, gfm: true, breaks }) as string;
  }

  const hook = (node: Element) => {
    const tag = node.tagName?.toUpperCase();
    if (tag === 'A') {
      const href = node.getAttribute('href')?.trim() ?? '';
      if (!/^(?:https?:\/\/|mailto:|#)/i.test(href)) {
        node.removeAttribute('href');
      } else {
        node.setAttribute('rel', 'noopener noreferrer');
      }
      node.removeAttribute('target');
    } else if (tag === 'IMG') {
      if (!allowImages || strictReleaseNotes) {
        node.remove();
        return;
      }
      const src = node.getAttribute('src')?.trim() ?? '';
      try {
        const parsed = new URL(src);
        if (
          (parsed.protocol !== 'https:' && parsed.protocol !== 'http:') ||
          isBlockedInternalHostname(parsed.hostname)
        ) {
          node.remove();
          return;
        }
        node.setAttribute('referrerpolicy', 'no-referrer');
        node.setAttribute('loading', 'lazy');
      } catch {
        node.remove();
      }
    }
  };

  DOMPurify.addHook('afterSanitizeAttributes', hook);
  try {
    return DOMPurify.sanitize(rawHtml, {
      USE_PROFILES: { html: true },
      ALLOW_DATA_ATTR: false,
      ALLOW_ARIA_ATTR: false,
      ALLOWED_URI_REGEXP: /^(?:https?:\/\/|mailto:|#)/i,
      ...(strictReleaseNotes
        ? {
            ALLOWED_TAGS: STRICT_RELEASE_NOTES_TAGS,
            ALLOWED_ATTR: ['href', 'title', 'rel'],
          }
        : {
            FORBID_TAGS: [
              'svg',
              'math',
              'style',
              'script',
              'iframe',
              'object',
              'embed',
              'form',
              'input',
              'textarea',
              'select',
              'button',
              'audio',
              'video',
              'source',
              'meta',
              'link',
              'base',
            ],
            FORBID_ATTR: [
              'style',
              'target',
              'srcset',
              'formaction',
              'xlink:href',
              'onerror',
              'onload',
              'onclick',
              'onmouseover',
            ],
          }),
    });
  } finally {
    DOMPurify.removeHook('afterSanitizeAttributes');
  }
}

/** Validates an external URL strictly to `http:` or `https:` (or optionally `mailto:`). */
export function parseSafeExternalUrl(
  rawUrl: string | null | undefined,
  opts?: { allowMailto?: boolean },
): string | null {
  const trimmed = rawUrl?.trim();
  if (!trimmed) return null;
  try {
    const parsed = new URL(trimmed);
    if (parsed.protocol === 'https:' || parsed.protocol === 'http:') {
      return parsed.toString();
    }
    if (opts?.allowMailto && parsed.protocol === 'mailto:') {
      return parsed.toString();
    }
    return null;
  } catch {
    return null;
  }
}

/** Opens an untrusted external link only after verifying its protocol is `http:`/`https:` (or `mailto:`). */
export async function openSafeExternalUrl(
  rawUrl: string | null | undefined,
  opts?: { allowMailto?: boolean; onError?: (message: string) => void },
): Promise<boolean> {
  const safe = parseSafeExternalUrl(rawUrl, { allowMailto: opts?.allowMailto });
  if (!safe) {
    opts?.onError?.('不支持或无效的外部链接地址');
    return false;
  }
  try {
    await getTransport().openExternalUrl(safe);
    return true;
  } catch {
    opts?.onError?.('无法在默认浏览器中打开链接');
    return false;
  }
}

/** Validates a third-party video iframe embed URL against strict HTTPS + official provider allowlist. */
export function isAllowedVideoEmbedUrl(rawUrl: string | null | undefined): boolean {
  const trimmed = rawUrl?.trim();
  if (!trimmed) return false;
  try {
    const parsed = new URL(trimmed);
    if (parsed.protocol !== 'https:') return false;
    return ALLOWED_VIDEO_EMBED_HOSTS.has(parsed.hostname.toLowerCase());
  } catch {
    return false;
  }
}

/**
 * Copies plain text to the system clipboard and rejects explicitly when the Clipboard API is
 * unavailable or fails, preventing false-positive "已复制" toasts.
 */
export async function copyTextToClipboard(text: string): Promise<void> {
  if (typeof navigator === 'undefined' || !navigator.clipboard?.writeText) {
    throw new Error('当前环境不支持直接写入剪贴板');
  }
  await navigator.clipboard.writeText(text);
}

/**
 * Returns `true` when either Windows "Animation effects = Off" (`data-animations="disabled"`)
 * or CSS `(prefers-reduced-motion: reduce)` is active.
 */
export function isSystemMotionReduced(): boolean {
  if (typeof document !== 'undefined' && document.documentElement.dataset.animations === 'disabled') {
    return true;
  }
  if (typeof window !== 'undefined' && typeof window.matchMedia === 'function') {
    return window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  }
  return false;
}
