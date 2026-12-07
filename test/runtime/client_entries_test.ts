import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import {
  apply_file_upload,
  inject_file_upload,
  apply_session_controller,
  inject_session_controller,
  session_source,
} from '../../src/runtime/client_entries.ts';

const package_of = (name: string): { readonly version: string } => {
  const text = readFileSync(new URL(`../../node_modules/${name}/package.json`, import.meta.url), 'utf8');
  return JSON.parse(text) as { readonly version: string };
};

const root_dependencies = (): Record<string, string> => {
  const text = readFileSync(new URL('../../package.json', import.meta.url), 'utf8');
  return (JSON.parse(text) as { readonly dependencies: Record<string, string> }).dependencies;
};

describe('client_entries', () => {
  it('深掘り先の実行ファイルが存在する', () => {
    assert.equal(existsSync(new URL('../../node_modules/@deepseek-ai/dsh-client-file-upload/lib/types/client/index.js', import.meta.url)), true);
    assert.equal(existsSync(new URL('../../node_modules/@deepseek-ai/dsh-api-session-controller/lib/types/client/index.js', import.meta.url)), true);
  });

  it('深掘り先の版が固定版と一致する', () => {
    const pinned = root_dependencies();
    for (const name of ['@deepseek-ai/dsh-client-file-upload', '@deepseek-ai/dsh-api-session-controller']) {
      assert.equal(package_of(name).version, pinned[name]);
    }
  });

  it('適用関数と注入指定を出す', () => {
    assert.equal(typeof apply_file_upload, 'function');
    assert.equal(typeof apply_session_controller, 'function');
    assert.ok(Array.isArray(inject_file_upload));
    assert.ok(Array.isArray(inject_session_controller));
    assert.ok(inject_session_controller.includes('remote.session'));
  });

  it('参照元がdshNvimである', () => {
    assert.equal(session_source, 'dshNvim');
  });
});
