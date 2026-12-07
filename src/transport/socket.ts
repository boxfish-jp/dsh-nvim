import WebSocket from 'ws';

export type ConnectionStatus = 'connecting' | 'open' | 'closed';

export const to_socket_url = (http_url: string): string => {
  const url = new URL(http_url);
  if (url.protocol !== 'http:' && url.protocol !== 'https:') {
    throw new TypeError('socket url must be http or https');
  }
  url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:';
  url.search = '';
  url.hash = '';
  return url.toString();
};

export const socket_headers = (cookie: string): { readonly headers: Record<string, string> } =>
  ({ headers: { cookie } });

export type SocketEvents = {
  readonly on: (event: 'open' | 'close' | 'error', listener: () => void) => void;
  readonly close: () => void;
};

export type SocketFactory = (url: string, options: { readonly headers: Record<string, string> }) => SocketEvents;

export type SocketHandle = {
  readonly status: () => ConnectionStatus;
  readonly close: () => void;
  readonly socket: SocketEvents;
};

export const open_socket = (
  url: string,
  cookie: string,
  factory: SocketFactory = (target, options) => {
    const socket = new WebSocket(target, options);
    return {
      on: (event, listener) => {
        socket.on(event, listener);
      },
      close: () => {
        socket.close();
      },
    };
  },
): SocketHandle => {
  let current: ConnectionStatus = 'connecting';
  const socket = factory(to_socket_url(url), socket_headers(cookie));
  const close_once = (): void => {
    if (current === 'closed') return;
    current = 'closed';
    socket.close();
  };
  socket.on('open', () => {
    if (current === 'connecting') current = 'open';
  });
  socket.on('close', close_once);
  socket.on('error', close_once);
  return {
    status: () => current,
    close: close_once,
    socket,
  };
};
