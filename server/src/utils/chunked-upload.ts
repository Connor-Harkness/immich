import { randomUUID } from 'node:crypto';
import { createWriteStream } from 'node:fs';
import { mkdir, open, readFile, readdir, rename, rm, stat, utimes, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';

type Manifest = { size: number; chunkSize: number };

export class ChunkUploadError extends Error {}

export class ChunkedUploadStore {
  private root: string;
  private chunkSize: number;
  private maxSize: number;
  private ttlMs: number;

  constructor(root: string, chunkSize: number, maxSize: number, ttlMs = 24 * 60 * 60 * 1000) {
    this.root = root;
    this.chunkSize = chunkSize;
    this.maxSize = maxSize;
    this.ttlMs = ttlMs;
  }

  private userDirectory(userId: string) {
    if (!/^[\da-f-]{36}$/i.test(userId)) {
      throw new ChunkUploadError('Invalid user ID');
    }
    return join(this.root, userId, '.chunked');
  }

  private sessionDirectory(userId: string, id: string) {
    if (!/^[\da-f]{8}-[\da-f]{4}-4[\da-f]{3}-[89ab][\da-f]{3}-[\da-f]{12}$/i.test(id)) {
      throw new ChunkUploadError('Invalid upload ID');
    }
    return join(this.userDirectory(userId), id);
  }

  async create(userId: string, size: number) {
    if (!Number.isSafeInteger(size) || size <= 0 || size > this.maxSize) {
      throw new ChunkUploadError('Invalid upload size');
    }
    const root = this.userDirectory(userId);
    await mkdir(root, { recursive: true });
    await this.cleanup(userId);
    const sessions = await readdir(root);
    if (sessions.length >= 10) {
      throw new ChunkUploadError('Too many unfinished uploads');
    }
    const id = randomUUID();
    const directory = this.sessionDirectory(userId, id);
    await mkdir(directory);
    try {
      await writeFile(join(directory, 'manifest.json'), JSON.stringify({ size, chunkSize: this.chunkSize }), {
        flag: 'wx',
      });
    } catch (error) {
      await rm(directory, { recursive: true, force: true });
      throw error;
    }
    return { id, chunkSize: this.chunkSize };
  }

  private async withSession<T>(
    userId: string,
    id: string,
    action: (directory: string, manifest: Manifest) => Promise<T>,
  ) {
    const directory = this.sessionDirectory(userId, id);
    const lock = join(directory, '.lock');
    try {
      await mkdir(lock);
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === 'EEXIST') {
        throw new ChunkUploadError('Upload is busy');
      }
      if ((error as NodeJS.ErrnoException).code === 'ENOENT') {
        throw new ChunkUploadError('Upload not found');
      }
      throw error;
    }
    try {
      const manifest: Manifest = JSON.parse(await readFile(join(directory, 'manifest.json'), 'utf8'));
      const manifestPath = join(directory, 'manifest.json');
      const manifestStats = await stat(manifestPath);
      if (Date.now() - manifestStats.mtimeMs > this.ttlMs) {
        throw new ChunkUploadError('Upload expired');
      }
      await utimes(manifestPath, new Date(), new Date());
      return await action(directory, manifest);
    } finally {
      await rm(lock, { recursive: true, force: true });
    }
  }

  async write(userId: string, id: string, offset: number, body: AsyncIterable<Buffer>) {
    return this.withSession(userId, id, async (directory, manifest) => {
      if (!Number.isSafeInteger(offset) || offset < 0 || offset >= manifest.size || offset % manifest.chunkSize !== 0) {
        throw new ChunkUploadError('Invalid chunk offset');
      }
      const length = Math.min(manifest.chunkSize, manifest.size - offset);
      const buffers: Buffer[] = [];
      let received = 0;
      for await (const chunk of body) {
        received += chunk.length;
        if (received > length) {
          throw new ChunkUploadError('Chunk is too large');
        }
        buffers.push(chunk);
      }
      if (received !== length) {
        throw new ChunkUploadError('Incomplete chunk');
      }
      const data = Buffer.concat(buffers, received);
      const path = join(directory, String(offset));
      try {
        const existing = await readFile(path);
        if (!existing.equals(data)) {
          throw new ChunkUploadError('Chunk conflicts with existing data');
        }
        return { offset: offset + length };
      } catch (error) {
        if ((error as NodeJS.ErrnoException).code !== 'ENOENT') {
          throw error;
        }
      }
      const temporaryPath = join(directory, `.chunk-${randomUUID()}`);
      try {
        await writeFile(temporaryPath, data, { flag: 'wx' });
        await rename(temporaryPath, path);
      } finally {
        await rm(temporaryPath, { force: true });
      }
      return { offset: offset + length };
    });
  }

  async assemble(userId: string, id: string, destination: string) {
    return this.withSession(userId, id, async (directory, manifest) => {
      const file = await open(destination, 'wx');
      await file.close();
      const output = createWriteStream(destination, { flags: 'r+' });
      try {
        const chunks = async function* () {
          for (let offset = 0; offset < manifest.size; offset += manifest.chunkSize) {
            const file = await open(join(directory, String(offset)), 'r');
            try {
              const expected = Math.min(manifest.chunkSize, manifest.size - offset);
              const fileStats = await file.stat();
              if (fileStats.size !== expected) {
                throw new ChunkUploadError('Invalid chunk size');
              }
              yield* file.createReadStream({ autoClose: false });
            } finally {
              await file.close();
            }
          }
        };
        await pipeline(Readable.from(chunks()), output);
      } catch (error) {
        await rm(destination, { force: true });
        if ((error as NodeJS.ErrnoException).code === 'ENOENT') {
          throw new ChunkUploadError('Upload is incomplete');
        }
        throw error;
      }
      return manifest.size;
    });
  }

  async remove(userId: string, id: string) {
    await this.withSession(userId, id, async (directory) => {
      await rm(directory, { recursive: true, force: true });
    });
  }

  async cleanup(userId: string) {
    const root = this.userDirectory(userId);
    for (const id of await readdir(root)) {
      if (!/^[\da-f]{8}-[\da-f]{4}-4[\da-f]{3}-[89ab][\da-f]{3}-[\da-f]{12}$/i.test(id)) {
        continue;
      }
      const directory = this.sessionDirectory(userId, id);
      try {
        const manifestPath = join(directory, 'manifest.json');
        const manifestStats = await stat(manifestPath);
        if (Date.now() - manifestStats.mtimeMs <= this.ttlMs) {
          continue;
        }
        await mkdir(join(directory, '.lock'));
        try {
          const currentStats = await stat(manifestPath);
          if (Date.now() - currentStats.mtimeMs > this.ttlMs) {
            await rm(directory, { recursive: true, force: true });
          }
        } finally {
          await rm(join(directory, '.lock'), { recursive: true, force: true });
        }
      } catch (error) {
        if (!['ENOENT', 'EEXIST'].includes((error as NodeJS.ErrnoException).code ?? '')) {
          throw error;
        }
      }
    }
  }
}
