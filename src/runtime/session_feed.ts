import type { SessionEventLikeEntry } from '@deepseek-ai/dsh-api-session-controller/client';
import type { ItemsChange, SessionItemsParams, TranscriptItem } from '../wire/protocol.ts';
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

export type SessionFeedRead = {
  readonly items: readonly TranscriptItem[];
  readonly revision: number;
  readonly hasMore: boolean;
};

export type SessionFeed = {
  readonly read: () => SessionFeedRead;
  readonly dispose: () => void;
};

export const create_session_feed = (
  session_id: string,
  source: SessionEventFeed,
  sink: ItemsSink,
): SessionFeed => {
  let previous: readonly TranscriptItem[] | undefined;
  const read = (): SessionFeedRead => {
    const snapshot = source.getSnapshot();
    previous = project_entries(snapshot.entries);
    return { items: previous, revision: snapshot.revision, hasMore: snapshot.hasMore };
  };
  const unsubscribe = source.subscribe(() => {
    const snapshot = source.getSnapshot();
    const next = project_entries(snapshot.entries);
    const change: ItemsChange = previous === undefined
      ? { kind: 'append', items: [...next] }
      : diff_items(previous, next);
    previous = next;
    sink({ sessionId: session_id, revision: snapshot.revision, change });
  });
  return {
    read,
    dispose: (): void => {
      unsubscribe();
    },
  };
};
