# Delivery roadmap — The Pack Update
Date: 2026-12-25. Proposed milestones, ordered by dependency. See VISION.md and ARCHITECTURE.md.

## M0 — Baseline and reconciliation (next)
- Inspect repository tree, branches, open/closed PRs and custom-content/pickleball work; reconcile existing code rather than rebuild.
- Run swift test and scripts/build.sh on macOS; smoke test current picker, autocomplete, clipboard, permissions, distribution.
- Benchmark search/open latency and document app compatibility. Record defects and decisions.
Exit: reproducible build/test evidence, known baseline, prioritized gaps and agreed pack implementation approach.

## M1 — Pack engine (first vertical slice)
- Define versioned manifest, stable IDs, bundled provider, local storage, safe import/export/install/uninstall and preference migration.
- Add one original pickleball image and a small text-art pack; expose both through existing search, favorites and aliases.
- Add typed preview and destination-aware copy/insertion with fallback.
Exit: install a pack offline, find its assets by alias, use text and image in verified destinations, restart with state intact, uninstall safely; existing Unicode regression tests pass.

## M2 — Pack experience and release
- Build a dedicated pack browser/library manager with previews, metadata, search, installed status and accessible keyboard navigation. Keep quick picker fast.
- Ship five curated collections: missing sports/pickleball, developer, kaomoji, pixel art and signature character. Document asset rights.
- Add user feedback and opt-in privacy-preserving measurement or manual research; publish release notes and test Homebrew upgrade.
Exit: users can discover, install and repeatedly use packs; release candidate passes compatibility and performance checks.

## M3 — Expression DNA and profiles
- Add semantic tags, equivalent concepts, style preference, explicit variants, smart favorites, reverse lookup and app profiles.
- Evaluate local semantic search only after lexical search quality is measured. Support multiword queries in floating picker; do not break inline shortcode grammar.
Exit: equivalent expressions can be discovered and selected reliably, with deterministic fallbacks.

## M4 — Emojination Studio
- Local import, crop, transparency, normalization, composition, export; then optional prompt/photo generation and consistent character reaction packs.
- Add animation preview/export only with compatible formats. Reuse asset factory manifests where practical.
Exit: create a personal pack from owned assets, install it, export and reimport it; generation costs and rights are understood.

## M5 — Commercial experiments
- Test one-time Pro, individual packs and optional generation credits; validate retention, willingness to pay, cost and support burden.
- Optional online catalog, sync, creator publishing and marketplace only after evidence. Add moderation, licensing, payments, refunds and security as needed.
- Expand iOS/browser/Windows only after macOS product-market signals; use platform adapters.
Exit: measured demand and sustainable economics before expanding scope.

## Operating rules
One shippable vertical slice at a time. Preserve offline core, privacy and user-owned packs. Do not rename bundle/repo/tap before clearance and migration plan. Competitive audit Rocket and Discord current features before claiming superiority. Track decisions in Git; mark proposals versus verified behavior. No implementation changes in this planning PR.
