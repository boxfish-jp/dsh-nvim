import { ERROR_CODES, is_known_method, make_error_response, make_response, negotiate_hello, type WireMessage, type WireResponse } from '../wire/protocol.ts';

export type ServerContext = {
  readonly bridge: string;
  readonly dsh: string;
  readonly on_shutdown: () => void;
};

export const handle_message = (message: WireMessage, ctx: ServerContext): WireResponse | undefined => {
  if (message.kind !== 'request') return undefined;
  if (message.method === 'hello') {
    const outcome = negotiate_hello(message.params, ctx);
    return outcome.ok
      ? make_response(message.id, outcome.result)
      : make_error_response(message.id, outcome.error.code, outcome.error.message);
  }
  if (message.method === 'shutdown') {
    ctx.on_shutdown();
    return make_response(message.id, { ok: true });
  }
  if (!is_known_method(message.method)) {
    return make_error_response(message.id, ERROR_CODES.method_not_found, `unknown method ${message.method}`);
  }
  return make_error_response(message.id, ERROR_CODES.method_not_found, `method ${message.method} needs a live session`);
};
