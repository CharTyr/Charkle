import crypto from 'node:crypto';
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import sharp from 'sharp';
import { afterEach, describe, expect, it } from 'vitest';
import {
  createDefaultDriveSyncConfig,
  SwiftWireCodec,
  toSwiftUUID,
  type AssetRecord,
  type RemoteDriveFile,
  type VideoClipAnnotation,
} from '@charkle/shared';
import { EventBus } from '../src/api/events.js';
import { createApp, createServerContext } from '../src/app.js';
import { MediaPipeline } from '../src/media/media-pipeline.js';
import { NodeBlobStore } from '../src/runtime/node-blob.js';
import { NodeImageProcessor } from '../src/runtime/node-image.js';
import { openNodeLibraryDatabase } from '../src/runtime/node-sql.js';
import { createNodeConfigStore, createNodeSecretVault } from '../src/runtime/node-storage.js';
import { DriveSyncEngine } from '../src/sync/drive-sync-engine.js';
import type { DriveTransport, UploadFileParams } from '../src/sync/drive-transport.js';
import { InMemoryDriveTransport } from '../src/sync/in-memory-transport.js';

const tempDirs: string[] = [];

function createNodeDevice(transport: DriveTransport) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'charkle-audit-reg-'));
  tempDirs.push(dir);
  const db = openNodeLibraryDatabase(path.join(dir, 'library.sqlite'));
  const media = new MediaPipeline({
    blobs: new NodeBlobStore(path.join(dir, 'media')),
    images: new NodeImageProcessor(),
    readLocalFile: async (filePath) => new Uint8Array(await fsp.readFile(filePath)),
    db,
  });
  const configStore = createNodeConfigStore(db.sql, dir);
  const secretVault = createNodeSecretVault(db.sql, dir, 'audit-reg-secret');
  const events = new EventBus();
  const engine = new DriveSyncEngine({
    db,
    media,
    configStore,
    secretVault,
    events,
    transportOverride: transport,
    runtimeMode: 'node',
  });
  return { dir, db, media, configStore, secretVault, events, engine };
}

async function samplePng(r: number, g: number, b: number, width = 240, height = 180): Promise<Buffer> {
  return sharp({
    create: { width, height, channels: 4, background: { r, g, b, alpha: 1 } },
  })
    .png()
    .toBuffer();
}

function wrapTransport(
  inner: InMemoryDriveTransport,
  hooks: {
    onDownloadFile?: (fileID: string, next: () => Promise<Uint8Array>) => Promise<Uint8Array>;
    onUploadFile?: (params: UploadFileParams, next: () => Promise<RemoteDriveFile>) => Promise<RemoteDriveFile>;
  },
): DriveTransport {
  return {
    displayName: inner.displayName,
    accountInfo: () => inner.accountInfo(),
    resolveFolder: (id) => inner.resolveFolder(id),
    findOrCreateFolder: (name, parentID) => inner.findOrCreateFolder(name, parentID),
    listFiles: (folderID) => inner.listFiles(folderID),
    downloadFile: (fileID) =>
      hooks.onDownloadFile
        ? hooks.onDownloadFile(fileID, () => inner.downloadFile(fileID))
        : inner.downloadFile(fileID),
    uploadFile: (params) =>
      hooks.onUploadFile
        ? hooks.onUploadFile(params, () => inner.uploadFile(params))
        : inner.uploadFile(params),
    moveOrRenameFile: (params) => inner.moveOrRenameFile(params),
    deleteFile: (fileID) => inner.deleteFile(fileID),
  };
}

afterEach(() => {
  while (tempDirs.length > 0) {
    const dir = tempDirs.pop()!;
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

describe('Audit Regression Suite (W1–W6)', () => {
  it('W1: preserves concurrent user edits made during remote content-edit download', async () => {
    const drive = new InMemoryDriveTransport({ email: 'w1@charkle.app' });
    const syncCfg = createDefaultDriveSyncConfig({
      mode: 'directAPIWithGDirect',
      rootFolderName: 'Charkle',
      syncThumbnails: false,
      syncEmbeddings: false,
    });

    let device!: ReturnType<typeof createNodeDevice>;
    let targetDriveID: string | null = null;
    let injectedEdit = false;

    const wrapped = wrapTransport(drive, {
      onDownloadFile: async (fileID, next) => {
        const bytes = await next();
        if (targetDriveID && fileID === targetDriveID && !injectedEdit) {
          injectedEdit = true;
          const current = device.db.getAssetByDriveID(targetDriveID)!;
          const clip: VideoClipAnnotation = {
            id: toSwiftUUID(crypto.randomUUID()),
            startSeconds: 1.5,
            endSeconds: 4.0,
            title: 'Key beat',
            note: 'Keep this concurrent clip',
            colorHex: '#FF9F0A',
            hasThumbnail: false,
            createdAt: new Date().toISOString(),
            updatedAt: new Date().toISOString(),
          };
          device.db.saveAssetLocally({
            ...current,
            notes: 'Concurrent user note during download',
            tags: [...current.tags, 'concurrent-tag'],
            rating: 5,
            richMetadata: {
              ...(current.richMetadata ?? { isMarkdown: false }),
              videoClipAnnotations: [clip],
            },
          });
        }
        return bytes;
      },
    });

    device = createNodeDevice(wrapped);
    try {
      const pngV1 = await samplePng(120, 40, 40, 200, 150);
      const ing = await device.media.ingestUploadedFile(pngV1, 'hero.png', 'image/png');
      const saved = device.db.saveAssetLocally({ ...ing.asset, tags: ['initial'] });

      await device.engine.syncWithTransport(wrapped, syncCfg);
      const bound = device.db.getAsset(saved.id)!;
      expect(bound.driveFileID).toBeTruthy();
      targetDriveID = bound.driveFileID!;

      // Modify remote file content in place (different dimensions + bytes + md5)
      const pngV2 = await samplePng(20, 140, 220, 320, 240);
      const inbox = drive.findByPath('Charkle/Inbox')!;
      await drive.uploadFile({
        data: new Uint8Array(pngV2),
        name: 'hero.png',
        mimeType: 'image/png',
        parentID: inbox.id,
        existingFileID: targetDriveID,
      });

      await device.engine.syncWithTransport(wrapped, syncCfg);

      expect(injectedEdit).toBe(true);
      const after = device.db.getAsset(saved.id)!;
      // Technical fields refreshed from remote V2
      expect(after.pixelWidth).toBe(320);
      expect(after.pixelHeight).toBe(240);
      expect(after.contentHash).not.toBe(bound.contentHash);
      // Concurrent user edits preserved!
      expect(after.notes).toBe('Concurrent user note during download');
      expect(after.tags).toContain('concurrent-tag');
      expect(after.rating).toBe(5);
      expect(after.richMetadata?.videoClipAnnotations).toHaveLength(1);
      expect(after.richMetadata?.videoClipAnnotations?.[0]?.title).toBe('Key beat');
    } finally {
      device.db.close();
    }
  });

  it('W2: never prematurely acknowledges concurrent imports arriving during physical upload', async () => {
    const drive = new InMemoryDriveTransport({ email: 'w2@charkle.app' });
    const syncCfg = createDefaultDriveSyncConfig({
      mode: 'directAPIWithGDirect',
      rootFolderName: 'Charkle',
      syncThumbnails: false,
      syncEmbeddings: false,
    });

    let device!: ReturnType<typeof createNodeDevice>;
    let assetBID: string | null = null;
    let importedDuringUpload = false;

    const wrapped = wrapTransport(drive, {
      onUploadFile: async (params, next) => {
        if (params.name === 'first.png' && !importedDuringUpload) {
          importedDuringUpload = true;
          const pngB = await samplePng(30, 200, 90);
          const ingB = await device.media.ingestUploadedFile(pngB, 'second.png', 'image/png');
          const savedB = device.db.saveAssetLocally(ingB.asset);
          assetBID = savedB.id;
        }
        return next();
      },
    });

    device = createNodeDevice(wrapped);
    try {
      const pngA = await samplePng(210, 60, 60);
      const ingA = await device.media.ingestUploadedFile(pngA, 'first.png', 'image/png');
      device.db.saveAssetLocally(ingA.asset);

      // Sync 1: uploads first.png while second.png arrives concurrently
      await device.engine.syncWithTransport(wrapped, syncCfg);

      expect(importedDuringUpload).toBe(true);
      expect(assetBID).toBeTruthy();
      expect(drive.findByPath('Charkle/Inbox/first.png')).not.toBeNull();
      // second.png was NOT uploaded yet AND its op must still be pending (NOT prematurely acked!)
      expect(drive.findByPath('Charkle/Inbox/second.png')).toBeNull();
      expect(device.db.pendingOpCount()).toBeGreaterThan(0);

      // Sync 2: uploads second.png physically and publishes remaining ops
      await device.engine.syncWithTransport(wrapped, syncCfg);
      expect(drive.findByPath('Charkle/Inbox/second.png')).not.toBeNull();
      expect(device.db.getAsset(assetBID!)?.driveFileID).toBeTruthy();
      expect(device.db.pendingOpCount()).toBe(0);
    } finally {
      device.db.close();
    }
  });

  it('W3: retries remote content download after transient failure without poisoning remote.sig', async () => {
    const drive = new InMemoryDriveTransport({ email: 'w3@charkle.app' });
    const syncCfg = createDefaultDriveSyncConfig({
      mode: 'directAPIWithGDirect',
      rootFolderName: 'Charkle',
      syncThumbnails: false,
      syncEmbeddings: false,
    });

    let failOnce = false;
    let targetDriveID: string | null = null;
    let failedAttempts = 0;

    const wrapped = wrapTransport(drive, {
      onDownloadFile: async (fileID, next) => {
        if (failOnce && targetDriveID && fileID === targetDriveID) {
          failOnce = false;
          failedAttempts++;
          throw new Error('Injected transient download failure');
        }
        return next();
      },
    });

    const device = createNodeDevice(wrapped);
    try {
      const pngV1 = await samplePng(90, 90, 200, 160, 120);
      const ing = await device.media.ingestUploadedFile(pngV1, 'retry-me.png', 'image/png');
      const saved = device.db.saveAssetLocally(ing.asset);

      await device.engine.syncWithTransport(wrapped, syncCfg);
      const bound = device.db.getAsset(saved.id)!;
      targetDriveID = bound.driveFileID!;
      const oldHash = bound.contentHash;

      // Overwrite remote file with V2 and inject a transient download error on next sync
      const pngV2 = await samplePng(240, 190, 30, 280, 210);
      const inbox = drive.findByPath('Charkle/Inbox')!;
      await drive.uploadFile({
        data: new Uint8Array(pngV2),
        name: 'retry-me.png',
        mimeType: 'image/png',
        parentID: inbox.id,
        existingFileID: targetDriveID,
      });
      failOnce = true;

      // Sync 2: download fails transiently; must keep old content AND NOT record V2's remote.sig
      await device.engine.syncWithTransport(wrapped, syncCfg);
      expect(failedAttempts).toBe(1);
      expect(device.db.getAsset(saved.id)?.contentHash).toBe(oldHash);

      // Sync 3 (no new remote changes): must automatically retry and pull V2 cleanly!
      await device.engine.syncWithTransport(wrapped, syncCfg);
      const updated = device.db.getAsset(saved.id)!;
      expect(updated.contentHash).not.toBe(oldHash);
      expect(updated.pixelWidth).toBe(280);
      expect(updated.pixelHeight).toBe(210);
    } finally {
      device.db.close();
    }
  });

  it('W4: switching sync root from A to empty B initializes B without trashing local assets or deleting A', async () => {
    const drive = new InMemoryDriveTransport({ email: 'w4@charkle.app' });
    const device = createNodeDevice(drive);

    const cfgA = createDefaultDriveSyncConfig({
      mode: 'directAPIWithGDirect',
      rootFolderName: 'Charkle-A',
      syncThumbnails: false,
      syncEmbeddings: false,
    });
    const cfgB = createDefaultDriveSyncConfig({
      mode: 'directAPIWithGDirect',
      rootFolderName: 'Charkle-B',
      syncThumbnails: false,
      syncEmbeddings: false,
    });

    try {
      const folder = device.db.createFolder('Mood');
      const png = await samplePng(180, 80, 140);
      const ing = await device.media.ingestUploadedFile(png, 'still.png', 'image/png', folder.id);
      const saved = device.db.saveAssetLocally({ ...ing.asset, notes: 'Do not trash me' });

      // Sync to Root A
      await device.engine.updateConfig(cfgA);
      await device.engine.syncWithTransport(drive, cfgA);
      const fileInA = drive.findByPath('Charkle-A/Mood/still.png');
      expect(fileInA).not.toBeNull();
      const oldDriveID = device.db.getAsset(saved.id)?.driveFileID;
      expect(oldDriveID).toBe(fileInA!.id);

      // Switch config to empty Root B and sync
      await device.engine.updateConfig(cfgB);
      await device.engine.syncWithTransport(drive, cfgB);

      // Local asset MUST NOT be trashed and MUST be uploaded into Root B!
      const after = device.db.getAsset(saved.id)!;
      expect(after.isTrashed).toBe(false);
      expect(after.notes).toBe('Do not trash me');
      const fileInB = drive.findByPath('Charkle-B/Mood/still.png');
      expect(fileInB).not.toBeNull();
      expect(after.driveFileID).toBe(fileInB!.id);
      expect(after.driveFileID).not.toBe(oldDriveID);

      // Old Root A file MUST remain completely untouched!
      expect(drive.findByPath('Charkle-A/Mood/still.png')).not.toBeNull();
    } finally {
      device.db.close();
    }
  });

  it('W5: preserves videoClipAnnotations & unknown richMetadata across Swift wire codec and two-device HLC merge', async () => {
    // 1. Lossless Swift wire codec round-trip for richMetadata + unknown sibling keys
    const clipID1 = toSwiftUUID(crypto.randomUUID());
    const clipID2 = toSwiftUUID(crypto.randomUUID());
    const swiftAssetJson = JSON.stringify({
      id: toSwiftUUID(crypto.randomUUID()),
      title: 'Trailer Cut',
      fileName: 'trailer.mp4',
      contentHash: 'abc123',
      mediaKind: 'video',
      mimeType: 'video/mp4',
      fileSizeBytes: 1024,
      pixelWidth: 1920,
      pixelHeight: 1080,
      tags: ['cinema'],
      suggestedTags: [],
      rating: 4,
      notes: '',
      dominantColors: [],
      pinnedOffline: false,
      isLocalOriginalCached: true,
      isTrashed: false,
      createdAt: 780000000,
      updatedAt: 780000000,
      richMetadata: {
        videoClipAnnotations: [
          {
            id: clipID1,
            startSeconds: 2.25,
            endSeconds: 6.75,
            title: 'Opening Shot',
            note: 'Wide dolly push-in',
            tags: ['camera', 'wide'],
            colorHex: '#0A84FF',
            createdAt: 780000000,
            updatedAt: 780000010,
          },
        ],
        webPage: {
          canonicalURL: 'https://example.com/reel',
          siteName: 'Example',
        },
        versionStack: {
          stackID: '11111111-1111-1111-1111-111111111111',
          versionNumber: 2,
        },
      },
    });
    const decoded = SwiftWireCodec.decodeAssetRecord(JSON.parse(swiftAssetJson) as Record<string, unknown>);
    expect(decoded.richMetadata?.videoClipAnnotations).toHaveLength(1);
    expect(decoded.richMetadata?.videoClipAnnotations?.[0]?.title).toBe('Opening Shot');
    expect(decoded.richMetadata?.extraFields?.webPage).toEqual({
      canonicalURL: 'https://example.com/reel',
      siteName: 'Example',
    });
    const reencoded = SwiftWireCodec.encodeAssetRecord(decoded);
    const reencodedMeta = reencoded.richMetadata as Record<string, unknown>;
    expect(Array.isArray(reencodedMeta.videoClipAnnotations)).toBe(true);
    expect(reencodedMeta.webPage).toEqual({
      canonicalURL: 'https://example.com/reel',
      siteName: 'Example',
    });
    expect(reencodedMeta.versionStack).toEqual({
      stackID: '11111111-1111-1111-1111-111111111111',
      versionNumber: 2,
    });

    // 2. Two-device concurrent videoClipAnnotations HLC merge + deleted clip non-resurrection
    const drive = new InMemoryDriveTransport({ email: 'w5@charkle.app' });
    const deviceA = createNodeDevice(drive);
    const deviceB = createNodeDevice(drive);
    const syncCfg = createDefaultDriveSyncConfig({
      mode: 'directAPIWithGDirect',
      rootFolderName: 'Charkle',
      syncThumbnails: false,
      syncEmbeddings: false,
    });

    try {
      const png = await samplePng(40, 40, 40);
      const ing = await deviceA.media.ingestUploadedFile(png, 'clip-study.png', 'image/png');
      const now = new Date().toISOString();
      const clip1: VideoClipAnnotation = {
        id: clipID1,
        startSeconds: 0,
        endSeconds: 3,
        title: 'Intro',
        note: 'Start',
        colorHex: '#0A84FF',
        hasThumbnail: false,
        createdAt: now,
        updatedAt: now,
      };
      const base = deviceA.db.saveAssetLocally({
        ...ing.asset,
        richMetadata: { isMarkdown: false, videoClipAnnotations: [clip1] },
      });

      await deviceA.engine.syncWithTransport(drive, syncCfg);
      await deviceB.engine.syncWithTransport(drive, syncCfg);
      const onB = deviceB.db.getAsset(base.id)!;
      expect(onB.richMetadata?.videoClipAnnotations?.map((c) => c.id)).toEqual([clipID1]);

      // Device A deletes clip1; Device B concurrently adds clip2 onto its existing clip list
      const clip2: VideoClipAnnotation = {
        id: clipID2,
        startSeconds: 5,
        endSeconds: 9,
        title: 'Climax',
        note: 'Fast cut',
        colorHex: '#FF453A',
        hasThumbnail: false,
        createdAt: now,
        updatedAt: now,
      };
      const latestA = deviceA.db.getAsset(base.id)!;
      deviceA.db.saveAssetLocally({
        ...latestA,
        richMetadata: { ...(latestA.richMetadata ?? { isMarkdown: false }), videoClipAnnotations: [] },
      });
      deviceB.db.saveAssetLocally({
        ...onB,
        richMetadata: {
          ...(onB.richMetadata ?? { isMarkdown: false }),
          videoClipAnnotations: [...(onB.richMetadata?.videoClipAnnotations ?? []), clip2],
        },
      });

      await deviceA.engine.syncWithTransport(drive, syncCfg);
      await deviceB.engine.syncWithTransport(drive, syncCfg);
      await deviceA.engine.syncWithTransport(drive, syncCfg);

      const finalA = deviceA.db.getAsset(base.id)!;
      const finalB = deviceB.db.getAsset(base.id)!;
      // clip1 stays deleted (never resurrected), clip2 survives on both devices!
      expect(finalA.richMetadata?.videoClipAnnotations?.map((c) => c.id)).toEqual([clipID2]);
      expect(finalB.richMetadata?.videoClipAnnotations?.map((c) => c.id)).toEqual([clipID2]);
    } finally {
      deviceA.db.close();
      deviceB.db.close();
    }
  });

  it('W6: fails batch /api/v1/assets/ingest atomically without partial commits or retry duplicates', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'charkle-w6-api-'));
    tempDirs.push(dir);
    const ctx = createServerContext({ dataDir: dir, vaultSecret: 'w6-secret' });
    const app = createApp(ctx, { staticClientDir: null });

    try {
      const setup = await app.request('/api/v1/auth/setup', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ username: 'w6admin', password: 'w6-password-123' }),
      });
      expect(setup.status).toBe(201);
      const cookie = (setup.headers.get('set-cookie') ?? '').split(';')[0];
      const headers = { 'Content-Type': 'application/json', Cookie: cookie };

      // Batch where item #1 is valid and item #2 is invalid (empty imageData)
      const failedRes = await app.request('/api/v1/assets/ingest', {
        method: 'POST',
        headers,
        body: JSON.stringify({
          inputs: [
            { type: 'textSnippet', title: 'Good Note', text: 'Should roll back on batch failure' },
            { type: 'imageData', base64Data: '', suggestedName: 'empty.png' },
          ],
        }),
      });
      expect(failedRes.status).toBeGreaterThanOrEqual(400);

      // Zero partial DB commits AND zero leaked staged files in originals/
      expect(ctx.db.totalAssetCount()).toBe(0);
      expect(ctx.db.pendingOpCount()).toBe(0);
      const originalsDir = path.join(dir, 'media', 'originals');
      const leakedFiles = fs.existsSync(originalsDir) ? fs.readdirSync(originalsDir) : [];
      expect(leakedFiles).toHaveLength(0);

      // Retry with both items fixed -> exact 2 assets, zero duplicates!
      const png = await samplePng(60, 120, 200);
      const retryRes = await app.request('/api/v1/assets/ingest', {
        method: 'POST',
        headers,
        body: JSON.stringify({
          inputs: [
            { type: 'textSnippet', title: 'Good Note', text: 'Should commit cleanly' },
            {
              type: 'imageData',
              base64Data: png.toString('base64'),
              suggestedName: 'valid.png',
            },
          ],
        }),
      });
      expect(retryRes.status).toBe(201);
      const payload = (await retryRes.json()) as { assets: AssetRecord[] };
      expect(payload.assets).toHaveLength(2);
      expect(ctx.db.totalAssetCount()).toBe(2);
    } finally {
      ctx.db.close();
    }
  });
});
