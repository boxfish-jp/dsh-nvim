import { ERROR_CODES, make_error_response, make_response } from '../wire/protocol.ts';
import type { SessionHandlers } from '../wire/server.ts';
import type { InteractionBroker } from './broker.ts';

export const create_interaction_handlers = (broker: InteractionBroker): SessionHandlers => ({
  'interaction.respond': async (id, params) => {
    const result = broker.respond(params);
    if (!result.settled) return make_error_response(id, ERROR_CODES.invalid_params, result.message);
    return make_response(id, { ok: true });
  },
});
