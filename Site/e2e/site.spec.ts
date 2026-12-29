import { test, expect } from '@playwright/test'

test('visitors can read privacy and support information and return home', async ({
  page
}) => {
  await page.goto('/')
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible()
  await page.locator('a[href="/privacy"]:visible').first().click()
  await expect(page).toHaveURL(/\/privacy\/?$/)
  await expect(page.getByRole('heading', { level: 1 })).toContainText(
    /privacy/i
  )
  await expect(page.locator('main')).toContainText(/information|data/i)
  await page.locator('a[href="/support"]:visible').first().click()
  await expect(page).toHaveURL(/\/support\/?$/)
  await expect(page.getByRole('heading', { level: 1 })).toContainText(
    /support/i
  )
  await expect(
    page.locator('main a[href^="mailto:"], main a[href*="github.com"]').first()
  ).toBeVisible()
  await page.locator('a[href="/"]:visible').first().click()
  await expect(page).toHaveURL(/\/$/)
  await page.evaluate(() => document.fonts.ready)
  await page.evaluate(() =>
    Promise.all(
      document
        .getAnimations()
        .filter((a) => a.effect?.getComputedTiming().iterations !== Infinity)
        .map((a) => a.finished)
    )
  )
  expect(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth
    )
  ).toBe(true)
})

test('an unknown page returns a real not-found response', async ({ page }) => {
  const response = await page.goto('/e2e-page-that-does-not-exist')
  expect(response?.status()).toBe(404)
  await expect(page.locator('body')).toContainText(/404|not found/i)
})

test('the hero blob runs off the edge without widening the page', async ({
  page
}) => {
  for (const width of [1440, 1280, 1140, 1024, 800, 390, 320]) {
    await page.setViewportSize({ width, height: 900 })
    await page.goto('/')
    const layout = await page.evaluate(() => {
      const stage = document.querySelector('.app-stage')!
      const window = document
        .querySelector('.app-window')!
        .getBoundingClientRect()
      const outside = (rect: DOMRect, right: number) =>
        rect.width > 0 && (rect.right > right + 0.5 || rect.left < -0.5)
      return {
        pageWidth: document.documentElement.scrollWidth,
        blob: getComputedStyle(stage, '::before').backgroundImage,
        pastViewport: [...document.querySelectorAll('body *')].filter((el) =>
          outside(el.getBoundingClientRect(), innerWidth)
        ).length,
        pastWindow: [...document.querySelectorAll('.app-window *')].filter(
          (el) => el.getBoundingClientRect().right > window.right + 0.5
        ).length
      }
    })
    expect(layout.pageWidth, `page width at ${width}px`).toBe(width)
    expect(layout.blob, `blob at ${width}px`).toContain('radial-gradient')
    expect(layout.pastViewport, `elements past the edge at ${width}px`).toBe(0)
    expect(layout.pastWindow, `mockup spill at ${width}px`).toBe(0)
  }
})
