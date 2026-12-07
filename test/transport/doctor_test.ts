import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { node_check, pin_check, surface_check } from '../../src/doctor.ts';

describe('node_check', () => {
  it('要求版を通す', () => {
    assert.deepEqual(node_check('v24.22.2', 24), { name: 'node', ok: true, detail: 'v24.22.2' });
  });

  it('古い版を落とす', () => {
    assert.equal(node_check('v22.1.0', 24).ok, false);
  });
});

describe('pin_check', () => {
  it('固定版を通す', () => {
    assert.deepEqual(pin_check('0.2.2-rc.5'), { name: 'dsh-pin', ok: true, detail: '0.2.2-rc.5' });
  });

  it('欠如を落とす', () => {
    assert.equal(pin_check(undefined).ok, false);
    assert.equal(pin_check('').ok, false);
  });
});

describe('surface_check', () => {
  it('読める場合を通す', async () => {
    assert.deepEqual(await surface_check(async () => ({})), {
      name: 'surface',
      ok: true,
      detail: '@deepseek-ai/dsh-session/surface',
    });
  });

  it('読めない場合を落とす', async () => {
    const check = await surface_check(async () => {
      throw new Error('missing');
    });
    assert.equal(check.ok, false);
  });
});
