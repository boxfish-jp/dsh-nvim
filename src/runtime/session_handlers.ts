import type { Context } from '@deepseek-ai/cordis';
import {
  ERROR_CODES,
  make_error_response,
  make_response,
  type SessionMetaParams,
  type SessionSummaryView,
  type SessionUpdateQueueAction,
  type WireId,
  type WireResponse,
} from '../wire/protocol.ts'
import type { SessionHandlers } from '../wire/server.ts'
import {
  create_session_feed,
  type SessionEventFeed,
  type SessionFeed,
  type SessionSinks,
} from './session_feed.ts';
import type {
  ProjectionsFace,
  SessionEventLikeEntry,
  SessionListPhase,
  SessionRetainOptions,
  SessionTarget,
} from '@deepseek-ai/dsh-api-session-controller/client';
import type { PromptContentPart, QueueAction } from '@deepseek-ai/dsh-api-session-controller/types';
import type { MessageId } from '@deepseek-ai/dsh-llm/brand';
import type { SessionId, SessionSeq } from '@deepseek-ai/dsh-session/types';
import { brandNumber, brandString } from '@deepseek-ai/dsh-brand';
import { session_source } from './client_entries.ts';

export type SnapshotReader<T> = {
  readonly getSnapshot: () => T;
};

export type SessionOutcome<T> =
  | { readonly ok: true; readonly value: T }
  | { readonly ok: false; readonly error: { readonly code: string; readonly message: string } };

export type SessionListRow = {  readonly displayTitle?: unknown;
  readonly running?: unknown;
  readonly origin?: unknown;
  readonly cwd?: unknown;
  readonly parentId?: unknown;
};

export type SessionListView = {
  readonly ids: readonly string[];
  readonly byId: Readonly<Record<string, SessionListRow>>;
  readonly phase: SessionListPhase;
};

export type SessionWindowView = {
  readonly hasMore: boolean;
  readonly revision: number;
  readonly entries: readonly SessionEventLikeEntry[];
};

export type SessionView = {
  readonly prompt: (content: PromptContentPart[], mode: 'queue' | 'steer') => Promise<SessionOutcome<{ readonly accepted: true }>>;
  readonly cancel: () => Promise<SessionOutcome<{ readonly accepted: true }>>;
  readonly loadOlder: (options?: { readonly deferConsumption?: boolean }) => Promise<void>;
  readonly loadThrough: (seq: SessionSeq) => Promise<void>;
  readonly updateQueue: (itemId: MessageId, action: QueueAction) => Promise<SessionOutcome<{ readonly accepted: true }>>;
  readonly rename: (title: string) => Promise<SessionOutcome<{ readonly title: string; readonly seq: number }>>;
  readonly command: (line: string) => Promise<SessionOutcome<{ readonly matched: boolean }>>;
  readonly projections?: ProjectionsFace;
};

export type SessionLink = {
  readonly sessionId: string;
  readonly session: SessionView;
  readonly eventSource: SessionEventFeed;
};

export type SessionRetainer = {
  readonly sessionId: string;
  readonly binding: SessionLink;
  readonly ready: Promise<SessionLink>;
  readonly release: () => void;
};

export type SessionSearchItem = {
  readonly sessionId: string;
  readonly snippet: string;
};

export type SessionCatalog = {
  readonly list: SnapshotReader<SessionListView>;
  readonly retain: (target: SessionTarget, options: SessionRetainOptions) => SessionRetainer;
  readonly refresh: () => Promise<void>;
  readonly create: (opts?: { readonly cwd?: string; readonly agentPreset?: string }) => Promise<string>;
  readonly search: (query: string, signal: AbortSignal) => Promise<SessionOutcome<{ readonly items: readonly SessionSearchItem[]; readonly hasMore: boolean }>>;
  readonly scopeOf: (owner: Context) => string | undefined;
};

const is_record = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value);

const non_empty = (value: unknown): value is string =>
  typeof value === 'string' && value.length > 0;

const optional_string = (value: unknown): value is string | undefined =>
  value === undefined || typeof value === 'string';

const field_of = (params: unknown, name: string): unknown =>
  is_record(params) ? params[name] : undefined;

const invalid = (id: WireId, what: string): WireResponse =>
  make_error_response(id, ERROR_CODES.invalid_params, what);

const string_field = (value: unknown, key: string): string | undefined => {
  if (!is_record(value)) return undefined;
  const field = value[key];
  return non_empty(field) ? field : undefined;
};

const selection_of = (value: unknown): {
  readonly provider: string | undefined;
  readonly model: string | undefined;
  readonly effort: string | undefined;
} => {
  if (!is_record(value)) return { provider: undefined, model: undefined, effort: undefined };
  const chosen = value['next'] ?? value['lastUsed'];
  return {
    provider: string_field(chosen, 'provider'),
    model: string_field(chosen, 'model'),
    effort: string_field(chosen, 'reasoningEffort'),
  };
};

const session_meta = (session_id: string, projections: ProjectionsFace | undefined): SessionMetaParams => {
  const chosen = selection_of(projections?.faceOf('modelSelection').getSnapshot());
  const permission = string_field(projections?.faceOf('permissions').getSnapshot(), 'currentValue');
  return {
    sessionId: session_id,
    ...(chosen.provider === undefined ? {} : { provider: chosen.provider }),
    ...(chosen.model === undefined ? {} : { model: chosen.model }),
    ...(chosen.effort === undefined ? {} : { effort: chosen.effort }),
    ...(permission === undefined ? {} : { permission }),
  };
};

const same_meta = (left: SessionMetaParams, right: SessionMetaParams): boolean =>
  left.sessionId === right.sessionId
  && left.provider === right.provider
  && left.model === right.model
  && left.effort === right.effort
  && left.permission === right.permission;

const run_all_settled = (steps: readonly (() => void)[]): void => {
  for (const step of steps) {
    try {
      step();
    } catch {
    }
  }
};

const host_failure = (id: WireId, error: unknown): WireResponse => {
  if (typeof error === 'object' && error !== null
    && 'message' in error && typeof error.message === 'string') {
    const code = 'code' in error && typeof error.code === 'string' ? error.code : undefined;
    return code === undefined
      ? make_error_response(id, ERROR_CODES.host_error, error.message)
      : make_error_response(id, ERROR_CODES.host_error, error.message, { code });
  }
  return make_error_response(id, ERROR_CODES.host_error, 'host request failed');
};

const missing_session = (id: WireId, session_id: string): WireResponse =>
  make_error_response(id, ERROR_CODES.session_required, `no live session ${session_id}`);

const summary_view = (id: string, row: SessionListRow | undefined): SessionSummaryView => ({
  id,
  title: typeof row?.displayTitle === 'string' ? row.displayTitle : id,
  status: row?.running === true ? 'busy' : 'idle',
  ...(typeof row?.cwd === 'string' && row.cwd !== '' ? { cwd: row.cwd } : {}),
  ...(typeof row?.parentId === 'string' && row.parentId !== '' ? { parentId: row.parentId } : {}),
  ...(row?.origin === 'subagent' ? { origin: 'subagent' as const } : {}),
});

const queue_action_of = (action: SessionUpdateQueueAction, text: string | undefined): QueueAction | undefined => {
  if (action === 'remove') return { kind: 'remove' };
  if (action === 'steer') return { kind: 'steer' };
  if (text === undefined || text === '') return undefined;
  return { kind: 'edit', content: [{ type: 'text', text }] };
};

export type SessionHandlerSet = {
  readonly handlers: SessionHandlers;
  readonly dispose: () => void;
};

export type SessionHandlerSinks = SessionSinks & {
  readonly meta: (params: SessionMetaParams) => void;
};

export const create_session_handlers = (
  sessions: SessionCatalog,
  sinks: SessionHandlerSinks = { items: () => {}, state: () => {}, meta: () => {} },
): SessionHandlerSet => {
  const retained = new Map<string, {
    readonly reference: SessionRetainer;
    readonly feed: SessionFeed;
    readonly stop_meta: () => void;
  }>();
  const face_of = (session_id: string) => retained.get(session_id)?.reference.binding.session;

  const dispose = (): void => {
    for (const entry of retained.values()) {
      run_all_settled([entry.stop_meta, () => entry.feed.dispose(), () => entry.reference.release()]);
    }
    retained.clear();
  };

  const handlers: SessionHandlers = {
    'sessions.list': async (id) => {
      const snapshot = sessions.list.getSnapshot();
      return make_response(id, {
        sessions: snapshot.ids.map((session_id) => summary_view(session_id, snapshot.byId[session_id])),
        phase: snapshot.phase,
      });
    },
    'sessions.refresh': async (id) => {
      try {
        await sessions.refresh();
      } catch (cause) {
        return host_failure(id, cause);
      }
      return make_response(id, { phase: sessions.list.getSnapshot().phase });
    },
    'sessions.create': async (id, params) => {
      const cwd = field_of(params, 'cwd');
      const preset = field_of(params, 'agentPreset');
      if (!optional_string(cwd) || !optional_string(preset)) return invalid(id, 'create needs string cwd and agentPreset');
      try {
        const created = await sessions.create({
          ...(cwd === undefined ? {} : { cwd }),
          ...(preset === undefined ? {} : { agentPreset: preset }),
        });
        return make_response(id, { sessionId: created });
      } catch (cause) {
        return host_failure(id, cause);
      }
    },
    'sessions.search': async (id, params) => {
      const query = field_of(params, 'query');
      if (typeof query !== 'string' || query.trim() === '') return invalid(id, 'search needs a non-blank query');
      const outcome = await sessions.search(query, AbortSignal.timeout(30000));
      if (!outcome.ok) return host_failure(id, outcome.error);
      return make_response(id, {
        items: outcome.value.items.map((item) => ({ sessionId: item.sessionId, snippet: item.snippet })),
        hasMore: outcome.value.hasMore,
      });
    },
    'session.open': async (id, params) => {
      const session_id = field_of(params, 'sessionId');
      if (!non_empty(session_id)) return invalid(id, 'open needs a sessionId');
      const existing = retained.get(session_id);
      if (existing !== undefined) {
        const read = existing.feed.read();
        return make_response(id, {
          sessionId: session_id,
          state: read.state,
          items: read.items,
          revision: read.revision,
          meta: session_meta(session_id, existing.reference.binding.session.projections),
        });
      }
      let reference: SessionRetainer | undefined;
      try {
        reference = sessions.retain(brandString<SessionId>(session_id), { source: session_source });
        await reference.ready;
      } catch (cause) {
        reference?.release();
        return host_failure(id, cause);
      }
      const opened = reference;
      const stops: Array<() => void> = [];
      const stop_meta = (): void => {
        while (stops.length > 0) {
          try {
            stops.pop()?.();
          } catch {
          }
        }
      };
      let feed: SessionFeed | undefined;
      try {
        feed = create_session_feed(session_id, opened.binding.eventSource, sinks);
        const projections = opened.binding.session.projections;
        const meta = session_meta(session_id, projections);
        if (projections !== undefined) {
          let previous = meta;
          const notify = (): void => {
            const next = session_meta(session_id, projections);
            if (same_meta(previous, next)) return;
            previous = next;
            sinks.meta(next);
          };
          stops.push(projections.faceOf('modelSelection').subscribe(notify));
          stops.push(projections.faceOf('permissions').subscribe(notify));
        }
        retained.set(session_id, { reference: opened, feed, stop_meta });
        const read = feed.read();
        return make_response(id, {
          sessionId: session_id,
          state: read.state,
          items: read.items,
          revision: read.revision,
          meta,
        });
      } catch (cause) {
        if (retained.get(session_id)?.reference === opened) retained.delete(session_id);
        run_all_settled([stop_meta, () => feed?.dispose(), () => opened.release()]);
        return host_failure(id, cause);
      }
    },
    'session.release': async (id, params) => {
      const session_id = field_of(params, 'sessionId');
      if (!non_empty(session_id)) return invalid(id, 'release needs a sessionId');
      const entry = retained.get(session_id);
      if (entry === undefined) return missing_session(id, session_id);
      retained.delete(session_id);
      run_all_settled([entry.stop_meta, () => entry.feed.dispose(), () => entry.reference.release()]);
      return make_response(id, { done: true });
    },
    'session.prompt': async (id, params) => {
      const session_id = field_of(params, 'sessionId');
      const text = field_of(params, 'text');
      if (!non_empty(session_id) || !non_empty(text)) return invalid(id, 'prompt needs a sessionId and text');
      const session = face_of(session_id);
      if (session === undefined) return missing_session(id, session_id);
      const outcome = await session.prompt([{ type: 'text', text }], 'queue');
      if (!outcome.ok) return host_failure(id, outcome.error);
      return make_response(id, outcome.value);
    },
    'session.cancel': async (id, params) => {
      const session_id = field_of(params, 'sessionId');
      if (!non_empty(session_id)) return invalid(id, 'cancel needs a sessionId');
      const session = face_of(session_id);
      if (session === undefined) return missing_session(id, session_id);
      const outcome = await session.cancel();
      if (!outcome.ok) return host_failure(id, outcome.error);
      return make_response(id, outcome.value);
    },
    'session.loadOlder': async (id, params) => {
      const session_id = field_of(params, 'sessionId');
      if (!non_empty(session_id)) return invalid(id, 'loadOlder needs a sessionId');
      const session = face_of(session_id);
      if (session === undefined) return missing_session(id, session_id);
      try {
        await session.loadOlder();
      } catch (cause) {
        return host_failure(id, cause);
      }
      return make_response(id, { done: true });
    },
    'session.loadThrough': async (id, params) => {
      const session_id = field_of(params, 'sessionId');
      const seq = field_of(params, 'seq');
      if (!non_empty(session_id) || typeof seq !== 'number' || !Number.isInteger(seq) || seq < 0) {
        return invalid(id, 'loadThrough needs a sessionId and a non-negative integer seq');
      }
      const session = face_of(session_id);
      if (session === undefined) return missing_session(id, session_id);
      try {
        await session.loadThrough(brandNumber<SessionSeq>(seq));
      } catch (cause) {
        return host_failure(id, cause);
      }
      return make_response(id, { done: true });
    },
    'session.updateQueue': async (id, params) => {
      const session_id = field_of(params, 'sessionId');
      const item_id = field_of(params, 'itemId');
      const action = field_of(params, 'action');
      const text = field_of(params, 'text');
      if (!non_empty(session_id) || !non_empty(item_id)
        || (action !== 'edit' && action !== 'remove' && action !== 'steer')
        || !optional_string(text)) {
        return invalid(id, 'updateQueue needs a sessionId, itemId, action, and text for edit');
      }
      const queue_action = queue_action_of(action, text);
      if (queue_action === undefined) return invalid(id, 'edit needs non-empty text');
      const session = face_of(session_id);
      if (session === undefined) return missing_session(id, session_id);
      const outcome = await session.updateQueue(brandString<MessageId>(item_id), queue_action);
      if (!outcome.ok) return host_failure(id, outcome.error);
      return make_response(id, outcome.value);
    },
    'session.rename': async (id, params) => {
      const session_id = field_of(params, 'sessionId');
      const title = field_of(params, 'title');
      if (!non_empty(session_id) || !non_empty(title)) return invalid(id, 'rename needs a sessionId and title');
      const session = face_of(session_id);
      if (session === undefined) return missing_session(id, session_id);
      const outcome = await session.rename(title);
      if (!outcome.ok) return host_failure(id, outcome.error);
      return make_response(id, outcome.value);
    },
    'session.command': async (id, params) => {
      const session_id = field_of(params, 'sessionId');
      const line = field_of(params, 'line');
      if (!non_empty(session_id) || !non_empty(line)) return invalid(id, 'command needs a sessionId and line');
      const session = face_of(session_id);
      if (session === undefined) return missing_session(id, session_id);
      const outcome = await session.command(line);
      if (!outcome.ok) return host_failure(id, outcome.error);
      return make_response(id, outcome.value);
    },
  };
  return { handlers, dispose };
};
