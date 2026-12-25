# Architecture proposal and initial repository review
Date: 2026-12-25. Proposed design; not implemented.

## Verified baseline on main
- README.md documents inline shortcode, floating picker, aliases, favorites, Accessibility and offline operation, Homebrew installation.
- Package.swift: Swift 5.9, macOS 13+, executable and PopmojiTests target; no declared external dependencies.
- Sources/Popmoji/EmojiLibrary.swift: Emoji is a Codable string-based model; bundled emoji.json is loaded into immutable all/byName/categories. Search ranks exact names/glyphs, prefix, tags, token matches and subsequence. Preferences stores name-based favorites, recents and aliases in UserDefaults. ShortcodeTracker restricts aliases to ASCII and tracks only active shortcode.
- Sources/Popmoji/Picker.swift: AppKit picker uses EmojiTile drawing text in Apple Color Emoji; callbacks and results are Emoji-typed; fixed sidebar layout and forced aqua appearance. Pack browsing and image previews need explicit UI adaptation.
- Custom image support is not established on inspected main files. Prior custom-content work/PRs must be located and reconciled before implementation. No build or runtime tests performed in this review.

## Minimal evolution
Keep existing Unicode model and behavior behind a bundled provider adapter; introduce stable namespaced ExpressionID, Expression (concept, label, aliases, tags, category), Representation (kind, payload, fallback, dimensions, provenance), PackManifest (schema version, pack ID, version, author, license, entries). One concept can map to many representations; do not force all assets into a concept mapping. Use simple Codable JSON and local files first. Avoid unnecessary database/service dependencies.
Provider -> library/index -> search/rank -> picker -> representation resolver -> insertion adapter.
Migrate name-based favorites/recents/aliases safely with deterministic Unicode IDs and collision handling. Preserve old preferences and rollback. Make pack aliases namespaced or explicitly resolved; never silently shadow user aliases.
Use an Application Support pack directory; validate schema, size, paths, file types, image dimensions and license metadata. Reject traversal, symlinks, decompression bombs, executable content and invalid manifests; atomic install/update and safe uninstall. No remote executable code. Keep assets local after installation. Separate optional catalog/generation network access from core runtime.

## Destination compatibility
Unicode/kaomoji/symbols/snippets are text; custom images are not Unicode. Prefer explicit text insertion or image copy/paste where tested; support attachment/sticker integrations only when verified. Do not promise universal inline custom emoji. Keep clipboard and focus behavior predictable, offer copy-only fallback without Accessibility, avoid destructive shortcode deletion on failed insertion, respect excluded apps and secure fields. Test Messages, Slack, Discord, browsers, Notes, editors and terminal separately; record actual supported modes. GIF animation support is destination-dependent. No collection of surrounding typed text; context-based suggestions opt-in and local by default.

## Verification
Unit tests for migration, alias collision, deterministic ranking, manifest validation, install/uninstall, missing assets, fallback and malformed input. UI/manual macOS checks for keyboard navigation, VoiceOver, permissions, focus, clipboard, light/dark appearance, large libraries and insertion. Establish baseline latency and memory before setting performance budgets; target no noticeable regression. Keep existing build/install/release flow working.
