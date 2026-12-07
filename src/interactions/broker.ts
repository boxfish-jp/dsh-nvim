import type { ApprovalOutcome } from '@deepseek-ai/dsh-user-approval/types';
import type { AskUserQuestionAnswer, AskUserQuestionItem } from '@deepseek-ai/dsh-user-questions';
import {
  is_interaction_respond_params,
  type InteractionClosedParams,
  type InteractionEventParams,
  type InteractionOutcome,
} from '../wire/protocol.ts';

export type NotifySink = (params: InteractionEventParams) => void;

export type ClosedSink = (params: InteractionClosedParams) => void;

export type BrokerLog = (line: string) => void;

export type BrokerSinks = {
  readonly notify: NotifySink;
  readonly closed: ClosedSink;
  readonly log: BrokerLog;
};

export type ScopeOf = (owner: unknown) => string | undefined;

export type ApprovalInput = {
  readonly agent?: unknown;
  readonly toolName: string;
  readonly reason?: string;
  readonly signal?: AbortSignal;
};

export type QuestionInput = {
  readonly agent?: unknown;
  readonly questions: readonly AskUserQuestionItem[];
  readonly signal?: AbortSignal;
};

export type ApprovalListener = (
  this: unknown,
  request: ApprovalInput,
  next: () => Promise<ApprovalOutcome>,
) => Promise<ApprovalOutcome>;

export type QuestionListener = (
  this: unknown,
  request: QuestionInput,
  next: () => Promise<AskUserQuestionAnswer>,
) => Promise<AskUserQuestionAnswer>;

export type ApprovalSubscriber = (listener: ApprovalListener) => () => void;

export type QuestionSubscriber = (listener: QuestionListener) => () => void;

export type RespondResult =
  | { readonly settled: true; readonly id: string }
  | { readonly settled: false; readonly message: string };

type PendingApproval = {
  readonly kind: 'approval';
  readonly id: string;
  announced: boolean;
  readonly settle: (outcome: ApprovalOutcome) => void;
};

type PendingQuestion = {
  readonly kind: 'question';
  readonly id: string;
  readonly question_ids: readonly string[];
  announced: boolean;
  readonly settle_answer: (answer: AskUserQuestionAnswer) => void;
  readonly settle_closed: (cause: unknown, outcome: InteractionOutcome) => void;
};

type Pending = PendingApproval | PendingQuestion;

export type InteractionBroker = {
  readonly approval_listener: ApprovalListener;
  readonly question_listener: QuestionListener;
  readonly respond: (params: unknown) => RespondResult;
  readonly dispose: () => void;
  readonly pending_count: () => number;
};

const invalid = (message: string): RespondResult => ({ settled: false, message });

const closed_of_question = (outcome: InteractionOutcome): 'cancelled' | 'unavailable' =>
  outcome === 'unavailable' ? 'unavailable' : 'cancelled';

const watch_abort = (
  signal: AbortSignal | undefined,
  on_abort: () => void,
): { readonly settled_early: boolean; readonly stop: () => void } => {
  if (signal === undefined) return { settled_early: false, stop: () => {} };
  if (signal.aborted) {
    on_abort();
    return { settled_early: true, stop: () => {} };
  }
  const listener = (): void => {
    on_abort();
  };
  signal.addEventListener('abort', listener, { once: true });
  return {
    settled_early: false,
    stop: (): void => {
      signal.removeEventListener('abort', listener);
    },
  };
};

export const create_interaction_broker = (sinks: BrokerSinks, scope_of: ScopeOf): InteractionBroker => {
  const pending = new Map<string, Pending>();
  let serial = 0;
  const next_id = (prefix: string): string => {
    serial += 1;
    return `${prefix}${serial}`;
  };
  const approval_listener: ApprovalListener = function (request, _next) {
    const id = next_id('a');
    const session_id = scope_of(this) ?? 'unknown';
    sinks.log(`interaction opened approval ${id} session ${session_id} tool ${request.toolName}`);
    let resolve_entry!: (outcome: ApprovalOutcome) => void;
    const answered = new Promise<ApprovalOutcome>((resolve) => {
      resolve_entry = resolve;
    });
    let stop_watching: () => void = () => {};
    const entry: PendingApproval = {
      kind: 'approval',
      id,
      announced: false,
      settle: (outcome) => {
        stop_watching();
        pending.delete(id);
        if (entry.announced) sinks.closed({ id, outcome });
        resolve_entry(outcome);
      },
    };
    pending.set(id, entry);
    const watched = watch_abort(request.signal, () => entry.settle('cancelled'));
    stop_watching = watched.stop;
    if (!watched.settled_early) {
      entry.announced = true;
      sinks.notify({
        request: {
          kind: 'approval',
          id,
          sessionId: session_id,
          toolName: request.toolName,
          ...(request.reason === undefined ? {} : { reason: request.reason }),
        },
      });
    }
    return answered;
  };
  const question_listener: QuestionListener = function (request, _next) {
    const id = next_id('q');
    const session_id = scope_of(this) ?? 'unknown';
    const question_ids = request.questions.map((question) => question.id);
    sinks.log(`interaction opened question ${id} session ${session_id} count ${question_ids.length}`);
    let resolve_entry!: (answer: AskUserQuestionAnswer) => void;
    let reject_entry!: (cause: unknown) => void;
    const answered = new Promise<AskUserQuestionAnswer>((resolve, reject) => {
      resolve_entry = resolve;
      reject_entry = reject;
    });
    let stop_watching: () => void = () => {};
    const entry: PendingQuestion = {
      kind: 'question',
      id,
      question_ids,
      announced: false,
      settle_answer: (answer) => {
        stop_watching();
        pending.delete(id);
        if (entry.announced) sinks.closed({ id, outcome: 'answered' });
        resolve_entry(answer);
      },
      settle_closed: (cause, outcome) => {
        stop_watching();
        pending.delete(id);
        if (entry.announced) sinks.closed({ id, outcome });
        reject_entry(cause);
      },
    };
    pending.set(id, entry);
    const watched = watch_abort(request.signal, () => entry.settle_closed(request.signal?.reason, 'cancelled'));
    stop_watching = watched.stop;
    if (!watched.settled_early) {
      entry.announced = true;
      sinks.notify({
        request: {
          kind: 'question',
          id,
          sessionId: session_id,
          questions: request.questions.map((question) => ({
            id: question.id,
            question: question.question,
            ...(question.detail === undefined ? {} : { detail: question.detail }),
            ...(question.header === undefined ? {} : { header: question.header }),
            ...(question.options === undefined
              ? {}
              : {
                options: question.options.map((option) => ({
                  label: option.label,
                  ...(option.description === undefined ? {} : { description: option.description }),
                })),
              }),
            ...(question.multiSelect === undefined ? {} : { multiSelect: question.multiSelect }),
          })),
        },
      });
    }
    return answered;
  };
  const respond = (params: unknown): RespondResult => {
    if (!is_interaction_respond_params(params)) {
      return invalid('respond needs an id, outcome, and answers for answered');
    }
    const entry = pending.get(params.id);
    if (entry === undefined) return invalid(`unknown interaction ${params.id}`);
    if (entry.kind === 'approval') {
      if (params.outcome === 'answered' || params.answers !== undefined) {
        return invalid('approval takes an outcome without answers');
      }
      entry.settle(params.outcome);
      return { settled: true, id: entry.id };
    }
    if (params.outcome !== 'answered') {
      entry.settle_closed(new Error(`question ${entry.id} ${params.outcome}`), closed_of_question(params.outcome));
      return { settled: true, id: entry.id };
    }
    if (params.answers === undefined) return invalid('answered needs answers');
    const seen = new Set(params.answers.map((answer) => answer.questionId));
    if (seen.size !== params.answers.length
      || seen.size !== entry.question_ids.length
      || entry.question_ids.some((asked) => !seen.has(asked))) {
      return invalid('answers must cover each question once');
    }
    entry.settle_answer({
      answers: params.answers.map((answer) => ({
        id: answer.questionId,
        selected: [...answer.selected],
        ...(answer.custom === undefined ? {} : { custom: answer.custom }),
      })),
    });
    return { settled: true, id: entry.id };
  };
  const dispose = (): void => {
    for (const entry of [...pending.values()]) {
      if (entry.kind === 'approval') {
        entry.settle('unavailable');
      } else {
        entry.settle_closed(new Error('interaction channel closed'), 'unavailable');
      }
    }
  };
  return {
    approval_listener,
    question_listener,
    respond,
    dispose,
    pending_count: () => pending.size,
  };
};

export const attach_interaction_broker = (
  subscribe_approval: ApprovalSubscriber,
  subscribe_question: QuestionSubscriber,
  scope_of: ScopeOf,
  sinks: BrokerSinks,
): InteractionBroker & { readonly detach: () => void } => {
  const broker = create_interaction_broker(sinks, scope_of);
  const stop_approval = subscribe_approval(broker.approval_listener);
  const stop_question = subscribe_question(broker.question_listener);
  return {
    ...broker,
    detach: (): void => {
      stop_approval();
      stop_question();
      broker.dispose();
    },
  };
};
