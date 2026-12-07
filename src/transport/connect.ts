export type TokenEndpoint = {
  readonly origin: string;
  readonly token: string;
};

export const parse_token_url = (raw: string): TokenEndpoint => {
  const url = new URL(raw);
  const token = url.searchParams.get('token');
  if (token === null || token === '') throw new TypeError('token url must carry a token query');
  return { origin: url.origin, token };
};

const build_connect_path = (token: string): string =>
  `/connect?token=${encodeURIComponent(token)}&interactions=answer`;

export const build_connect_url = (endpoint: TokenEndpoint): string => {
  if (endpoint.token === '') throw new TypeError('token must be a non-empty string');
  const base = new URL(endpoint.origin);
  return `${base.origin}${build_connect_path(endpoint.token)}`;
};

export const redact_url = (raw: string): string =>
  raw.replace(/([?&#;]token=)[^&#;]*/gu, '$1[redacted]');

export type CookieHeaders = {
  readonly getSetCookie: () => readonly string[];
};

export type CookieResponse = {
  readonly headers: CookieHeaders;
};

export type CookieFetch = (url: string) => Promise<CookieResponse>;

export const exchange_cookie = async (fetch_like: CookieFetch, endpoint: TokenEndpoint): Promise<string> => {
  const connect_url = build_connect_url(endpoint);
  let response: CookieResponse;
  try {
    response = await fetch_like(connect_url);
  } catch (cause) {
    throw new Error(`connect to ${endpoint.origin}/connect failed`, { cause });
  }
  const pairs = response.headers.getSetCookie()
    .map((line) => line.split(';', 1)[0] ?? '')
    .filter((pair) => pair !== '');
  if (pairs.length === 0) throw new Error('connect response carried no cookie');
  return pairs.join('; ');
};

export type HeaderInit = {
  readonly headers: Record<string, string>;
};

export type HeaderFetch = (url: URL, init: HeaderInit) => Promise<unknown>;

export const fetch_with_cookie = (
  fetch_impl: HeaderFetch,
  base: string,
  cookie: string,
): ((path: string) => Promise<unknown>) =>
  (path: string): Promise<unknown> => (async (): Promise<unknown> => {
    const base_url = new URL(base);
    const resolved = new URL(path, base_url);
    if (resolved.origin !== base_url.origin) throw new TypeError('cookie is only sent to the connection origin');
    return fetch_impl(resolved, { headers: { cookie } });
  })();
