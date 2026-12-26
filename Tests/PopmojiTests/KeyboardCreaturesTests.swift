import AppKit
import XCTest
@testable import Popmoji

final class KeyboardCreaturesTests: XCTestCase {
    func testBundledPackContainsUniqueTextItems() throws {
        let items = try BundledContentPackProvider(manifestName: "keyboard-creatures").loadItems()
        XCTAssertEqual(items.count, 8)
        XCTAssertEqual(Set(items.map(\.id)).count, items.count)
        XCTAssertTrue(items.allSatisfy { $0.kind == .kaomoji && $0.assetPath == nil && !($0.textValue ?? "").isEmpty })
    }

    func testAliasFindsExactTableFlipPayload() throws {
        let items = try BundledContentPackProvider(manifestName: "keyboard-creatures").loadItems()
        XCTAssertEqual(ContentSearch.search("ragequit", in: items).first?.textValue, "(╯°□°)╯︵ ┻━┻")
    }

    func testMixedCatalogPreservesUnicodeAndImageContent() {
        let catalog = ContentCatalog(library: EmojiLibrary(), optionalProviders: [
            BundledContentPackProvider(manifestName: "pickleball"),
            BundledContentPackProvider(manifestName: "keyboard-creatures")
        ])
        XCTAssertEqual(catalog.search("ragequit").first?.kind, .kaomoji)
        XCTAssertTrue(catalog.search("pickleball").contains { $0.id == "pickleball:ball" })
        XCTAssertTrue(catalog.search("wave").contains { $0.id == "unicode:wave" })
    }
    func testMixedFavoritesAndRecentsSurviveReload() throws {
        let suite = "PopmojiTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = EmojiLibrary()
        let emoji = try XCTUnwrap(library.byName["wave"])
        let catalog = ContentCatalog(library: library, optionalProviders: [
            BundledContentPackProvider(manifestName: "keyboard-creatures")
        ])
        let creature = try XCTUnwrap(catalog.search("ragequit").first)
        let preferences = Preferences(defaults: defaults)
        preferences.favorites = ["heart"]
        preferences.toggleFavorite(creature)
        preferences.toggleFavorite(emoji)
        preferences.record(creature)
        preferences.record(emoji)
        preferences.record(creature)

        let reloaded = Preferences(defaults: defaults)
        XCTAssertEqual(reloaded.favorites, ["heart", creature.id, "wave"])
        XCTAssertEqual(reloaded.recents, [creature.id, "wave"])
        XCTAssertEqual(catalog.items(forPreferenceKeys: reloaded.recents), [creature, emoji.contentItem])
        XCTAssertEqual(catalog.items(forPreferenceKeys: ["missing:pack", "wave"]), [emoji.contentItem])
        XCTAssertEqual(reloaded.insertions, 3)
        reloaded.toggleFavorite(creature)
        XCTAssertEqual(reloaded.favorites, ["heart", "wave"])
    }

    func testUnicodeAliasDoesNotLeakIntoPackWithSameName() throws {
        let library = EmojiLibrary()
        let original = try XCTUnwrap(library.byName["wave"]).contentItem
        let pack = ContentItem(id: "test:wave", kind: .kaomoji, name: "wave",
            description: "Text greeting", category: "Test", aliases: [], tags: [],
            textValue: "(^-^)/", assetPath: nil, altText: "Text greeting", source: "test")
        XCTAssertEqual(ContentSearch.search("myshortcut", in: [pack, original], aliases: ["myshortcut": "wave"]), [original])
        XCTAssertNotEqual(original.preferenceKey, pack.preferenceKey)
    }

    func testCopyPreservesExactTextOnIsolatedPasteboard() throws {
        let item = try XCTUnwrap(BundledContentPackProvider(manifestName: "keyboard-creatures").loadItems().first { $0.aliases.contains("ragequit") })
        let payload = try XCTUnwrap(item.textValue)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(Inserter.copy(payload, to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), payload)
    }
}
