# Changelog

## 0.4.1 — 2026-12-24

- The Mac app shows its logo instead of a blank icon, and is named PadSteps everywhere.

## 0.4.0 — 2026-12-23

A rewrite to make both apps simple.

- One screen in each app: today's steps, and your walks with a tick or a clock.
- Walks no longer get stuck in review. Any Google workout counts as covered time,
  whatever type Fitbit gave it.
- The Mac sends steps to the iPhone through your private iCloud. Xcode, a paired
  phone and signing keys are no longer needed for syncing.
- Only the Mac signs in to Google.
- Removed: manual reviews, corrections, evidence exports, background phone checks
  and the full-count step mode.

## 0.3.0 — public source preview

- Publish a clean, configurable Mac recorder and iPhone steps companion.
- Keep the Google walking workout and Fitbit HR route separate from Apple Health
  step-count writes.
- Preserve per-walk upload/import journals and conservative duplicate decisions.
- Replace installation-specific settings and test identities with local templates
  and synthetic fixtures.
- Add setup, architecture, protocol and privacy docs; public-tree and secret
  checks; and PadSteps identity assets.

This is a source milestone, not an App Store or signed binary release. A fresh
automatic walk import, real background wake, and Bevel daily aggregation remain
integration checks for the next physical walk.
