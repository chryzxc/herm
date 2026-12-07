import test from 'node:test';
import assert from 'node:assert/strict';
import { Readable } from 'node:stream';
import { createBroker, providers } from './broker.mjs';

const origin = 'https://auth.example.test';
const fixture = () => {
  let now = 10_000;
  const exchanges = [];
  const server = createBroker({
    origin, key: Buffer.alloc(32, 7), clock: () => now,
    credentials: Object.fromEntries(Object.keys(providers).map((name) => [name, { id: name + '-app', secret: 'fixture' }])),
    fetcher: async (url, options) => {
      assert.equal(options.redirect, 'error');
      exchanges.push({ url, fields: typeof options.body === 'string' ? JSON.parse(options.body) : Object.fromEntries(options.body) });
      return Response.json({ access_token: 'access-fixture', refresh_token: 'refresh-fixture', expires_in: 3600 });
    },
  });
  async function request(path, { method = 'POST', ticket, body = {} } = {}) {
    const input = Readable.from(method === 'POST' ? [Buffer.from(JSON.stringify(body))] : []);
    input.method = method;
    input.url = path;
    input.headers = { 'content-type': 'application/json', ...(ticket ? { authorization: 'Bearer ' + ticket } : {}) };
    input.socket = { remoteAddress: '127.0.0.1' };
    const response = {};
    await server.listeners('request')[0](input, {
      writeHead(status, headers) { Object.assign(response, { status, headers }); },
      end(data) { response.text = data; },
    });
    if (response.headers['Content-Type'] === 'application/json') response.body = JSON.parse(response.text);
    assert.equal(response.headers['Cache-Control'], 'no-store');
    return response;
  }
  return { request, exchanges, advance: (ms) => { now += ms; } };
};

for (const [name, provider] of Object.entries(providers)) {
  test(name + ' uses its own consent endpoint and a one-time authenticated completion', async () => {
    const { request, exchanges } = fixture();
    const start = await request(`/v1/${name}/start`);
    const { authorization_url, ticket } = start.body;
    const authorization = new URL(authorization_url);
    const state = authorization.searchParams.get('state');
    const callback = `/v1/${name}/callback?state=${state}&code=fixture-code`;
    assert.equal(authorization.origin + authorization.pathname, provider.authorization);
    assert.equal(authorization.searchParams.get('redirect_uri'), origin + `/v1/${name}/callback`);
    assert.equal(authorization.searchParams.get('scope'), provider.scope ?? null);
    assert.equal(authorization.searchParams.has('code_challenge'), Boolean(provider.pkce));
    assert.notEqual(state, ticket);
    assert.equal((await request(`/v1/${name}/poll`, { ticket: state })).status, 401);
    assert.equal((await request(`/v1/${name}/poll`, { ticket })).status, 202);
    const finished = await request(callback, { method: 'GET' });
    assert.equal(finished.status, 200);
    assert.doesNotMatch(finished.text, /access-fixture|refresh-fixture|fixture-code/);
    assert.equal(exchanges[0].url, provider.token);
    assert.equal(exchanges[0].fields.code, 'fixture-code');
    assert.equal(Boolean(exchanges[0].fields.code_verifier), Boolean(provider.pkce));
    assert.equal((await request(callback, { method: 'GET' })).status, 400);
    const completed = await request(`/v1/${name}/poll`, { ticket });
    assert.equal(completed.body.access_token, 'access-fixture');
    assert.doesNotMatch(completed.text, /refresh-fixture/);
    assert.equal((await request(`/v1/${name}/poll`, { ticket })).status, 401);
  });
}

test('refresh tickets are encrypted, authenticated and provider-bound', async () => {
  const { request, exchanges } = fixture();
  const { body: start } = await request('/v1/jira/start');
  const state = new URL(start.authorization_url).searchParams.get('state');
  await request('/v1/jira/callback?state=' + state + '&code=fixture-code', { method: 'GET' });
  const { body: grant } = await request('/v1/jira/poll', { ticket: start.ticket });
  const { refresh_ticket } = grant;
  const tampered = refresh_ticket.slice(0, 22) + (refresh_ticket[22] === 'A' ? 'B' : 'A') + refresh_ticket.slice(23);
  assert.equal((await request('/v1/jira/refresh', { body: { refresh_ticket: tampered } })).status, 401);
  assert.equal((await request('/v1/asana/refresh', { body: { refresh_ticket } })).status, 401);
  assert.equal(exchanges.length, 1);
  const renewed = await request('/v1/jira/refresh', { body: { refresh_ticket } });
  assert.equal(renewed.status, 200);
  assert.equal(exchanges[1].fields.refresh_token, 'refresh-fixture');
});

test('expired, cross-provider and cancelled callbacks cannot exchange a code', async () => {
  const { request, exchanges, advance } = fixture();
  let { body: start } = await request('/v1/asana/start');
  let state = new URL(start.authorization_url).searchParams.get('state');
  const route = '?state=' + state + '&code=fixture-code';
  assert.equal((await request('/v1/gitlab/callback' + route, { method: 'GET' })).status, 400);
  assert.equal((await request('/v1/asana/cancel', { ticket: start.ticket })).status, 200);
  assert.equal((await request('/v1/asana/callback' + route, { method: 'GET' })).status, 400);
  ({ body: start } = await request('/v1/asana/start'));
  state = new URL(start.authorization_url).searchParams.get('state');
  advance(301_000);
  assert.equal((await request('/v1/asana/callback?state=' + state + '&code=fixture-code', { method: 'GET' })).status, 400);
  assert.equal(exchanges.length, 0);
});
