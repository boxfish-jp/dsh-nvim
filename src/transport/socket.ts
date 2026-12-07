import WebSocket from 'ws';

export type ConnectionStatus = 'connecting' | 'open' | 'closed';

export const to_socket_url = (http_url: string): string => {
  const url = new URL(http_url);
  if (url.protocol !== 'http:' && url.protocol !== 'https:') {
    throw new TypeError('socket url must be http or https');
  }
  url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:';
  return url.toString();
};

export const socket_headers = (cookie: string): { readonly headers: Record<string, string> } =>
  ({ headers: { cookie } });

export type SocketFactory = (url: string, options: { readonly headers: Record<string, string> }) => unknown;

export const open_socket = (
  url: string,
  cookie: string,
  factory: SocketFactory = (target, options) => new WebSocket(target, options),
): unknown => factory(to_socket_url(url), socket_headers(cookie));
