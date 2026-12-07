import { createServer } from 'node:http';
import { createCipheriv, createDecipheriv, createHash, randomBytes } from 'node:crypto';
import { pathToFileURL } from 'node:url';

export const providers = Object.freeze({
  jira: {
    authorization: 'https://auth.atlassian.com/authorize',
    token: 'https://auth.atlassian.com/oauth/token',
    scope: 'read:jira-work offline_access',
    authorizationParameters: { audience: 'api.atlassian.com', prompt: 'consent' },
    json: true,
  },
  asana: {
    authorization: 'https://app.asana.com/-/oauth_authorize',
    token: 'https://app.asana.com/-/oauth_token',
    scope: 'tasks:read workspaces:read',
    pkce: true,
  },
  clickup: {
    authorization: 'https://app.clickup.com/api',
    token: 'https://api.clickup.com/api/v2/oauth/token',
    json: true,
  },
  gitlab: {
    authorization: 'https://gitlab.com/oauth/authorize',
    token: 'https://gitlab.com/oauth/token',
    scope: 'read_api',
    pkce: true,
  },
});

const token = () => randomBytes(32).toString('base64url');
const hash = (text) => createHash('sha256').update(text).digest('base64url');
const validID = (value) => typeof value === 'string' && /^[A-Za-z0-9_-]{43}$/.test(value);
const validCredential = (value) => typeof value === 'string' && /^[\x21-\x7e]{1,8192}$/.test(value);
const lifetime = 5 * 60 * 1000;
const headers = {
  'Cache-Control': 'no-store',
  'Content-Security-Policy': "default-src 'none'; frame-ancestors 'none'",
  'Referrer-Policy': 'no-referrer',
  'X-Content-Type-Options': 'nosniff',
};

function reply(response, status, value, browser = false) {
  response.writeHead(status, { ...headers, 'Content-Type': browser ? 'text/plain; charset=utf-8' : 'application/json' });
  response.end(browser ? value : JSON.stringify(value));
}

function failure(status) {
  return Object.assign(new Error('OAuth request failed'), { status });
}

async function readJSON(request) {
  if (request.headers['content-type'] !== 'application/json') throw failure(415);
  const chunks = [];
  let length = 0;
  for await (const chunk of request) {
    length += chunk.length;
    if (length > 16_384) throw failure(413);
    chunks.push(chunk);
  }
  try {
    const payload = JSON.parse(Buffer.concat(chunks));
    if (payload && typeof payload === 'object' && !Array.isArray(payload)) return payload;
  } catch {}
  throw failure(400);
}

function seal(key, source, value, now) {
  const nonce = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm', key, nonce);
  const payload = cipher.update(JSON.stringify({ source, value, until: now + 90 * 86_400_000 }));
  return Buffer.concat([nonce, payload, cipher.final(), cipher.getAuthTag()]).toString('base64url');
}

function unseal(key, ticket, source, now) {
  if (typeof ticket !== 'string' || !/^[A-Za-z0-9_-]{50,14500}$/.test(ticket)) throw failure(401);
  try {
    const bytes = Buffer.from(ticket, 'base64url');
    const cipher = createDecipheriv('aes-256-gcm', key, bytes.subarray(0, 12));
    cipher.setAuthTag(bytes.subarray(-16));
    const payload = JSON.parse(Buffer.concat([cipher.update(bytes.subarray(12, -16)), cipher.final()]));
    if (payload.source === source && payload.until > now && validCredential(payload.value)) return payload.value;
  } catch {}
  throw failure(401);
}

export function createBroker({ origin, credentials, key, fetcher = fetch, clock = Date.now }) {
  const publicURL = new URL(origin);
  if (publicURL.protocol !== 'https:' || publicURL.username || publicURL.password || publicURL.search
      || publicURL.hash || publicURL.pathname !== '/' || key.length !== 32) {
    throw new Error('Configure an HTTPS origin and a 32-byte session key.');
  }
  const configured = new Map(Object.entries(credentials).filter(([name, value]) =>
    Object.hasOwn(providers, name) && value.id && value.secret));
  const states = new Map();
  const clients = new Map();
  const refreshing = new Set();
  const perMinute = new Map();

  function rateLimit(request, operation, limit) {
    // Deploy behind one trusted TLS proxy that overwrites X-Real-IP.
    const client = request.headers['x-real-ip'] || request.socket.remoteAddress;
    const bucket = operation + ':' + client;
    const now = clock();
    for (const [id, value] of perMinute) if (value.until <= now) perMinute.delete(id);
    if (!perMinute.has(bucket) && perMinute.size >= 4096) throw failure(429);
    const record = perMinute.get(bucket) ?? { count: 0, until: now + 60_000 };
    if (record.count >= limit) throw failure(429);
    record.count++;
    perMinute.set(bucket, record);
  }

  function reap() {
    const now = clock();
    for (const [id, session] of clients) {
      if (session.until <= now) {
        states.delete(session.state);
        clients.delete(id);
      }
    }
  }

  async function exchange(source, fields, originalRefresh = null) {
    const provider = providers[source];
    const app = configured.get(source);
    const body = { ...fields, client_id: app.id, client_secret: app.secret };
    const result = await fetcher(provider.token, {
      method: 'POST', redirect: 'error', signal: AbortSignal.timeout(15000),
      headers: {
        Accept: 'application/json',
        'Content-Type': provider.json ? 'application/json' : 'application/x-www-form-urlencoded',
      },
      body: provider.json ? JSON.stringify(body) : new URLSearchParams(body),
    });
    if (!result.ok) throw failure(result.status === 400 || result.status === 401 || result.status === 403 ? 401 : 502);
    const reader = result.body?.getReader();
    if (!reader) throw failure(502);
    const chunks = [];
    let size = 0;
    try {
      for (;;) {
        const { value, done } = await reader.read();
        if (done) break;
        size += value.length;
        if (size > 65_536) throw failure(502);
        chunks.push(value);
      }
    } finally { await reader.cancel().catch(() => {}); }
    const data = JSON.parse(Buffer.concat(chunks));
    if (!validCredential(data.access_token)) throw failure(502);
    const refresh = data.refresh_token ?? originalRefresh;
    const expiry = Number(data.expires_in);
    if (source !== 'clickup' && (!validCredential(refresh) || !Number.isFinite(expiry) || expiry <= 0)) throw failure(502);
    return {
      access_token: data.access_token,
      expires_at: Number.isFinite(expiry) && expiry > 0 ? Math.floor(clock() / 1000 + Math.min(expiry, 86_400_000)) : null,
      refresh_ticket: validCredential(refresh) ? seal(key, source, refresh, clock()) : null,
    };
  }

  const server = createServer({ requestTimeout: 20_000, headersTimeout: 10_000 }, async (request, response) => {
    try {
      const url = new URL(request.url, publicURL);
      if (url.origin !== publicURL.origin) throw failure(400);
      const route = /^\/v1\/(jira|asana|clickup|gitlab)\/(start|callback|poll|refresh|cancel)$/.exec(url.pathname);
      if (!route) throw failure(404);
      const [, source, action] = route;
      if (!configured.has(source)) throw failure(503);
      const provider = providers[source];
      const app = configured.get(source);
      const redirect = new URL(`/v1/${source}/callback`, publicURL).href;
      reap();

      if (action === 'callback') {
        if (request.method !== 'GET') throw failure(405);
        const state = url.searchParams.getAll('state');
        const code = url.searchParams.getAll('code');
        const session = state.length === 1 && validID(state[0]) ? states.get(state[0]) : null;
        if (!session || session.source !== source) {
          return reply(response, 400, 'This sign-in expired or could not be verified. Return to Herm and try again.', true);
        }
        states.delete(state[0]);
        try {
          if (url.searchParams.has('error') || code.length !== 1 || !validCredential(code[0])) throw failure(401);
          const fields = source === 'clickup' ? { code: code[0] } :
            { grant_type: 'authorization_code', redirect_uri: redirect, code: code[0] };
          if (provider.pkce) fields.code_verifier = session.verifier;
          session.grant = await exchange(source, fields);
          if (session.until <= clock()) throw failure(401);
          return reply(response, 200, 'Sign-in complete. Return to Herm to finish connecting Tasks.', true);
        } catch {
          session.grant = null;
          session.failed = true;
          return reply(response, 400, 'Sign-in did not complete. Return to Herm and try again.', true);
        }
      }

      if (request.method !== 'POST' || url.search) throw failure(405);
      if (action === 'start') {
        rateLimit(request, action, 30);
        await readJSON(request);
        if (clients.size >= 512) throw failure(429);
        const session = { source, state: token(), verifier: token(), until: clock() + lifetime };
        const ticket = token();
        states.set(session.state, session);
        clients.set(hash(ticket), session);
        const auth = new URL(provider.authorization);
        const params = { client_id: app.id, redirect_uri: redirect, state: session.state, ...provider.authorizationParameters };
        if (source !== 'clickup') params.response_type = 'code';
        if (provider.scope) params.scope = provider.scope;
        if (provider.pkce) Object.assign(params, { code_challenge: hash(session.verifier), code_challenge_method: 'S256' });
        auth.search = new URLSearchParams(params);
        return reply(response, 200, { authorization_url: auth.href, ticket });
      }
      if (action === 'refresh') {
        rateLimit(request, action, 60);
        const body = await readJSON(request);
        const refresh = unseal(key, body.refresh_ticket, source, clock());
        const refreshID = hash(body.refresh_ticket);
        if (refreshing.has(refreshID) || refreshing.size >= 128) throw failure(429);
        refreshing.add(refreshID);
        try {
          const fields = { grant_type: 'refresh_token', refresh_token: refresh };
          if (source === 'gitlab') fields.redirect_uri = redirect;
          return reply(response, 200, await exchange(source, fields, refresh));
        } finally { refreshing.delete(refreshID); }
      }

      const bearer = request.headers.authorization?.match(/^Bearer ([A-Za-z0-9_-]{43})$/);
      const id = bearer && hash(bearer[1]);
      const session = id && clients.get(id);
      if (!session || session.source !== source) throw failure(401);
      if (action === 'cancel' || session.grant || session.failed) {
        clients.delete(id);
        states.delete(session.state);
      }
      if (action === 'cancel') return reply(response, 200, {});
      if (session.failed) return reply(response, 401, { error: 'authorization_failed' });
      return session.grant ? reply(response, 200, session.grant) : reply(response, 202, {});
    } catch (error) {
      if (!response.headersSent && !response.destroyed) reply(response, error.status ?? 502, { error: 'request_failed' });
    }
  });
  const cleanup = setInterval(reap, 30_000).unref();
  server.once('close', () => clearInterval(cleanup));
  return server;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const env = process.env;
  const credentials = Object.fromEntries(Object.keys(providers).map((source) => [
    source, { id: env[`HERM_OAUTH_${source.toUpperCase()}_CLIENT_ID`], secret: env[`HERM_OAUTH_${source.toUpperCase()}_CLIENT_SECRET`] },
  ]));
  const key = Buffer.from(env.HERM_OAUTH_REFRESH_KEY ?? '', 'base64');
  createBroker({ origin: env.HERM_OAUTH_ORIGIN, credentials, key }).listen(Number(env.PORT ?? 8764), '127.0.0.1');
}
