import { ERROR_CODES, make_error_response, make_response, type WireId, type WireResponse } from '../wire/protocol.ts'
import type { SessionHandlers } from '../wire/server.ts'

export type JobControl = {
  readonly kill: (jobId: string) => Promise<{ readonly outcome: string }>
  readonly follow: (jobId: string) => void
  readonly unfollow: (jobId: string) => void
}

const field = (params: unknown, key: string): unknown =>
  typeof params === 'object' && params !== null && !Array.isArray(params)
    ? (params as Record<string, unknown>)[key]
    : undefined

const job_id_of = (params: unknown): string | undefined => {
  const value = field(params, 'jobId')
  return typeof value === 'string' && value !== '' ? value : undefined
}

const message_of = (cause: unknown): string =>
  cause instanceof Error && cause.message !== '' ? cause.message : 'job request failed'

const failure = (id: WireId, cause: unknown): WireResponse => {
  const code =
    typeof cause === 'object' && cause !== null && 'code' in cause
      ? (cause as { readonly code: unknown }).code
      : undefined
  if (code === 'session_required') {
    return make_error_response(id, ERROR_CODES.session_required, message_of(cause))
  }
  if (code === 'method_not_found') {
    return make_error_response(id, ERROR_CODES.method_not_found, message_of(cause))
  }
  return make_error_response(id, ERROR_CODES.host_error, message_of(cause))
}

export const create_job_handlers = (control: JobControl): SessionHandlers => ({
  'jobs.kill': async (id, params) => {
    const job_id = job_id_of(params)
    if (job_id === undefined) {
      return make_error_response(id, ERROR_CODES.invalid_params, 'jobs.kill needs a jobId')
    }
    try {
      return make_response(id, await control.kill(job_id))
    } catch (cause) {
      return failure(id, cause)
    }
  },
  'jobs.follow': async (id, params) => {
    const job_id = job_id_of(params)
    if (job_id === undefined) {
      return make_error_response(id, ERROR_CODES.invalid_params, 'jobs.follow needs a jobId')
    }
    try {
      control.follow(job_id)
    } catch (cause) {
      return failure(id, cause)
    }
    return make_response(id, { started: true })
  },
  'jobs.unfollow': async (id, params) => {
    const job_id = job_id_of(params)
    if (job_id === undefined) {
      return make_error_response(id, ERROR_CODES.invalid_params, 'jobs.unfollow needs a jobId')
    }
    control.unfollow(job_id)
    return make_response(id, { done: true })
  },
})
