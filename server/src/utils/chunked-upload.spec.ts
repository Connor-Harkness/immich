import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Readable } from 'node:stream';
import { ChunkedUploadStore } from 'src/utils/chunked-upload';

const body = (value: string) => Readable.from([Buffer.from(value)]);

describe(ChunkedUploadStore.name, () => {
  const userId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  let root: string;

  beforeEach(async () => {
    root = await mkdtemp(join(tmpdir(), 'immich-chunks-'));
  });

  afterEach(async () => {
    await rm(root, { recursive: true, force: true });
  });

  it('assembles chunks and accepts identical retries', async () => {
    const store = new ChunkedUploadStore(root, 3, 100);
    const { id } = await store.create(userId, 4);
    await store.write(userId, id, 0, body('abc'));
    await store.write(userId, id, 0, body('abc'));
    await expect(store.write(userId, id, 0, body('xyz'))).rejects.toThrow('conflicts');
    await store.write(userId, id, 3, body('d'));
    const output = join(root, 'output');
    expect(await store.assemble(userId, id, output)).toBe(4);
    expect(await readFile(output, 'utf8')).toBe('abcd');
  });

  it('rejects invalid chunk offsets and incomplete uploads', async () => {
    const store = new ChunkedUploadStore(root, 3, 100);
    const { id } = await store.create(userId, 4);
    await expect(store.write(userId, id, 1, body('abc'))).rejects.toThrow('offset');
    await expect(store.assemble(userId, id, join(root, 'output'))).rejects.toThrow('incomplete');
  });
});
