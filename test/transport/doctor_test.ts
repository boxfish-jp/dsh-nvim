import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { collect_checks, engines_major, exit_code_for, node_check, pin_check, render_checks, surface_check } from '../../src/doctor.ts';

describe('node_check', () => {
  it('要求版を通す', () => {
    assert.deepEqual(node_check('v24.22.2', 24), { name: 'node', ok: true, detail: 'v24.22.2' });
  });

  it('古い版を落とす', () => {
    assert.equal(node_check('v22.1.0', 24).ok, false);
  });

  it('版なしを落とす', () => {
    assert.equal(node_check('', 24).ok, false);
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

  it('文字列以外を落とす', () => {
    assert.equal(pin_check(42).ok, false);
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

describe('engines_major', () => {
  it('範囲指定の先頭数値を読む', () => {
    assert.equal(engines_major('>=24'), 24);
  });

  it('小数版の先頭数値を読む', () => {
    assert.equal(engines_major('>=24.5'), 24);
  });

  it('キャレット範囲の先頭数値を読む', () => {
    assert.equal(engines_major('^22.0.0'), 22);
  });

  it('文字列以外で0を返す', () => {
    assert.equal(engines_major(undefined), 0);
    assert.equal(engines_major(24), 0);
  });

  it('数値なしで0を返す', () => {
    assert.equal(engines_major('latest'), 0);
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

  it('未導入のsurfaceを落とす', async () => {
    const checks = await collect_checks();
    assert.equal(checks[2]?.ok, false);
  });

  it('exit_code_forと整合する', async () => {
    const checks = await collect_checks();
    assert.equal(exit_code_for(checks), 1);
  });
});
