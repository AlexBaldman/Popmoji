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
}
