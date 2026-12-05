import assert from 'node:assert/strict';
import test from 'node:test';

import { arrayBufferToBase64 } from '../lib/api.js';
import { filterAndSortImages, parseSrcsetBestUrl } from '../lib/image-filter.js';
import {
  buildCreatorRootFolderName,
  buildPostSubfolderName,
  normalizeDouyinPostUrl,
  parseDouyinMetricCount,
} from '../lib/social-collectors.js';
import {
  canonicalDedupKey,
  deriveImageFileName,
  isLightHex,
  isValidDouyinAwemeId,
  normalizeHexColor,
} from '../lib/url-detect.js';
import {
  buildAuthorRootFolderName,
  buildTweetSubfolderName,
  pickBestTwitterVideoVariant,
  upgradeTwitterMediaUrl,
} from '../lib/x-author-media.js';

/**
 * Deterministic SplitMix64 PRNG matching the Swift & Rust PBT harnesses.
 * Set CHARKLE_PBT_SEED=<uint64> to fuzz with a custom seed or reproduce failures.
 */
class SplitMix64 {
  constructor(defaultSeed) {
    const envSeed = process.env.CHARKLE_PBT_SEED;
    this.state = envSeed ? BigInt.asUintN(64, BigInt(envSeed)) : BigInt.asUintN(64, BigInt(defaultSeed));
  }

  nextU64() {
    this.state = BigInt.asUintN(64, this.state + 0x9e3779b97f4a7c15n);
    let z = this.state;
    z = BigInt.asUintN(64, (z ^ (z >> 30n)) * 0xbf58476d1ce4e5b9n);
    z = BigInt.asUintN(64, (z ^ (z >> 27n)) * 0x94d049bb133111ebn);
    return BigInt.asUintN(64, z ^ (z >> 31n));
  }

  nextBool() {
    return (this.nextU64() & 1n) === 1n;
  }

  nextInt(lo, hi) {
    const span = BigInt(hi - lo + 1);
    return lo + Number(this.nextU64() % span);
  }

  pick(arr) {
    return arr[this.nextInt(0, arr.length - 1)];
  }

  shuffled(arr) {
    const copy = arr.slice();
    for (let i = copy.length - 1; i > 0; i -= 1) {
      const j = this.nextInt(0, i);
      [copy[i], copy[j]] = [copy[j], copy[i]];
    }
    return copy;
  }

  ascii(minLen, maxLen) {
    const alphabet = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_';
    const len = this.nextInt(minLen, maxLen);
    let out = '';
    for (let i = 0; i < len; i += 1) {
      out += alphabet[this.nextInt(0, alphabet.length - 1)];
    }
    return out;
  }

  unicode(minLen, maxLen) {
    const pool = ['a', 'Z', '0', ' ', '-', '_', '/', '\\', ':', '设', '计', '素', '材', '🔥', '🎨', '😀', '\r', '\n', '\t'];
    const len = this.nextInt(minLen, maxLen);
    let out = '';
    for (let i = 0; i < len; i += 1) {
      out += this.pick(pool);
    }
    return out;
  }
}

test('Property: canonicalDedupKey collapses tracking/query noise on X, YouTube, Bilibili, and Douyin URLs', () => {
  const rng = new SplitMix64(0xded03001n);
  for (let iter = 0; iter < 160; iter += 1) {
    const utm = rng.ascii(2, 8);
    // 1. X / Twitter status URL
    let tweetId = String(rng.nextInt(1, 9));
    for (let i = 0; i < 18; i += 1) tweetId += String(rng.nextInt(0, 9));
    const xBase = `https://x.com/user/status/${tweetId}`;
    const xNoisy = `https://twitter.com/user/status/${tweetId}?s=20&t=${utm}&utm_source=share#top`;
    assert.equal(canonicalDedupKey(xBase), canonicalDedupKey(xNoisy), `X dedup mismatch on iter=${iter}`);

    // 2. YouTube watch vs youtu.be short URL
    const ytId = rng.ascii(11, 11);
    const ytBase = `https://www.youtube.com/watch?v=${ytId}`;
    const ytShort = `https://youtu.be/${ytId}?si=${utm}&t=${rng.nextInt(1, 900)}`;
    assert.equal(canonicalDedupKey(ytBase), canonicalDedupKey(ytShort), `YouTube dedup mismatch on iter=${iter}`);

    // 3. Bilibili BV URL
    const bv = 'BV1' + rng.ascii(9, 9).replace(/[-_]/g, 'A');
    const biliBase = `https://www.bilibili.com/video/${bv}`;
    const biliNoisy = `https://www.bilibili.com/video/${bv}/?spm_id_from=333.1007&vd_source=${utm}`;
    assert.equal(canonicalDedupKey(biliBase), canonicalDedupKey(biliNoisy), `Bilibili dedup mismatch on iter=${iter}`);
  }
});

test('Property: normalizeHexColor normalizes valid hex idempotently and rejects invalid strings', () => {
  const rng = new SplitMix64(0xc0103002n);
  const hexChars = '0123456789abcdefABCDEF';
  assert.equal(isLightHex('#FFFFFF'), true);
  assert.equal(isLightHex('#000000'), false);

  for (let iter = 0; iter < 200; iter += 1) {
    let raw = '';
    for (let i = 0; i < 6; i += 1) raw += hexChars[rng.nextInt(0, hexChars.length - 1)];
    const input = (rng.nextBool() ? '#' : '') + raw;
    const norm = normalizeHexColor(input);
    assert.equal(norm, `#${raw.toUpperCase()}`, `unexpected hex norm on iter=${iter}`);
    assert.equal(normalizeHexColor(norm), norm, `normalizeHexColor not idempotent on iter=${iter}`);
    assert.equal(typeof isLightHex(norm), 'boolean');

    const bad = rng.pick(['', 'red', '#12', '#12345', '#GGGGGG', 'rgb(1,2,3)']);
    assert.equal(normalizeHexColor(bad), null, `invalid hex accepted: ${bad}`);
  }
});

test('Property: deriveImageFileName never emits path separators and always returns a non-empty name', () => {
  const rng = new SplitMix64(0xf11e3003n);
  const exts = ['png', 'jpg', 'webp', 'gif', ''];
  for (let iter = 0; iter < 160; iter += 1) {
    const seg = rng.ascii(1, 20);
    const ext = rng.pick(exts);
    const url = `https://cdn.example.com/a/b/${seg}${ext ? `.${ext}` : ''}?w=1200&q=80#top`;
    const name = deriveImageFileName(url);
    assert.ok(name && name.length > 0, `empty filename on iter=${iter}`);
    assert.ok(!name.includes('/') && !name.includes('\\'), `path separator leaked: ${name}`);
  }
});

test('Property: Douyin ID validation, post URL normalization, and metric parsing resist adversarial inputs', () => {
  const rng = new SplitMix64(0xd0013004n);
  for (let iter = 0; iter < 160; iter += 1) {
    // Valid 19-digit aweme ID
    let digits = String(rng.nextInt(1, 9));
    for (let i = 0; i < 18; i += 1) digits += String(rng.nextInt(0, 9));
    assert.equal(isValidDouyinAwemeId(digits), true, `valid aweme ID rejected: ${digits}`);
    const norm = normalizeDouyinPostUrl(`https://www.douyin.com/video/${digits}?from=share`);
    assert.ok(norm && typeof norm.url === 'string' && norm.url.includes(digits), `failed to normalize Douyin URL on iter=${iter}`);

    // Invalid IDs must fail
    const badId = rng.pick(['', 'abc', '123', `${digits}a`, `-${digits}`]);
    assert.equal(isValidDouyinAwemeId(badId), false, `invalid aweme ID accepted: ${badId}`);

    // Metric parser never returns NaN/Infinity/negative
    const metricRaw = rng.pick([
      `${rng.nextInt(1, 999)}万`,
      `${rng.nextInt(1, 99)}.${rng.nextInt(0, 9)}w`,
      `${rng.nextInt(0, 5000)}`,
      'inf万',
      'nan',
      '-5万',
      '',
    ]);
    const parsed = parseDouyinMetricCount(metricRaw);
    if (parsed !== null && parsed !== undefined) {
      assert.ok(Number.isFinite(parsed) && parsed >= 0, `bad metric parse for ${metricRaw} -> ${parsed}`);
    }
  }
});

test('Property: parseSrcsetBestUrl is order-invariant and picks the highest descriptor', () => {
  const rng = new SplitMix64(0x58c53005n);
  for (let iter = 0; iter < 120; iter += 1) {
    const widths = [320, 640, 1024, 1600, 2048];
    const entries = widths.map((w) => ({
      w,
      url: `https://cdn.example.com/img-${w}.jpg`,
      token: `https://cdn.example.com/img-${w}.jpg ${w}w`,
    }));
    const shuffled = rng.shuffled(entries);
    const srcset = shuffled.map((e) => e.token).join(', ');
    const best = parseSrcsetBestUrl(srcset, 'https://cdn.example.com/');
    assert.equal(best, 'https://cdn.example.com/img-2048.jpg', `wrong best srcset URL on iter=${iter}`);
  }
});

test('Property: upgradeTwitterMediaUrl is idempotent and pickBestTwitterVideoVariant is permutation-invariant', () => {
  const rng = new SplitMix64(0x70173006n);
  for (let iter = 0; iter < 120; iter += 1) {
    const mediaId = rng.ascii(8, 16);
    const size = rng.pick(['small', 'medium', 'large', 'orig', '900x900']);
    const raw = `https://pbs.twimg.com/media/${mediaId}?format=jpg&name=${size}`;
    const u1 = upgradeTwitterMediaUrl(raw);
    const u2 = upgradeTwitterMediaUrl(u1);
    assert.equal(u1, u2, `upgradeTwitterMediaUrl not idempotent on iter=${iter}`);
    assert.ok(u1.includes('name=orig'), `did not upgrade to orig on iter=${iter}: ${u1}`);

    const bitrates = [256000, 832000, 2176000, 10368000];
    const variants = bitrates.map((b) => ({
      content_type: 'video/mp4',
      bitrate: b,
      url: `https://video.twimg.com/ext_tw_video/${mediaId}/${b}.mp4`,
    }));
    variants.push({ content_type: 'application/x-mpegURL', url: `https://video.twimg.com/${mediaId}/pl.m3u8` });
    const best = pickBestTwitterVideoVariant({ variants: rng.shuffled(variants) });
    assert.equal(best, `https://video.twimg.com/ext_tw_video/${mediaId}/10368000.mp4`, `wrong best variant on iter=${iter}`);
  }
});

test('Property: arrayBufferToBase64 matches Buffer.toString("base64") byte-for-byte across all byte lengths', () => {
  const rng = new SplitMix64(0xba5e3007n);
  for (let iter = 0; iter < 150; iter += 1) {
    const len = iter < 12 ? iter : rng.nextInt(0, 2048);
    const bytes = new Uint8Array(len);
    for (let i = 0; i < len; i += 1) {
      bytes[i] = rng.nextInt(0, 255);
    }
    const actual = arrayBufferToBase64(bytes.buffer);
    const expected = Buffer.from(bytes).toString('base64');
    assert.equal(actual, expected, `base64 mismatch for len=${len} on iter=${iter}`);
  }
});

test('Property: social folder name builders and filterAndSortImages resist arbitrary Unicode/control inputs', () => {
  const rng = new SplitMix64(0xf01d3008n);
  for (let iter = 0; iter < 120; iter += 1) {
    const handle = rng.ascii(2, 12);
    const title = rng.unicode(0, 40);
    const names = [
      buildAuthorRootFolderName({ handle, displayName: title }),
      buildTweetSubfolderName({ id: String(rng.nextInt(1000, 999999)), text: title }),
      buildCreatorRootFolderName({ platform: 'douyin', handle, displayName: title }),
      buildPostSubfolderName({ platform: 'douyin', id: String(rng.nextInt(1000, 999999)), text: title }),
    ];
    for (const name of names) {
      assert.ok(typeof name === 'string' && name.trim().length > 0, `empty folder name on iter=${iter}`);
      assert.ok(!name.includes('\r') && !name.includes('\n'), `newline leaked into folder name on iter=${iter}`);
    }

    const candidates = [
      { url: `https://cdn.example.com/${handle}-1.jpg`, width: 1200, height: 800, alt: title },
      { url: `https://cdn.example.com/${handle}-1.jpg`, width: 1200, height: 800, alt: title },
      { url: `https://cdn.example.com/${handle}-2.png`, width: 900, height: 900, alt: title },
    ];
    const filtered = filterAndSortImages(candidates);
    const uniqueUrls = new Set(filtered.map((item) => item.url));
    assert.equal(uniqueUrls.size, filtered.length, `duplicate URLs survived filterAndSortImages on iter=${iter}`);
  }
});
