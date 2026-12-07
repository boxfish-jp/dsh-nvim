import type { SessionEventLikeEntry } from '@deepseek-ai/dsh-api-session-controller/client';
import type {
  ItemsChange,
  SessionItemsParams,
  SessionStateView,
  SessionStatus,
  TranscriptItem,
} from '../wire/protocol.ts';
import { diff_items, project_entries } from '../view/transcript.ts';

export type SessionFeedSnapshot = {
  readonly entries: readonly SessionEventLikeEntry[];
  readonly hasMore: boolean;
  readonly revision: number;
};

export type SessionEventFeed = {
  readonly getSnapshot: () => SessionFeedSnapshot;
  readonly subscribe: (listener: () => void) => () => void;
};

export type ItemsSink = (params: SessionItemsParams) => void;

export type StateSink = (state: SessionStateView) => void;

export type SessionSinks = {
  readonly items: ItemsSink;
  readonly state: StateSink;
};

export type SessionFeedRead = {
  readonly items: readonly TranscriptItem[];
  readonly revision: number;
  readonly hasMore: boolean;
  readonly state: SessionStateView;
};

export type SessionFeed = {
  readonly read: () => SessionFeedRead;
  readonly dispose: () => void;
};

export const window_status = (entries: readonly SessionEventLikeEntry[]): SessionStatus => {
  const open = new Set<number>();
  let failed = false;
  for (const entry of entries) {
    if (entry.type === 'transient') {
      open.add(entry.event.data.turn);
      continue;
    }
    const event = entry.event;
    if (event.type === 'turn/start') {
      open.add(event.data.turn);
    } else if (event.type === 'turn/end') {
      open.delete(event.data.turn);
      if (event.data.reason.kind === 'error') failed = true;
    }
  }
  if (open.size > 0) return 'busy';
  return failed ? 'error' : 'idle';
};

const state_of = (session_id: string, snapshot: SessionFeedSnapshot): SessionStateView => ({
  sessionId: session_id,
  status: window_status(snapshot.entries),
  hasMore: snapshot.hasMore,
  revision: snapshot.revision,
});

const same_state = (left: SessionStateView, right: SessionStateView): boolean =>
  left.status === right.status && left.hasMore === right.hasMore;

export const create_session_feed = (
  session_id: string,
  source: SessionEventFeed,
  sinks: SessionSinks,
): SessionFeed => {
  let previous: readonly TranscriptItem[] | undefined;
  let previous_state: SessionStateView | undefined;
  const read = (): SessionFeedRead => {
    const snapshot = source.getSnapshot();
    previous = project_entries(snapshot.entries);
    previous_state = state_of(session_id, snapshot);
    return {
      items: previous,
      revision: snapshot.revision,
      hasMore: snapshot.hasMore,
      state: previous_state,
    };
  };
  const unsubscribe = source.subscribe(() => {
    const snapshot = source.getSnapshot();
    const next = project_entries(snapshot.entries);
    const change: ItemsChange = previous === undefined
      ? { kind: 'append', items: [...next] }
      : diff_items(previous, next);
    previous = next;
    sinks.items({ sessionId: session_id, revision: snapshot.revision, change });
    const next_state = state_of(session_id, snapshot);
    if (previous_state === undefined || !same_state(previous_state, next_state)) {
      sinks.state(next_state);
    }
    previous_state = next_state;
  });
  return {
    read,
    dispose: (): void => {
      unsubscribe();
    },
  };
};
