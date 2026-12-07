import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { create_framer, decode_line, encode_line } from '../../src/wire/framing.ts';
import { ERROR_CODES, is_record } from '../../src/wire/protocol.ts';

describe('encode_line', () => {
  it('末尾に改行を付与する', () => {
    assert.equal(encode_line({ jsonrpc: '2.0', id: 1 }), '{"jsonrpc":"2.0","id":1}\n');
  });

  it('decode_lineで復元できる', () => {
    const decoded = decode_line(encode_line({ a: [1, 2] }));
    assert.equal(decoded.status, 'value');
    assert.deepEqual(decoded.status === 'value' ? decoded.value : undefined, { a: [1, 2] });
  });
});

describe('decode_line', () => {
  it('空行をemptyにする', () => {
    assert.deepEqual(decode_line(''), { status: 'empty' });
    assert.deepEqual(decode_line('   '), { status: 'empty' });
  });

  it('CRLFの行末を扱える', () => {
    const decoded = decode_line('{"a":1}\r');
    assert.equal(decoded.status, 'value');
    assert.deepEqual(decoded.status === 'value' ? decoded.value : undefined, { a: 1 });
  });

  it('不正JSONをerrorにする', () => {
    const decoded = decode_line('{broken');
    assert.equal(decoded.status, 'error');
    if (decoded.status === 'error') {
      assert.equal(decoded.code, ERROR_CODES.parse_error);
      assert.equal(decoded.raw, '{broken');
    }
  });
});

describe('push', () => {
  it('分割チャンクを結合する', () => {
    const framer = create_framer();
    assert.deepEqual(framer.push('{"a":'), []);
    const out = framer.push('1}\n');
    assert.equal(out.length, 1);
    assert.deepEqual(out[0] !== undefined && out[0].status === 'value' ? out[0].value : undefined, { a: 1 });
  });

  it('複数行を一括で返す', () => {
    const framer = create_framer();
    const out = framer.push('{"a":1}\n{"b":2}\n');
    assert.equal(out.length, 2);
  });

  it('空行を読み飛ばす', () => {
    const framer = create_framer();
    const out = framer.push('\n{"a":1}\n\n');
    assert.equal(out.length, 1);
    assert.deepEqual(out[0] !== undefined && out[0].status === 'value' ? out[0].value : undefined, { a: 1 });
  });

  it('不正行を捨てて後続を返す', () => {
    const framer = create_framer();
    const out = framer.push('{broken\n{"a":1}\n');
    assert.equal(out.length, 2);
    assert.equal(out[0] !== undefined ? out[0].status : undefined, 'error');
    assert.equal(out[1] !== undefined ? out[1].status : undefined, 'value');
  });

  it('巨大行を切断せず返す', () => {
    const framer = create_framer();
    const big = `{"text":${JSON.stringify('x'.repeat(2 * 1024 * 1024))}}\n`;
    const half = Math.floor(big.length / 2);
    assert.deepEqual(framer.push(big.slice(0, half)), []);
    const out = framer.push(big.slice(half));
    assert.equal(out.length, 1);
    const first = out[0];
    assert.equal(first !== undefined && first.status === 'value' && is_record(first.value) && typeof first.value['text'] === 'string' ? first.value['text'].length : -1, 2 * 1024 * 1024);
  });
});

describe('flush', () => {
  it('残余部分行を返す', () => {
    const framer = create_framer();
    assert.deepEqual(framer.push('{"a":1}'), []);
    const out = framer.flush();
    assert.equal(out.length, 1);
    assert.deepEqual(out[0] !== undefined && out[0].status === 'value' ? out[0].value : undefined, { a: 1 });
  });

  it('空なら空配列を返す', () => {
    const framer = create_framer();
    assert.deepEqual(framer.flush(), []);
    assert.deepEqual(create_framer().push('\n'), []);
  });

  it('不正残余をerrorにする', () => {
    const framer = create_framer();
    framer.push('{broken');
    const out = framer.flush();
    assert.equal(out.length, 1);
    assert.equal(out[0] !== undefined ? out[0].status : undefined, 'error');
  });
});
