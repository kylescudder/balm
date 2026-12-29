import { describe, expect, test } from 'bun:test'
import { CLIENT_SECRET, RESOURCES_URL, TOKEN_URL, fixture, post, useAtlassian } from './support'

const EXCHANGE = '/api/auth/native/exchange'
const request = { code: 'code', code_verifier: 'verifier', redirect_uri: 'balm://auth/callback' }

const fixtureResources = [
  {
    id: 'fixture-cloud',
    name: 'Fixture Site',
    url: 'https://fixture.atlassian.net',
    scopes: ['read:issue:jira', 'read:user:jira']
  },
  { id: 'second-cloud', name: 'Second Site', url: 'https://second.atlassian.net', scopes: ['read:issue:jira'] }
]

describe('native Atlassian token exchange', () => {
  const atlassian = useAtlassian()

  function upstreamSucceeds() {
    atlassian.respond(TOKEN_URL, {
      access_token: 'fixture-access',
      refresh_token: 'fixture-refresh',
      expires_in: 3600,
      scope: 'read:issue:jira read:user:jira',
      token_type: 'Bearer'
    })
    atlassian.respond(RESOURCES_URL, fixtureResources)
  }

  test('sends the Atlassian audience and PKCE verifier when exchanging an authorization code', async () => {
    atlassian.respond(TOKEN_URL, { error: 'invalid_grant', error_description: 'authorization code has mismatched aud' }, 400)

    await post(EXCHANGE, request)

    expect(atlassian.body(atlassian.calls[0])).toEqual({
      grant_type: 'authorization_code',
      client_id: 'test-client-id',
      client_secret: CLIENT_SECRET,
      code: 'code',
      code_verifier: 'verifier',
      redirect_uri: 'balm://auth/callback',
      audience: 'api.atlassian.com'
    })
  })

  test('returns exactly the bundle the app decodes, with the first site as the session site', async () => {
    upstreamSucceeds()

    const response = await post(EXCHANGE, request)

    expect(response.status).toBe(200)
    expect(response.headers.get('Cache-Control')).toBe('no-store')
    expect(await response.json()).toEqual(await fixture('exchange-response.json'))
    expect(atlassian.calls[1]?.url).toBe(RESOURCES_URL)
    expect(new Headers(atlassian.calls[1]?.init?.headers).get('Authorization')).toBe('Bearer fixture-access')
  })

  test('never returns the client secret, even in an upstream error', async () => {
    atlassian.respond(TOKEN_URL, { error: 'invalid_client' }, 401)
    const failed = await post(EXCHANGE, request)
    upstreamSucceeds()
    const succeeded = await post(EXCHANGE, request)

    for (const response of [failed, succeeded]) {
      expect(await response.text()).not.toContain(CLIENT_SECRET)
    }
  })

  test('passes a rejected code through with Atlassian status and reason', async () => {
    atlassian.respond(TOKEN_URL, { error: 'invalid_grant' }, 403)

    const response = await post(EXCHANGE, request)

    expect(response.status).toBe(403)
    const body = (await response.json()) as { error: string; details: string }
    expect(body.error).toBe('Token exchange failed')
    expect(body.details).toContain('invalid_grant')
    expect(atlassian.calls).toHaveLength(1)
  })

  test('reports a failed site lookup with its status', async () => {
    atlassian.respond(TOKEN_URL, { access_token: 'a' })
    atlassian.respond(RESOURCES_URL, 'upstream unavailable', 502)

    const response = await post(EXCHANGE, request)

    expect(response.status).toBe(502)
    expect(((await response.json()) as { error: string }).error).toBe('Failed to fetch accessible resources')
  })

  test('refuses an account with no Jira site', async () => {
    atlassian.respond(TOKEN_URL, { access_token: 'a' })
    atlassian.respond(RESOURCES_URL, [])

    const response = await post(EXCHANGE, request)

    expect(response.status).toBe(400)
    expect(await response.json()).toEqual({ error: 'No accessible Jira resources for this account' })
  })

  test('rejects a request missing the code, verifier or redirect without calling Atlassian', async () => {
    for (const missing of ['code', 'code_verifier', 'redirect_uri'] as const) {
      const partial: Record<string, string> = { ...request }
      delete partial[missing]

      const response = await post(EXCHANGE, partial)

      expect(response.status).toBe(400)
    }
    const malformed = await post(EXCHANGE, '{not json')
    expect(malformed.status).toBe(400)
    expect(await malformed.json()).toEqual({ error: 'Invalid JSON body' })
    expect(atlassian.calls).toHaveLength(0)
  })

  test('refuses to exchange when the server has no client secret', async () => {
    delete process.env.ATLASSIAN_CLIENT_SECRET

    const response = await post(EXCHANGE, request)

    expect(response.status).toBe(500)
    expect(atlassian.calls).toHaveLength(0)
  })
})
