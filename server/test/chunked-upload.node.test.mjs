import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, utimes, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { ChunkedUploadStore } from '../src/utils/chunked-upload.ts';

const user = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const otherUser = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const body = async function* (value) {
  yield Buffer.from(value);
};

test('stores, retries and assembles chunks without crossing user boundaries', async (t) => {
  const root = await mkdtemp(join(tmpdir(), 'immich-chunks-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const store = new ChunkedUploadStore(root, 3, 100);
  const { id } = await store.create(user, 7);
  await assert.rejects(() => store.write(otherUser, id, 0, body('abc')), /not found/);
  await assert.rejects(() => store.write(user, id, 1, body('abc')), /offset/);
  await assert.rejects(() => store.write(user, id, 0, body('ab')), /Incomplete/);
  await assert.rejects(() => store.write(user, id, 0, body('abcd')), /too large/);
  assert.deepEqual(await store.write(user, id, 0, body('abc')), { offset: 3 });
  assert.deepEqual(await store.write(user, id, 0, body('abc')), { offset: 3 });
  await assert.rejects(() => store.write(user, id, 0, body('xyz')), /conflicts/);
  const output = join(root, 'output');
  await assert.rejects(() => store.assemble(user, id, output), /incomplete/);
  await store.write(user, id, 3, body('def'));
  await store.write(user, id, 6, body('g'));
  await writeFile(output, 'existing');
  await assert.rejects(() => store.assemble(user, id, output), { code: 'EEXIST' });
  assert.equal(await readFile(output, 'utf8'), 'existing');
  await rm(output);
  assert.equal(await store.assemble(user, id, output), 7);
  assert.equal(await readFile(output, 'utf8'), 'abcdefg');
  await store.remove(user, id);
  await assert.rejects(() => store.write(user, id, 0, body('abc')), /not found/);
});

test('cleans up expired sessions and rejects invalid sizes and identifiers', async (t) => {
  const root = await mkdtemp(join(tmpdir(), 'immich-chunks-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const store = new ChunkedUploadStore(root, 3, 100, 1000);
  await assert.rejects(() => store.create(user, 0), /size/);
  await assert.rejects(() => store.create(user, 101), /size/);
  await assert.rejects(() => store.write(user, '../escape', 0, body('abc')), /ID/);
  const { id } = await store.create(user, 3);
  const old = new Date(Date.now() - 2000);
  await utimes(join(root, user, '.chunked', id, 'manifest.json'), old, old);
  await store.cleanup(user);
  await assert.rejects(() => store.write(user, id, 0, body('abc')), /not found/);
});

test('rejects concurrent operations on a session without damaging the chunk', async (t) => {
  const root = await mkdtemp(join(tmpdir(), 'immich-chunks-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const store = new ChunkedUploadStore(root, 3, 100);
  const { id } = await store.create(user, 3);
  let release;
  let started;
  const ready = new Promise((resolve) => (started = resolve));
  const wait = new Promise((resolve) => (release = resolve));
  const first = store.write(user, id, 0, (async function* () {
    started();
    await wait;
    yield Buffer.from('abc');
  })());
  await ready;
  try {
    await assert.rejects(() => store.write(user, id, 0, body('xyz')), /busy/);
  } finally {
    release();
  }
  await first;
  const output = join(root, 'output');
  await store.assemble(user, id, output);
  assert.equal(await readFile(output, 'utf8'), 'abc');
});

test('allows retrying a chunk after its request stream fails', async (t) => {
  const root = await mkdtemp(join(tmpdir(), 'immich-chunks-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const store = new ChunkedUploadStore(root, 3, 100);
  const { id } = await store.create(user, 3);
  await assert.rejects(() =>
    store.write(user, id, 0, (async function* () {
      yield Buffer.from('a');
      throw new Error('connection lost');
    })()),
  );
  await store.write(user, id, 0, body('abc'));
  const output = join(root, 'output');
  await store.assemble(user, id, output);
  assert.equal(await readFile(output, 'utf8'), 'abc');
});
