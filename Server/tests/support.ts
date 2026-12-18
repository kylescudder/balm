import { afterEach, beforeEach, mock } from 'bun:test'
import server from '../src/index'

export const TOKEN_URL = 'https://auth.atlassian.com/oauth/token'
export const RESOURCES_URL = 'https://api.atlassian.com/oauth/token/accessible-resources'
export const CLIENT_SECRET = 'test-client-secret-never-returned'

export type Upstream = { url: string; init?: RequestInit }

/**
 * Replaces only the outbound network to Atlassian. The routing, validation and
 * response shaping under test are the real BFF handlers, called through the
 * same `fetch` export the Bun server runs.
 */
export function useAtlassian() {
  const originalFetch = globalThis.fetch
  const originalEnv = { ...process.env }
  const calls: Upstream[] = []
  let routes = new Map<string, () => Response>()

  beforeEach(() => {
    process.env.ATLASSIAN_CLIENT_ID = 'test-client-id'
    process.env.ATLASSIAN_CLIENT_SECRET = CLIENT_SECRET
    calls.length = 0
    routes = new Map()
    globalThis.fetch = mock(async (input: string | URL | Request, init?: RequestInit) => {
      const url = String(input instanceof Request ? input.url : input)
      calls.push({ url, init })
      const route = routes.get(url)
      if (!route) throw new Error(`Unexpected outbound request to ${url}`)
      return route()
    }) as unknown as typeof fetch
  })

  afterEach(() => {
    globalThis.fetch = originalFetch
    for (const key of ['ATLASSIAN_CLIENT_ID', 'ATLASSIAN_CLIENT_SECRET']) {
      if (originalEnv[key] === undefined) delete process.env[key]
      else process.env[key] = originalEnv[key]
    }
  })

  return {
    calls,
    respond(url: string, body: unknown, status = 200) {
      routes.set(url, () => new Response(typeof body === 'string' ? body : JSON.stringify(body), { status }))
    },
    body(call: Upstream | undefined): Record<string, unknown> {
      return JSON.parse(String(call?.init?.body))
    }
  }
}

export function post(path: string, body: unknown): Promise<Response> {
  return server.fetch(
    new Request(`http://localhost${path}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: typeof body === 'string' ? body : JSON.stringify(body)
    })
  )
}

export async function fixture(name: string): Promise<Record<string, unknown>> {
  return Bun.file(new URL(`./fixtures/${name}`, import.meta.url)).json()
}
