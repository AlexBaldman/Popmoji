# Pack Factory — local image and GIF preview

## User workflow

1. Open the Popmoji menu bar icon, then choose **Import Image Pack…**.
2. Select 1–40 PNG, JPEG or GIF files you have permission to use, name the pack, and import.
3. Browse **My packs** or search from the For you / All emoji sections. Search by filename or pack name.
4. Favorite with Command-D, copy with Command-C, or select with Return. Images use the existing clipboard/paste adapter; app-specific paste acceptance must be checked manually.
5. Use **Manage Packs…** in the menu bar to rename, export, or move an entire pack to the system Trash. Rename retains all IDs. Export creates a portable `.popmojipack` directory in a selected destination; it never replaces an existing folder.
6. Use **Restore Packs…** to select one or more `.popmojipack` folders, or the outer folder of an unzipped collection. The importer revalidates each file, normalizes static images and preserves GIF bytes and publishes each pack atomically. Already-installed IDs are skipped without overwrite; corrupt packs are reported without rolling back other successful packs. The result dialog lists all restored, skipped and failed entries. Saved favorites and recents are retained when moving a pack to Trash so they reappear after restoration.
7. Right-click a local image in the picker and choose **Edit Reaction…**. Change the search name, display description, accessibility text, search aliases and tags. Enter one alias or tag per line; the pack name stays searchable. Save to return to the selected reaction in **My packs**, or cancel without changing anything.

Reaction editing is local-only and writes just the manifest atomically. It preserves the item ID, asset bytes, category, source, item order, saved favorites and recents. The name is limited to 120 characters, description and accessibility text to 300, and each custom list to 32 terms of up to 80 characters. Empty required fields and control characters are rejected, duplicate terms are consolidated case-insensitively, and a stale editor cannot overwrite a changed item. Aliases affect picker search only; inline shortcode insertion still applies only to Unicode.

The importer creates optimized, metadata-free PNG copies of static PNG/JPEG images (long edge at most 512 px). GIF files retain their original bytes, including frame timing, looping and any embedded metadata; the picker renders a static first-frame preview. Copy publishes the original GIF under the macOS GIF pasteboard type, without silently converting to a still image. Receiving apps decide whether to accept or animate this payload. It preserves originals and stores packs under ~/Library/Application Support/Popmoji/LocalPacks. It does not upload anything or contact Discord. Each pack and image gets a stable UUID-backed identity. These IDs keep saved favorites and recents working after a relaunch. A failed batch leaves no partially published pack; hidden staging folders are ignored at launch.

Preview limits: 40 packs per restore (discovery stops before writes when exceeded), 40 images per pack, 200 usable local images overall, at most 20 MB and 8192 px per source dimension. GIFs are limited to 512 px per dimension, 120 frames and a 32-megapixel decoded canvas budget per file. Other animated formats, arbitrary third-party manifests, direct archive/ZIP extraction, individual item reordering, automatic tagging, custom inline aliases and Discord account integration are deferred. No Nitro entitlement is provided.

## Mac acceptance

- From the animated GIF branch run: `swift test`
- Run scripts/build.sh using the repository README instructions; launch the built app.
- Import a transparent square PNG and a wide JPEG. Check aspect ratio, transparency and search by both filename and pack name.
- Import a two-frame GIF along with a PNG. Verify the GIF tile displays its first frame, favorites survive, and exported/restored GIF bytes are identical. Copy with Command-C and try manual paste in Discord, Messages, Slack and Notes; record accepted-as-animation, static-only, attachment or rejected separately. Do not claim cross-app animation before verifying.
- Import a second pack that has an image with the same filename; favorite both independently, copy both, and relaunch.
- Paste into Notes and Discord. Check manual clipboard fallback without Accessibility. Test secure fields separately.
- Select a corrupt image alongside a valid one. Confirm the import fails without adding a partial pack and that existing packs remain searchable.
- Cancel both the picker and the pack-name prompt. Confirm no pack is created.
- Rename a pack and confirm its images, saved favorites and search results reflect the new name.
- Export outside Application Support, attempt a duplicate export and restore while the original still exists (both should refuse overwrite).
- Move a test pack to Trash only after confirmation, then restore its exported folder. Check favorite identity, and verify a broken exported folder fails without affecting healthy packs.
- Favorite a local reaction, edit its details, and verify that search by a new alias finds it, the accessibility label is updated, and the favorite still appears. Verify the image remains unchanged. Cancel an edit and confirm no changes. Attempt an invalid edit, correct it, and save; export and restore the pack and verify its metadata survives.
- Unzip the starter library and select its outer folder. Verify all ten packs appear; repeat and confirm already-installed packs are skipped. Mix a damaged pack with a healthy one; confirm the report lists both and the healthy pack survives. Nested folders and symlinks must not be traversed.
- Complete docs/production-pack-acceptance.md and verify the macOS Actions workflow before merging.

## Codex handoff

The animated GIF branch is stacked on batch restore (PR #7), which is stacked on the pack item editor (PR #6), which is stacked on local Pack Factory (PR #4), which is stacked on keyboard creatures (PR #3) and custom-content foundation (PR #1). Validate from the tip of this branch, then merge in dependency order after each gate is satisfied. The planning PR is independent.

For the next iteration, add per-item ordering and a visual pack browser. Keep the storage contract and item identities independent of any particular service. After macOS validation, add opt-in animated preview (respect reduced motion) and an explicit still-image fallback for hosts that reject GIFs. Do not treat successful clipboard writes as host acceptance.
