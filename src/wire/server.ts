import {
  ERROR_CODES,
  is_known_method,
  make_error_response,
  make_response,
  negotiate_hello,
  type WireId,
  type WireMessage,
  type WireResponse,
} from '../wire/protocol.ts'
import { format_error } from '../transport/redact.ts'

export type ServerContext = {
  readonly bridge: string
  readonly dsh: string
  readonly on_shutdown: () => void
}

export type SessionHandler = (id: WireId, params: unknown) => Promise<WireResponse>

export type SessionHandlers = { readonly [method: string]: SessionHandler | undefined }

export const handle_message = (
  message: WireMessage,
  ctx: ServerContext,
  handlers?: SessionHandlers,
): WireResponse | Promise<WireResponse> | undefined => {
  if (message.kind !== 'request') return undefined
  if (message.method === 'hello') {
    const outcome = negotiate_hello(message.params, ctx)
    return outcome.ok
      ? make_response(message.id, outcome.result)
      : make_error_response(message.id, outcome.error.code, outcome.error.message)
  }
  if (message.method === 'shutdown') {
    return make_response(message.id, { ok: true })
  }
  if (!is_known_method(message.method)) {
    return make_error_response(message.id, ERROR_CODES.method_not_found, `unknown method ${message.method}`)
  }
  const handler = handlers?.[message.method]
  if (handler === undefined) {
    return make_error_response(
      message.id,
      ERROR_CODES.session_required,
      `method ${message.method} needs a live session`,
    )
  }
  try {
    return Promise.resolve(handler(message.id, message.params)).then(
      (response) => response,
      (cause: unknown) => handler_failure(message.id, cause),
    )
  } catch (cause) {
    return handler_failure(message.id, cause)
  }
}

const handler_failure = (id: WireId, cause: unknown): WireResponse => {
  const detail = format_error(cause)
  return make_error_response(
    id,
    ERROR_CODES.internal_error,
    detail === '' ? 'session handler failed' : `session handler failed: ${detail}`,
  )
}
