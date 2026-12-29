# BFF response fixtures

These files are the exact JSON the BFF returns to the native app. Both sides test against them:

- `Server/tests/exchange.test.ts` and `refresh.test.ts` assert that the BFF produces them byte-for-byte from the stubbed Atlassian responses.
- `Balm/BalmCore/Tests/BalmAuthTests/AtlassianOAuthTests.swift` decodes them through the app's real exchange and refresh code.

Change a fixture only together with both the server and the app.
