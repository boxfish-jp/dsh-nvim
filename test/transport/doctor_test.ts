import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { collect_checks, exit_code_for, node_check, node_satisfies, pin_check, render_checks, surface_check } from '../../src/doctor.ts';

describe('node_check', () => {
  const required = '^24.22.3 || >=26.13.1';

  it('範囲の下限を通す', () => {
    assert.deepEqual(node_check('v24.22.3', required), { name: 'node', ok: true, detail: 'v24.22.3' });
    assert.deepEqual(node_check('v26.13.1', required), { name: 'node', ok: true, detail: 'v26.13.1' });
  });

  it('範囲外を落とす', () => {
    assert.equal(node_check('v24.22.2', required).ok, false);
    assert.equal(node_check('v25.0.0', required).ok, false);
    assert.equal(node_check('v26.12.0', required).ok, false);
  });

  it('版なしを落とす', () => {
    assert.equal(node_check('', required).ok, false);
  });
});

describe('pin_check', () => {
  it('固定版を通す', () => {
    assert.deepEqual(pin_check('0.3.0-rc.1'), { name: 'dsh-pin', ok: true, detail: '0.3.0-rc.1' });
  });

  it('欠如を落とす', () => {
    assert.equal(pin_check(undefined).ok, false);
    assert.equal(pin_check('').ok, false);
  });

  it('文字列以外を落とす', () => {
    assert.equal(pin_check(42).ok, false);
  });
});

describe('surface_check', () => {
  it('読める場合を通す', async () => {
    assert.deepEqual(await surface_check(async () => ({})), {
      name: 'surface',
      ok: true,
      detail: '@deepseek-ai/dsh-session',
    });
  });

  it('読めない場合を落とす', async () => {
    const check = await surface_check(async () => {
      throw new Error('missing');
    });
    assert.equal(check.ok, false);
  });
});

describe('node_satisfies', () => {
  const required = '^24.22.3 || >=26.13.1';

  it('24系の下限と26系の下限を通す', () => {
    assert.equal(node_satisfies('24.22.3', required), true);
    assert.equal(node_satisfies('24.23.0', required), true);
    assert.equal(node_satisfies('26.13.1', required), true);
  });

  it('24系の下限未満と25系と26系の下限未満を落とす', () => {
    assert.equal(node_satisfies('24.22.2', required), false);
    assert.equal(node_satisfies('25.0.0', required), false);
    assert.equal(node_satisfies('26.12.0', required), false);
  });

  it('範囲が無ければ通す', () => {
    assert.equal(node_satisfies('24.22.2', undefined), true);
    assert.equal(node_satisfies('24.22.2', ''), true);
  });

  it('単純な範囲も読む', () => {
    assert.equal(node_satisfies('24.22.2', '>=24'), true);
    assert.equal(node_satisfies('22.0.0', '^22.0.0'), true);
    assert.equal(node_satisfies('23.0.0', '^22.0.0'), false);
  });
});

describe('exit_code_for', () => {
  it('全件成功で0を返す', () => {
    assert.equal(exit_code_for([{ name: 'node', ok: true, detail: 'v24' }]), 0);
  });

  it('一件失敗で1を返す', () => {
    assert.equal(
      exit_code_for([
        { name: 'node', ok: true, detail: 'v24' },
        { name: 'surface', ok: false, detail: 'missing' },
      ]),
      1,
    );
  });
});

describe('render_checks', () => {
  it('JSON行にできる', () => {
    const checks = [{ name: 'node', ok: true, detail: 'v24' }];
    assert.equal(render_checks(checks), `${JSON.stringify(checks)}\n`);
  });

  it('JSON行から復元できる', () => {
    const checks = [
      { name: 'node', ok: true, detail: 'v24' },
      { name: 'surface', ok: false, detail: 'missing' },
    ];
    assert.deepEqual(JSON.parse(render_checks(checks)), checks);
  });
});

describe('collect_checks', () => {
  it('3件の検査を集める', async () => {
    const checks = await collect_checks();
    assert.deepEqual(checks.map((check) => check.name), ['node', 'dsh-pin', 'surface']);
  });

  it('固定版を通す', async () => {
    const checks = await collect_checks();
    assert.equal(checks[1]?.ok, true);
  });

  it('導入済みのsurfaceを通す', async () => {
    const checks = await collect_checks();
    assert.equal(checks[2]?.ok, true);
  });

  it('exit_code_forと整合する', async () => {
    const checks = await collect_checks();
    assert.equal(exit_code_for(checks), 0);
  });
});
