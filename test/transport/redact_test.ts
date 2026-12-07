import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { format_error, redact_text } from '../../src/transport/redact.ts';

describe('redact_text', () => {
  it('token値を隠す', () => {
    const redacted = redact_text('http://127.0.0.1:3080/connect?token=secret123&interactions=answer');
    assert.equal(redacted.includes('secret123'), false);
    assert.equal(redacted, 'http://127.0.0.1:3080/connect?token=[redacted]&interactions=answer');
  });

  it('複数のtokenをすべて隠す', () => {
    const redacted = redact_text('http://127.0.0.1:3080/x?token=one&next=1&token=two');
    assert.equal(redacted.includes('one'), false);
    assert.equal(redacted.includes('two'), false);
    assert.equal(redacted, 'http://127.0.0.1:3080/x?token=[redacted]&next=1&token=[redacted]');
  });

  it('fragment内のtokenを隠す', () => {
    const redacted = redact_text('http://127.0.0.1:3080/x#token=shard');
    assert.equal(redacted.includes('shard'), false);
    assert.equal(redacted, 'http://127.0.0.1:3080/x#token=[redacted]');
  });

  it('tokenがない行は変えない', () => {
    assert.equal(redact_text('http://127.0.0.1:3080/sessions'), 'http://127.0.0.1:3080/sessions');
  });

  it('先頭のtokenを隠す', () => {
    assert.equal(redact_text('token=abc123'), 'token=[redacted]');
  });

  it('大文字のtokenを隠す', () => {
    assert.equal(redact_text('http://127.0.0.1:3080/x?TOKEN=abc'), 'http://127.0.0.1:3080/x?TOKEN=[redacted]');
  });

  it('語中のtokenは隠さない', () => {
    assert.equal(redact_text('mytoken=abc'), 'mytoken=abc');
    assert.equal(redact_text('http://127.0.0.1:3080/x?mytoken=abc'), 'http://127.0.0.1:3080/x?mytoken=abc');
    assert.equal(redact_text('(mytoken=abc)'), '(mytoken=abc)');
  });

  it('cookie値を隠す', () => {
    assert.equal(redact_text('cookie=a=b'), 'cookie=[redacted]');
    assert.equal(redact_text('http://127.0.0.1:3080/x?cookie=secret'), 'http://127.0.0.1:3080/x?cookie=[redacted]');
    assert.equal(redact_text('mycookie=abc'), 'mycookie=abc');
  });

  it('Cookie見出しの値を隠す', () => {
    assert.equal(redact_text('Cookie: session=abc'), 'Cookie: [redacted]');
    assert.equal(redact_text('Set-Cookie: a=b; Path=/'), 'Set-Cookie: [redacted]; Path=/');
    assert.equal(redact_text('cookie: abc'), 'cookie: [redacted]');
  });

  it('引用符直後のtokenを隠して閉じ記号を残す', () => {
    assert.equal(redact_text('"token=abc"'), '"token=[redacted]"');
    assert.equal(redact_text("'TOKEN=abc'"), "'TOKEN=[redacted]'");
  });

  it('括弧と区切り直後のtokenを隠して閉じ記号を残す', () => {
    assert.equal(redact_text('(token=abc)'), '(token=[redacted])');
    assert.equal(redact_text('note:token=abc'), 'note:token=[redacted]');
    assert.equal(redact_text('a,token=abc'), 'a,token=[redacted]');
  });

  it('/や=や.の直後のtokenを隠す', () => {
    assert.equal(redact_text('x/token=abc'), 'x/token=[redacted]');
    assert.equal(redact_text('a=token=abc'), 'a=token=[redacted]');
    assert.equal(redact_text('v1.token=abc'), 'v1.token=[redacted]');
  });

  it('空のtoken値も隠す', () => {
    assert.equal(redact_text('?token='), '?token=[redacted]');
    assert.equal(redact_text('?token=&next=1'), '?token=[redacted]&next=1');
  });

  it('単語末尾のtokenは隠さない', () => {
    assert.equal(redact_text('atoken=abc'), 'atoken=abc');
    assert.equal(redact_text('_token=abc'), '_token=abc');
  });

  it('ハイフン直後のtokenは隠す', () => {
    assert.equal(redact_text('my-token=abc'), 'my-token=[redacted]');
  });

  it('非ASCII直後のtokenは隠す', () => {
    assert.equal(redact_text('日本語token=abc'), '日本語token=[redacted]');
  });

  it('山括弧内のtokenを隠して閉じ記号を残す', () => {
    assert.equal(redact_text('<token=abc>'), '<token=[redacted]>');
  });

  it('疑問符以降は値に含めない', () => {
    assert.equal(redact_text('token=abc?x=1'), 'token=[redacted]?x=1');
  });

  it('文末ピリオドは値に含めて隠す', () => {
    assert.equal(redact_text('see token=abc.'), 'see token=[redacted]');
  });
});

describe('format_error', () => {
  it('Errorの文言を隠して返す', () => {
    const text = format_error(new Error('get http://example.invalid/connect?token=leaked failed'));
    assert.equal(text.includes('leaked'), false);
    assert.equal(text.includes('[redacted]'), true);
  });

  it('stack内のtokenを隠す', () => {
    const failure = new Error('boom');
    failure.stack = 'Error: boom\n    at x (http://example.invalid/?token=shard)';
    const text = format_error(failure);
    assert.equal(text.includes('shard'), false);
    assert.equal(text.includes('boom'), true);
  });

  it('原因連鎖を辿る', () => {
    const text = format_error(new Error('outer', { cause: new Error('get http://example.invalid/?token=deep failed') }));
    assert.equal(text.includes('outer'), true);
    assert.equal(text.includes('deep'), false);
  });

  it('messageとstackの両方を出す', () => {
    const failure = new Error('mark http://example.invalid/?token=one');
    failure.stack = 'Error: mark\n    at clean (node:internal/place)';
    const text = format_error(failure);
    assert.equal(text.includes('one'), false);
    assert.equal(text.includes('mark'), true);
    assert.equal(text.includes('at clean'), true);
  });

  it('name行を出す', () => {
    const text = format_error({ name: 'CustomMark', message: 'm' });
    assert.equal(text.includes('CustomMark'), true);
  });

  it('name内のtokenを隠す', () => {
    const text = format_error({ name: 'bad?token=n1', message: 'm' });
    assert.equal(text.includes('n1'), false);
    assert.equal(text.includes('[redacted]'), true);
  });

  it('循環で打ち切る', () => {
    const failure = new Error('loop');
    failure.cause = failure;
    assert.equal(format_error(failure).includes('[cyclic]'), true);
  });

  it('Errorでない値を文字列化する', () => {
    assert.equal(format_error(42), '42');
  });

  it('文字列throwを隠して返す', () => {
    const text = format_error('fail http://example.invalid/?token=plain');
    assert.equal(text.includes('plain'), false);
    assert.equal(text.includes('[redacted]'), true);
  });

  it('message持ちのplain objectを読む', () => {
    const text = format_error({ message: 'fail http://example.invalid/?token=realm' });
    assert.equal(text.includes('realm'), false);
    assert.equal(text.includes('[redacted]'), true);
  });

  it('errors配列を辿る', () => {
    const text = format_error({
      message: 'many',
      errors: [new Error('first http://example.invalid/?token=one'), new Error('second')],
    });
    assert.equal(text.includes('many'), true);
    assert.equal(text.includes('second'), true);
    assert.equal(text.includes('token=one'), false);
  });

  it('getterが投げても落ちない', () => {
    const thrown = {
      get message(): string {
        throw new Error('getter');
      },
    };
    assert.equal(typeof format_error(thrown), 'string');
  });

  it('stackのgetterが投げても文言を出す', () => {
    const failure = {
      message: 'mark',
      get stack(): string {
        throw new Error('getter');
      },
    };
    const text = format_error(failure);
    assert.equal(text.includes('mark'), true);
  });

  it('causeのgetterが投げても文言を出す', () => {
    const failure = {
      message: 'mark',
      get cause(): unknown {
        throw new Error('getter');
      },
    };
    assert.equal(format_error(failure).includes('mark'), true);
  });

  it('errorsのgetterが投げても文言を出す', () => {
    const failure = {
      message: 'mark',
      get errors(): unknown {
        throw new Error('getter');
      },
    };
    assert.equal(format_error(failure).includes('mark'), true);
  });

  it('errorsが配列でなくても落とさず出す', () => {
    const text = format_error({ message: 'mark', errors: 'http://example.invalid/?token=no' });
    assert.equal(text.includes('mark'), true);
    assert.equal(text.includes('no'), false);
    assert.equal(text.includes('[redacted]'), true);
  });

  it('undefinedとnullは空にする', () => {
    assert.equal(format_error(undefined), '');
    assert.equal(format_error(null), '');
  });

  it('共有された原因を二回出す', () => {
    const shared = { message: 'shared-mark' };
    const text = format_error({ message: 'parent', cause: shared, errors: [shared] });
    assert.equal(text.split('shared-mark').length - 1, 2);
    assert.equal(text.includes('[cyclic]'), false);
  });

  it('nameだけでも出す', () => {
    assert.equal(format_error({ name: 'OnlyMark' }).includes('OnlyMark'), true);
  });

  it('空のmessageは行を出さない', () => {
    assert.equal(format_error({ name: 'OnlyMark', message: '' }), 'OnlyMark');
  });

  it('空だけのobjectは文字形に落ちる', () => {
    assert.equal(format_error({ message: '', stack: '' }), '[object Object]');
  });

  it('空白のみの文言は行を出さない', () => {
    assert.equal(format_error('   '), '');
    assert.equal(format_error({ message: '   ' }), '[object Object]');
  });

  it('空の原因は辿らず文言だけ出す', () => {
    assert.equal(format_error({ message: 'mark', cause: '' }), 'mark');
    assert.equal(format_error({ message: 'mark', errors: ['  ', null] }), 'mark');
  });

  it('空の原因は無いものとして扱う', () => {
    assert.equal(format_error({ message: '   ', cause: '' }), format_error({ message: '   ' }));
    assert.equal(format_error({ message: '   ', cause: '  ' }), format_error({ message: '   ' }));
    assert.equal(format_error({ message: 'mark', cause: '  ' }), 'mark');
  });

  it('空白のみのerrorsは無いものとして扱う', () => {
    assert.equal(format_error({ errors: ['  '] }), '[object Object]');
    assert.equal(format_error({ message: '   ', errors: '  ' }), format_error({ message: '   ' }));
  });

  it('文中の空白のみ行を落とす', () => {
    assert.equal(format_error({ message: 'a\n\nb' }), 'a\nb');
    assert.equal(format_error({ message: 'mark', stack: 'Error: mark\n\n    at place' }), 'mark\nError: mark\n    at place');
  });
});
