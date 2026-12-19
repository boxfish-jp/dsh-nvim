import assert from 'node:assert/strict'
import { describe, it } from 'vitest'
import { create_job_handlers, type JobControl } from '../../src/runtime/job_handlers.ts'
import type { WireResponse } from '../../src/wire/protocol.ts'

const control_with = (overrides: Partial<JobControl> = {}): JobControl & { calls: string[] } => {
  const calls: string[] = []
  return {
    calls,
    kill: async (jobId) => {
      calls.push(`kill:${jobId}`)
      return { outcome: 'requested' }
    },
    follow: (jobId) => {
      calls.push(`follow:${jobId}`)
    },
    unfollow: (jobId) => {
      calls.push(`unfollow:${jobId}`)
    },
    ...overrides,
  }
}

const call = async (
  handlers: ReturnType<typeof create_job_handlers>,
  method: string,
  params: unknown,
): Promise<WireResponse> => {
  const handler = handlers[method]
  assert.ok(handler !== undefined)
  return await handler(1, params)
}

const error_code = (response: WireResponse): number | undefined =>
  response.kind === 'response' && 'error' in response ? response.error.code : undefined

const result_of = (response: WireResponse): unknown =>
  response.kind === 'response' && 'result' in response ? response.result : undefined

describe('job handlers', () => {
  it('jobs.killはjobIdを渡して結果を返す', async () => {
    const control = control_with()
    const response = await call(create_job_handlers(control), 'jobs.kill', { jobId: 'j1' })
    assert.deepEqual(result_of(response), { outcome: 'requested' })
    assert.deepEqual(control.calls, ['kill:j1'])
  })

  it('jobs.killはjobIdが無ければinvalid_params', async () => {
    const response = await call(create_job_handlers(control_with()), 'jobs.kill', {})
    assert.equal(error_code(response), -32602)
  })

  it('jobs.killの失敗はhost_errorになる', async () => {
    const control = control_with({
      kill: async () => {
        throw new Error('job/not-found')
      },
    })
    const response = await call(create_job_handlers(control), 'jobs.kill', { jobId: 'j1' })
    assert.equal(error_code(response), -32002)
  })

  it('jobs.followはjobIdで開始する', async () => {
    const control = control_with()
    const response = await call(create_job_handlers(control), 'jobs.follow', { jobId: 'j1' })
    assert.deepEqual(result_of(response), { started: true })
    assert.deepEqual(control.calls, ['follow:j1'])
  })

  it('jobs.followはjobIdが無ければinvalid_params', async () => {
    const handlers = create_job_handlers(control_with())
    assert.equal(error_code(await call(handlers, 'jobs.follow', {})), -32602)
  })

  it('jobs.followは開いているセッションが無ければsession_required', async () => {
    const control = control_with({
      follow: () => {
        throw Object.assign(new Error('no session'), { code: 'session_required' })
      },
    })
    const response = await call(create_job_handlers(control), 'jobs.follow', { jobId: 'j1' })
    assert.equal(error_code(response), -32001)
  })

  it('jobs.followは機能が無ければmethod_not_found', async () => {
    const control = control_with({
      follow: () => {
        throw Object.assign(new Error('unavailable'), { code: 'method_not_found' })
      },
    })
    const response = await call(create_job_handlers(control), 'jobs.follow', { jobId: 'j1' })
    assert.equal(error_code(response), -32601)
  })

  it('jobs.followの想定外の失敗はhost_errorになる', async () => {
    const control = control_with({
      follow: () => {
        throw new Error('boom')
      },
    })
    const response = await call(create_job_handlers(control), 'jobs.follow', { jobId: 'j1' })
    assert.equal(error_code(response), -32002)
  })

  it('jobs.unfollowはstreamを止める', async () => {
    const control = control_with()
    const response = await call(create_job_handlers(control), 'jobs.unfollow', { jobId: 'j1' })
    assert.deepEqual(result_of(response), { done: true })
    assert.deepEqual(control.calls, ['unfollow:j1'])
  })
})
