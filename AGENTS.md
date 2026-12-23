# AGENTS.md

## Content-Security-Policy

The module works under a host policy that allows inline code by nonce only
(`script-src 'self' 'nonce-…'`); core's guide is `guides/content-security-policy.md`.
It renders no inline `<script>` / `<style>` and no inline event handler, and ships
no JavaScript of its own.

- No inline event handlers (`onclick=`, `onerror=` …): no nonce covers an
  attribute. Use a `phx-` binding or `Phoenix.LiveView.JS`.
- A new inline `<style>` / `<script>` carries the page's nonce. Call core's
  `PhoenixKitWeb.CSP.nonce/1` directly: it is there since core 3.10.0, below this
  module's floor (3.13.0), so no feature detection is needed. Never
  put a nonce into a cached body or an e-mail.
- When introducing the first JavaScript bundle, extend the guard to scan the
  files declared by `js_sources/0` and check any inline markup they create.
- `test/csp_inline_tags_test.exs` guards the above.
