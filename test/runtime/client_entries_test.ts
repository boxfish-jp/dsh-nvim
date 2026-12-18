import { describe, it } from 'vitest'
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import {
  apply_file_upload,
  inject_file_upload,
  apply_session_controller,
  inject_session_controller,
  session_source,
} from '../../src/runtime/client_entries.ts'

const package_of = (name: string): { readonly version: string } => {
  const text = readFileSync(new URL(`../../node_modules/${name}/package.json`, import.meta.url), 'utf8')
  const parsed: unknown = JSON.parse(text)
  if (typeof parsed !== 'object' || parsed === null || !('version' in parsed) || typeof parsed.version !== 'string') {
    throw new Error(`unexpected package manifest for ${name}`)
  }
  return { version: parsed.version }
}

const root_dependencies = (): Record<string, string> => {
  const text = readFileSync(new URL('../../package.json', import.meta.url), 'utf8')
  const parsed: unknown = JSON.parse(text)
  if (typeof parsed !== 'object' || parsed === null || !('dependencies' in parsed)) {
    throw new Error('unexpected root package.json')
  }
  const found: unknown = parsed.dependencies
  if (typeof found !== 'object' || found === null) {
    throw new Error('unexpected root dependencies')
  }
  const table: Record<string, string> = {}
  for (const [key, value] of Object.entries(found)) {
    if (typeof value !== 'string') throw new Error(`unexpected dependency entry for ${key}`)
    table[key] = value
  }
  return table
}

describe('client_entries', () => {
  it('深掘り先の実行ファイルが存在する', () => {
    assert.equal(
      existsSync(
        new URL('../../node_modules/@deepseek-ai/dsh-client-file-upload/lib/types/client/index.js', import.meta.url),
      ),
      true,
    )
    assert.equal(
      existsSync(
        new URL(
          '../../node_modules/@deepseek-ai/dsh-api-session-controller/lib/types/client/index.js',
          import.meta.url,
        ),
      ),
      true,
    )
  })

  it('深掘り先の版が固定版と一致する', () => {
    const pinned = root_dependencies()
    for (const name of ['@deepseek-ai/dsh-client-file-upload', '@deepseek-ai/dsh-api-session-controller']) {
      assert.equal(package_of(name).version, pinned[name])
    }
  })

  it('適用関数と注入指定を出す', () => {
    assert.equal(typeof apply_file_upload, 'function')
    assert.equal(typeof apply_session_controller, 'function')
    assert.ok(Array.isArray(inject_file_upload))
    assert.ok(Array.isArray(inject_session_controller))
    assert.ok(inject_session_controller.includes('remote.session'))
  })

  it('参照元がdshNvimである', () => {
    assert.equal(session_source, 'dshNvim')
  })
})
