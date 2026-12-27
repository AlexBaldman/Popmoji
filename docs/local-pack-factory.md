# Pack Factory — local static image preview

## User workflow

1. Open the Popmoji menu bar icon, then choose **Import Image Pack…**.
2. Select 1–40 PNG or JPEG files you have permission to use, name the pack, and import.
3. Browse **My packs** or search from the For you / All emoji sections. Search by filename or pack name.
4. Favorite with Command-D, copy with Command-C, or select with Return. Images use the existing clipboard/paste adapter; app-specific paste acceptance must be checked manually.
5. Use **Manage Packs…** in the menu bar to rename, export, or move an entire pack to the system Trash. Rename retains all IDs. Export creates a portable `.popmojipack` directory in a selected destination; it never replaces an existing folder.
6. Use **Restore Pack Folder…** and select that directory to restore the same pack identity. The importer revalidates and normalizes each file, refuses duplicate pack IDs, and publishes the complete batch atomically. Saved favorites and recents are retained when moving a pack to Trash so they reappear after restoration.

The importer creates optimized, metadata-free PNG copies (long edge at most 512 px). It preserves originals and stores packs under ~/Library/Application Support/Popmoji/LocalPacks. It does not upload anything or contact Discord. Each pack and image gets a stable UUID-backed identity. These IDs keep saved favorites and recents working after a relaunch. A failed batch leaves no partially published pack; hidden staging folders are ignored at launch.

Preview limits: 40 images per pack, 200 usable local images overall, at most 20 MB and 8192 px per source dimension. Static PNG and JPEG only; animated formats, arbitrary third-party manifests, archive/ZIP sharing, individual item editing/reordering, automatic tagging, custom inline aliases and Discord account integration are deferred. No Nitro entitlement is provided.

## Mac acceptance

- From the local-pack-factory branch run: swift test
- Run scripts/build.sh using the repository README instructions; launch the built app.
- Import a transparent square PNG and a wide JPEG. Check aspect ratio, transparency and search by both filename and pack name.
- Import a second pack that has an image with the same filename; favorite both independently, copy both, and relaunch.
- Paste into Notes and Discord. Check manual clipboard fallback without Accessibility. Test secure fields separately.
- Select a corrupt image alongside a valid one. Confirm the import fails without adding a partial pack and that existing packs remain searchable.
- Cancel both the picker and the pack-name prompt. Confirm no pack is created.
- Rename a pack and confirm its images, saved favorites and search results reflect the new name.
- Export outside Application Support, attempt a duplicate export and restore while the original still exists (both should refuse overwrite).
- Move a test pack to Trash only after confirmation, then restore its exported folder. Check favorite identity, and verify a broken exported folder fails without affecting healthy packs.
- Complete docs/production-pack-acceptance.md and verify the macOS Actions workflow before merging.

## Codex handoff

The branch is stacked on feat/keyboard-creatures (PR #3), itself stacked on feat/custom-content-foundation (PR #1). Validate from the tip of this branch, then merge in dependency order after each gate is satisfied. The planning PR is independent.

For the next iteration, add per-item editing, ordering, aliases, and a visual pack browser. Keep the storage contract and item identities independent of any particular service. Animated GIF support requires preserving original animation bytes through a separate insertion strategy and testing host behavior; converting frames to a PNG is not animated support.
