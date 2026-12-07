import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { open_runtime, wait_ready } from '../../src/runtime/dsh_client.ts';

const token_url = process.env['DSH_NVM_TEST_URL'] ?? '';

describe('live server', { skip: token_url === '' }, () => {
  it('接続して一覧を読み閉じる', async () => {
    if (token_url === '') return;
    const runtime = await open_runtime(token_url);
    try {
      await wait_ready(runtime, { timeoutMs: 30000 });
      await runtime.sessions.refresh();
      const snapshot = runtime.sessions.list.getSnapshot();
      assert.equal(snapshot.phase, 'ready');
      assert.ok(Array.isArray(snapshot.ids));
      const first = snapshot.ids[0];
      if (first !== undefined) {
        const reference = runtime.sessions.retain(first, { source: 'dshNvim', signal: AbortSignal.timeout(30000) });
        try {
          const binding = await reference.ready;
          assert.equal(binding.sessionId, first);
          assert.ok(binding.eventSource.getSnapshot().revision >= 0);
        } finally {
          reference.release();
        }
      }
    } finally {
      await runtime.close();
    }
  });
});
