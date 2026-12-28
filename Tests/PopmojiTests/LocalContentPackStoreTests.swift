import AppKit
import CoreGraphics
import ImageIO
import XCTest
@testable import Popmoji

final class LocalContentPackStoreTests: XCTestCase {
    private func withStore(_ body: (LocalContentPackStore, URL) throws -> Void) throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }
        try body(LocalContentPackStore(root: sandbox.appendingPathComponent("packs")), sandbox)
    }

    private func image(at url: URL, width: Int = 1024, height: Int = 256) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0.2, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        let pixels = try XCTUnwrap(context.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, pixels, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    func testImportResizesAndPreservesIdentityAcrossReload() throws {
        try withStore { store, sandbox in
            let input = sandbox.appendingPathComponent("party duck.png")
            try image(at: input)
            let original = try Data(contentsOf: input)
            let manifest = try store.importImages([input], name: "Inside jokes")
            let item = try XCTUnwrap(manifest.items.first)
            let reloaded = LocalContentPackStore(root: store.root)
            XCTAssertEqual(try reloaded.loadItems(), [item])
            XCTAssertEqual(try Data(contentsOf: input), original)
            XCTAssertEqual(ContentSearch.search("inside jokes", in: [item]), [item])
            XCTAssertEqual(ContentSearch.search("party duck", in: [item]), [item])
            let asset = try XCTUnwrap(CompositeContentAssetResolver(local: reloaded).url(for: item))
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(asset as CFURL, nil))
            let pixels = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(pixels.width, 512)
            XCTAssertEqual(pixels.height, 128)
            XCTAssertNoThrow(try MacOSImageInsertionAdapter(resolver: reloaded).copy(item, writeImage: { $0.isValid }))
        }
    }

    func testInvalidInputRollsBackEntireImport() throws {
        try withStore { store, sandbox in
            let good = sandbox.appendingPathComponent("valid.png")
            let bad = sandbox.appendingPathComponent("invalid.png")
            try image(at: good)
            try Data("not an image".utf8).write(to: bad)
            XCTAssertThrowsError(try store.importImages([good, bad], name: "Broken"))
            XCTAssertEqual(try store.loadItems(), [])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.root.path), [])
        }
    }

    func testInvalidNameAndExcessiveBatchAreRejectedBeforeWriting() throws {
        try withStore { store, sandbox in
            let input = sandbox.appendingPathComponent("unused.png")
            XCTAssertThrowsError(try store.importImages([input], name: " "))
            XCTAssertThrowsError(try store.importImages(Array(repeating: input, count: 41), name: "Too many"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.root.path))
        }
    }

    func testResolverRejectsTraversalAndSymlinkAssets() throws {
        try withStore { store, sandbox in
            let input = sandbox.appendingPathComponent("image.png")
            try image(at: input)
            let pack = try store.importImages([input], name: "Test")
            let item = try XCTUnwrap(pack.items.first)
            let invalid = ContentItem(id: item.id, kind: item.kind, name: item.name,
                description: item.description, category: item.category, aliases: [], tags: [],
                textValue: nil, assetPath: "../image.png", altText: item.altText, source: item.source)
            XCTAssertNil(store.url(for: invalid))
            let asset = try XCTUnwrap(store.url(for: item))
            try FileManager.default.removeItem(at: asset)
            try FileManager.default.createSymbolicLink(at: asset, withDestinationURL: input)
            XCTAssertNil(store.url(for: item))
            XCTAssertEqual(try store.loadItems(), [])
        }
    }

    func testCorruptManifestDoesNotHideHealthyPack() throws {
        try withStore { store, sandbox in
            let input = sandbox.appendingPathComponent("valid.png")
            try image(at: input)
            let healthy = try store.importImages([input], name: "Healthy")
            let broken = try store.importImages([input], name: "Broken")
            let manifest = store.root.appendingPathComponent(broken.id).appendingPathComponent("manifest.json")
            try Data("broken".utf8).write(to: manifest)
            XCTAssertEqual(try store.loadItems(), healthy.items)
        }
    }
    func testRenamePreservesIDsAndAssetBytes() throws {
        try withStore { store, sandbox in
            let input = sandbox.appendingPathComponent("duck.png")
            try image(at: input)
            let before = try store.importImages([input], name: "Old name")
            let first = try XCTUnwrap(before.items.first)
            let asset = try XCTUnwrap(store.url(for: first))
            let bytes = try Data(contentsOf: asset)
            let after = try store.renamePack(before.id, to: " New name ")
            XCTAssertEqual(after.id, before.id)
            XCTAssertEqual(after.items.map(\.id), before.items.map(\.id))
            XCTAssertEqual(after.items.first?.preferenceKey, first.preferenceKey)
            XCTAssertEqual(try Data(contentsOf: asset), bytes)
            XCTAssertEqual(try store.listPacks(), [after])
            XCTAssertEqual(ContentSearch.search("new name", in: try store.loadItems()), after.items)
            XCTAssertTrue(ContentSearch.search("old name", in: try store.loadItems()).isEmpty)
            XCTAssertThrowsError(try store.renamePack(before.id, to: " "))
            XCTAssertEqual(try store.listPacks(), [after])
        }
    }

    func testPortableExportAndRestorePreserveIdentityAndRejectDuplicates() throws {
        try withStore { store, sandbox in
            let input = sandbox.appendingPathComponent("duck.png")
            try image(at: input)
            let original = try store.importImages([input], name: "My reactions")
            let backup = try store.exportPack(original.id, to: sandbox)
            XCTAssertThrowsError(try store.exportPack(original.id, to: sandbox))
            XCTAssertThrowsError(try store.restorePack(from: backup))
            let otherStore = LocalContentPackStore(root: sandbox.appendingPathComponent("restored"))
            let restored = try otherStore.restorePack(from: backup)
            XCTAssertEqual(restored, original)
            XCTAssertEqual(try otherStore.loadItems(), original.items)
            XCTAssertThrowsError(try otherStore.restorePack(from: backup))
            XCTAssertEqual(try otherStore.loadItems(), original.items)
        }
    }

    func testBrokenBackupRollsBackRestore() throws {
        try withStore { store, sandbox in
            let input = sandbox.appendingPathComponent("duck.png")
            try image(at: input)
            let pack = try store.importImages([input, input], name: "Backup")
            let backup = try store.exportPack(pack.id, to: sandbox)
            let missing = try XCTUnwrap(pack.items.last?.assetPath)
            try FileManager.default.removeItem(at: backup.appendingPathComponent(missing))
            let other = LocalContentPackStore(root: sandbox.appendingPathComponent("restored"))
            XCTAssertThrowsError(try other.restorePack(from: backup))
            XCTAssertEqual(try other.loadItems(), [])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: other.root.path), [])
        }
    }

    func testTrashTargetsOnlyValidatedPackAndCanBeRestored() throws {
        try withStore { store, sandbox in
            let input = sandbox.appendingPathComponent("duck.png")
            try image(at: input)
            let first = try store.importImages([input], name: "First")
            let second = try store.importImages([input], name: "Second")
            let backup = try store.exportPack(first.id, to: sandbox)
            let fakeTrash = sandbox.appendingPathComponent("trash")
            XCTAssertThrowsError(try store.trashPack("../outside") { _ in XCTFail("Unexpected deletion") })
            try store.trashPack(first.id) { folder in
                XCTAssertEqual(folder, store.root.appendingPathComponent(first.id, isDirectory: true))
                try FileManager.default.moveItem(at: folder, to: fakeTrash)
            }
            XCTAssertEqual(try store.loadItems(), second.items)
            XCTAssertEqual(try store.restorePack(from: backup), first)
            XCTAssertEqual(Set(try store.loadItems().map(\.id)), Set((first.items + second.items).map(\.id)))
        }
    }
    /// Exercise the exact shape of the generated project packs: external manifest and square alpha PNG.
    func testRestoreExternalTransparentAtlasPack() throws {
        try withStore { store, sandbox in
            let folder = sandbox.appendingPathComponent("external.popmojipack", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let packID = "local-" + UUID().uuidString.lowercased()
            let token = UUID().uuidString.lowercased()
            let assetName = token + ".png"
            let context = try XCTUnwrap(CGContext(data: nil, width: 384, height: 384,
                bitsPerComponent: 8, bytesPerRow: 384 * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.clear(CGRect(x: 0, y: 0, width: 384, height: 384))
            context.setFillColor(red: 1, green: 0.2, blue: 0.5, alpha: 1)
            context.fill(CGRect(x: 96, y: 96, width: 192, height: 192))
            let pixels = try XCTUnwrap(context.makeImage())
            let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(
                folder.appendingPathComponent(assetName) as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(dest, pixels, nil)
            XCTAssertTrue(CGImageDestinationFinalize(dest))

            let item = ContentItem(id: packID + ":" + token, kind: .customEmoji, name: "atlas_test",
                description: "Atlas test reaction", category: "Atlas test", aliases: ["atlas_reaction"],
                tags: ["Atlas test"], textValue: nil, assetPath: assetName, altText: "Atlas test reaction", source: packID)
            let manifest = ContentPackManifest(id: packID, name: "Atlas test", version: 1, items: [item])
            try JSONEncoder().encode(manifest).write(to: folder.appendingPathComponent("manifest.json"))

            XCTAssertEqual(try store.restorePack(from: folder), manifest)
            XCTAssertEqual(try store.loadItems(), [item])
            XCTAssertEqual(ContentSearch.search("atlas_reaction", in: try store.loadItems()), [item])
            let restoredURL = try XCTUnwrap(store.url(for: item))
            let representation = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: restoredURL)))
            XCTAssertEqual(representation.pixelsWide, 384)
            XCTAssertEqual(representation.pixelsHigh, 384)
            let corner = try XCTUnwrap(representation.colorAt(x: 0, y: 0))
            let center = try XCTUnwrap(representation.colorAt(x: 192, y: 192))
            XCTAssertEqual(corner.alphaComponent, 0, accuracy: 0.01)
            XCTAssertEqual(center.alphaComponent, 1, accuracy: 0.01)
        }
    }
}
