# Production acceptance: special-content packs

This checklist applies to the Keyboard Creatures feature branch, stacked on the custom-content foundation. Keep the PR in draft until macOS CI and manual host checks pass.

## Automated gate

- Run `swift test` on macOS and package with the repository build workflow.
- Verify mixed Unicode and pack favorites/recents survive a fresh Preferences instance, keep order and skip unavailable pack IDs.
- Verify custom Unicode aliases do not accidentally match a pack item with the same display name.
- Verify exact text clipboard round-trip using an isolated pasteboard.

## Manual gate (macOS)

1. Open the picker via Control-Option-Space; select Text art and search for `ragequit`. Verify the full table-flip preview and arrow navigation.
2. Favorite the creature via Command-D, footer, and right-click; verify Favorites, Recent, and For you across app relaunch. Confirm existing Unicode favorites and skin tone remain intact.
3. Copy via Command-C, then paste into Notes. Compare the exact text: (╯°□°)╯︵ ┻━┻.
4. With Accessibility authorized, select the creature with Return in Notes and a messaging app. Confirm actual host acceptance, focus safety, and no unintended clipboard mutation during text insertion.
5. With Accessibility denied, select an item and verify clipboard fallback. Check password/secure fields do not receive synthetic insertion.
6. Repeat image copy and paste with the bundled image fixture; confirm no forced paste into secure fields, and inspect how each host renders the image.
7. Confirm mixed results are readable in the four-column layout, Unicode-only results remain eight columns, keyboard movement follows columns, and empty states are usable.

## Deliberately deferred

Pack import, external providers, animated media, pack-scoped inline aliases, and signing/notarization are separate release milestones. The app does not unlock Discord Nitro entitlements or claim host acceptance based solely on a clipboard write. The current usage counter records successful copy or dispatched insertion, not independently confirmed host delivery.
