import { mkdirSync } from 'node:fs';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { AssetMediaController } from 'src/controllers/asset-media.controller';
import { StorageCore } from 'src/cores/storage.core';
import { AssetMediaStatus } from 'src/dtos/asset-media-response.dto';
import { AssetMetadataKey } from 'src/enum';
import { CryptoRepository } from 'src/repositories/crypto.repository';
import { LoggingRepository } from 'src/repositories/logging.repository';
import { AssetMediaService } from 'src/services/asset-media.service';
import request from 'supertest';
import { mockEnvData } from 'test/repositories/config.repository.mock';
import { factory } from 'test/small.factory';
import { automock, ControllerContext, controllerSetup, newTestService, ServiceMocks } from 'test/utils';

describe('chunked asset upload', () => {
  const auth = factory.auth({ user: { id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa' } });
  let ctx: ControllerContext;
  let root: string;
  let service: AssetMediaService;
  let mocks: ServiceMocks;

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), 'immich-chunk-http-'));
    ({ sut: service, mocks } = newTestService(AssetMediaService));
    StorageCore.setMediaLocation(root);
    mocks.config.getEnv.mockReturnValue(
      mockEnvData({ storage: { ignoreMountCheckErrors: false, chunkedUploadSize: 262_144 } }),
    );
    mocks.storage.mkdirSync.mockImplementation((path) => mkdirSync(path, { recursive: true }));
    mocks.crypto.randomUUID.mockReturnValue('cccccccc-cccc-4ccc-8ccc-cccccccccccc');
    mocks.crypto.hashFile.mockImplementation((path) => new CryptoRepository().hashFile(path));
    ctx = await controllerSetup(AssetMediaController, [
      { provide: LoggingRepository, useValue: automock(LoggingRepository, { strict: false }) },
      { provide: AssetMediaService, useValue: service },
    ]);
    ctx.authenticate.mockResolvedValue(auth);
  });

  afterEach(async () => {
    await ctx.close();
    await rm(root, { recursive: true, force: true });
  });

  it('uploads and assembles an authenticated asset over HTTP', async () => {
    const bytes = Buffer.alloc(262_145, 42);
    mocks.asset.create.mockResolvedValue(factory.asset({ id: 'asset-id' }));
    const uploadAsset = service.uploadAsset.bind(service);
    const upload = vi.spyOn(service, 'uploadAsset').mockImplementation(async (requestAuth, dto, file) => {
      expect(requestAuth.user.id).toBe(auth.user.id);
      expect(dto.filename).toBe('photo.jpg');
      expect(file.size).toBe(bytes.length);
      expect(await readFile(file.originalPath)).toEqual(bytes);
      return uploadAsset(requestAuth, dto, file);
    });

    await request(ctx.getHttpServer()).get('/assets/chunked-upload/config').expect(200, { chunkSize: 262_144 });
    const start = await request(ctx.getHttpServer())
      .post('/assets/chunked-upload')
      .send({ size: bytes.length })
      .expect(201);
    const base = `/assets/chunked-upload/${start.body.id}`;
    await request(ctx.getHttpServer())
      .put(`${base}/0`)
      .set('Content-Type', 'application/octet-stream')
      .send(bytes.subarray(0, 262_144))
      .expect(200, { offset: 262_144 });
    await request(ctx.getHttpServer())
      .put(`${base}/262144`)
      .set('Content-Type', 'application/octet-stream')
      .send(bytes.subarray(262_144))
      .expect(200, { offset: 262_145 });
    await request(ctx.getHttpServer())
      .post(`${base}/complete`)
      .send({
        filename: 'photo.jpg',
        deviceId: 'device',
        deviceAssetId: 'asset',
        fileCreatedAt: new Date().toISOString(),
        fileModifiedAt: new Date().toISOString(),
        isFavorite: 'false',
        duration: '0:00:00.000000',
        metadata: [{ key: AssetMetadataKey.MobileApp, value: { iCloudId: '123' } }],
      })
      .expect(201, { id: 'asset-id', status: AssetMediaStatus.CREATED });
    expect(upload).toHaveBeenCalledOnce();
    expect(mocks.asset.create).toHaveBeenCalledWith(
      expect.objectContaining({ ownerId: auth.user.id, originalFileName: 'photo.jpg', isFavorite: false }),
    );
    expect(mocks.user.updateUsage).toHaveBeenCalledWith(auth.user.id, bytes.length);
    expect(mocks.asset.upsertMetadata).toHaveBeenCalledWith('asset-id', [
      { key: AssetMetadataKey.MobileApp, value: { iCloudId: '123' } },
    ]);
    expect(ctx.authenticate).toHaveBeenCalledTimes(5);
  });

  it('rejects uploads from another user and incomplete completion', async () => {
    const start = await request(ctx.getHttpServer()).post('/assets/chunked-upload').send({ size: 3 }).expect(201);
    const base = `/assets/chunked-upload/${start.body.id}`;
    ctx.authenticate.mockResolvedValue(factory.auth({ user: { id: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb' } }));
    await request(ctx.getHttpServer())
      .put(`${base}/0`)
      .set('Content-Type', 'application/octet-stream')
      .send(Buffer.from('abc'))
      .expect(400);
    ctx.authenticate.mockResolvedValue(auth);
    await request(ctx.getHttpServer())
      .post(`${base}/complete`)
      .send({
        filename: 'photo.jpg',
        deviceId: 'device',
        deviceAssetId: 'asset',
        fileCreatedAt: new Date().toISOString(),
        fileModifiedAt: new Date().toISOString(),
      })
      .expect(400);
  });

  it('rejects a session exceeding the user quota before staging', async () => {
    ctx.authenticate.mockResolvedValue({
      ...auth,
      user: { ...auth.user, quotaSizeInBytes: 2, quotaUsageInBytes: 0 },
    });
    await request(ctx.getHttpServer()).post('/assets/chunked-upload').send({ size: 3 }).expect(400);
  });
});
