import { describe, expect, test } from 'bun:test'
import { CLIENT_SECRET, TOKEN_URL, fixture, post, useAtlassian } from './support'

const REFRESH = '/api/auth/native/refresh'

describe('native Atlassian token refresh', () => {
  const atlassian = useAtlassian()

  test('refreshes with the client secret and returns exactly the bundle the app decodes', async () => {
    atlassian.respond(TOKEN_URL, {
      access_token: 'fixture-access-2',
      refresh_token: 'fixture-refresh-2',
      expires_in: 3600,
      scope: 'read:issue:jira',
      token_type: 'Bearer'
    })

    const response = await post(REFRESH, { refresh_token: 'fixture-refresh' })

    expect(response.status).toBe(200)
    expect(response.headers.get('Cache-Control')).toBe('no-store')
    expect(await response.json()).toEqual(await fixture('refresh-response.json'))
    expect(atlassian.body(atlassian.calls[0])).toEqual({
      grant_type: 'refresh_token',
      client_id: 'test-client-id',
      client_secret: CLIENT_SECRET,
      refresh_token: 'fixture-refresh'
    })
  })

  test('fills in defaults when Atlassian omits optional fields', async () => {
    atlassian.respond(TOKEN_URL, { access_token: 'only-access' })

    const response = await post(REFRESH, { refresh_token: 'r' })

    expect(await response.json()).toEqual({
      access_token: 'only-access',
      refresh_token: null,
      expires_in: 3600,
      scope: null,
      token_type: 'Bearer'
    })
  })

  // The app treats 400, 401 and 403 from this endpoint as a dead session and
  // signs the user out, and anything else as transient. The status must
  // survive the trip through the BFF for that to work.
  test('passes a rejected refresh token through with its status', async () => {
    for (const status of [400, 401, 403]) {
      atlassian.respond(TOKEN_URL, { error: 'invalid_grant' }, status)

      const response = await post(REFRESH, { refresh_token: 'revoked' })

      expect(response.status).toBe(status)
      const text = await response.text()
      expect(text).toContain('invalid_grant')
      expect(text).not.toContain(CLIENT_SECRET)
    }
  })

  test('keeps an upstream outage distinct from a rejected token', async () => {
    atlassian.respond(TOKEN_URL, 'bad gateway', 503)

    const response = await post(REFRESH, { refresh_token: 'r' })

    expect(response.status).toBe(503)
  })

  test('rejects a request without a refresh token without calling Atlassian', async () => {
    expect((await post(REFRESH, {})).status).toBe(400)
    expect((await post(REFRESH, 'nope')).status).toBe(400)
    expect(atlassian.calls).toHaveLength(0)
  })
})
