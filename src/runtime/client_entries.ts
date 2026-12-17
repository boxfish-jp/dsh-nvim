import {
  apply as apply_file_upload,
  inject as inject_file_upload,
} from '../../node_modules/@deepseek-ai/dsh-client-file-upload/lib/types/client/index.js';
import {
  apply as apply_session_controller,
  inject as inject_session_controller,
} from '../../node_modules/@deepseek-ai/dsh-api-session-controller/lib/types/client/index.js';
import {
  apply as apply_workspace_controller,
  inject as inject_workspace_controller,
} from '../../node_modules/@deepseek-ai/dsh-api-workspace-controller/lib/types/client/index.js';
import type { SessionReferenceSource } from '@deepseek-ai/dsh-api-session-controller/client';

export {
  apply_file_upload,
  inject_file_upload,
  apply_session_controller,
  inject_session_controller,
  apply_workspace_controller,
  inject_workspace_controller,
};

declare module '@deepseek-ai/dsh-api-session-controller/client' {
  interface SessionReferenceSourceMap {
    dshNvim: unknown;
  }
}

export const session_source: SessionReferenceSource = 'dshNvim';
