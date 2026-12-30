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

    private func gif(at url: URL, width: Int = 32, frames: Int = 2) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: 32,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "com.compuserve.gif" as CFString, frames, nil))
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for index in 0..<frames {
            context.setFillColor(red: index.isMultiple(of: 2) ? 1 : 0, green: 0.2, blue: 0.5, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: 32))
            let pixels = try XCTUnwrap(context.makeImage())
            CGImageDestinationAddImage(dest, pixels,
                [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    func testGIFImportExportRestoreAndClipboardPreserveBytes() throws {
        try withStore { store, sandbox in
            let input = sandbox.appendingPathComponent("bounce.gif")
            let still = sandbox.appendingPathComponent("still.png")
            try gif(at: input)
            try image(at: still)
            let original = try Data(contentsOf: input)
            let pack = try store.importImages([input, still], name: "Motion")
            let item = try XCTUnwrap(pack.items.first)
            XCTAssertEqual(item.kind, .gif)
            XCTAssertTrue(try XCTUnwrap(item.assetPath).hasSuffix(".gif"))
            XCTAssertEqual(pack.items.last?.kind, .customEmoji)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.url(for: item))), original)
            let exported = try store.exportPack(pack.id, to: sandbox)
            let restoredStore = LocalContentPackStore(root: sandbox.appendingPathComponent("restored"))
            XCTAssertEqual(try restoredStore.restorePack(from: exported), pack)
            let asset = try XCTUnwrap(restoredStore.url(for: item))
            XCTAssertEqual(try Data(contentsOf: asset), original)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(asset as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetCount(source), 2)
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            let adapter = MacOSImageInsertionAdapter(resolver: restoredStore)
            try adapter.copy(item, writeGIF: { data in
                MacOSImageInsertionAdapter.writeGIF(data, to: pasteboard)
            }, writeImage: { _ in XCTFail("GIF must not be flattened"); return false })
            XCTAssertEqual(pasteboard.data(forType: MacOSImageInsertionAdapter.gifPasteboardType), original)
            XCTAssertThrowsError(try adapter.copy(item, writeGIF: { _ in false }))
        }
    }

    func testOversizeGIFRejectsWholeBatch() throws {
        try withStore { store, sandbox in
            let good = sandbox.appendingPathComponent("good.png")
            let oversized = sandbox.appendingPathComponent("oversized.gif")
            try image(at: good)
            try gif(at: oversized, width: LocalContentPackStore.maxGIFDimension + 1)
            XCTAssertThrowsError(try store.importImages([good, oversized], name: "Too big"))
            XCTAssertEqual(try store.loadItems(), [])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.root.path), [])
        }
    }

    func testGIFFrameLimitAndMismatchedRestoreAreRejected() throws {
        try withStore { store, sandbox in
            let long = sandbox.appendingPathComponent("long.gif")
            try gif(at: long, frames: LocalContentPackStore.maxGIFFrames + 1)
            XCTAssertThrowsError(try store.importImages([long], name: "Too long"))
            let good = sandbox.appendingPathComponent("good.gif")
            try gif(at: good)
            let pack = try store.importImages([good], name: "Good")
            let exported = try store.exportPack(pack.id, to: sandbox)
            let path = try XCTUnwrap(pack.items.first?.assetPath)
            try FileManager.default.removeItem(at: exported.appendingPathComponent(path))
            try image(at: exported.appendingPathComponent(path))
            let restored = LocalContentPackStore(root: sandbox.appendingPathComponent("restored"))
            XCTAssertThrowsError(try restored.restorePack(from: exported))
            XCTAssertEqual(try restored.loadItems(), [])
        }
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

    func testEditReactionPreservesIdentitySearchAssetAndExport() throws {
        try withStore { store, sandbox in
            let input = sandbox.appendingPathComponent("old reaction.png")
            try image(at: input)
            let pack = try store.importImages([input, input], name: "Court reactions")
            let original = try XCTUnwrap(pack.items.first)
            let asset = try XCTUnwrap(store.url(for: original))
            let originalBytes = try Data(contentsOf: asset)
            let metadata = LocalPackItemMetadata(name: "  massive_win  ", description: "Victory reaction",
                aliases: ["victory", " VICTORY ", "game point"], tags: ["sports", "SPORTS", "court reactions"],
                altText: "A cheering player")
            let edited = try store.updateItem(original, metadata: metadata)

            XCTAssertEqual(edited.id, original.id)
            XCTAssertEqual(edited.preferenceKey, original.preferenceKey)
            XCTAssertEqual(edited.assetPath, original.assetPath)
            XCTAssertEqual(edited.source, original.source)
            XCTAssertEqual(edited.kind, original.kind)
            XCTAssertEqual(edited.category, original.category)
            XCTAssertEqual(edited.name, "massive_win")
            XCTAssertEqual(edited.description, "Victory reaction")
            XCTAssertEqual(edited.aliases, ["victory", "game point"])
            XCTAssertEqual(edited.tags, ["sports", "Court reactions"])
            XCTAssertEqual(edited.altText, "A cheering player")
            XCTAssertEqual(try Data(contentsOf: asset), originalBytes)

            let reopened = LocalContentPackStore(root: store.root)
            XCTAssertEqual(try reopened.loadItems(), [edited, pack.items[1]])
            XCTAssertEqual(ContentSearch.search("game point", in: try reopened.loadItems()), [edited])
            XCTAssertEqual(ContentSearch.search("sports", in: try reopened.loadItems()), [edited])
            XCTAssertEqual(try reopened.listPacks().first?.items.map(\.id), pack.items.map(\.id))
            let backup = try reopened.exportPack(pack.id, to: sandbox)
            let restoredStore = LocalContentPackStore(root: sandbox.appendingPathComponent("restored"))
            let restored = try restoredStore.restorePack(from: backup)
            XCTAssertEqual(restored.items, [edited, pack.items[1]])
        }
    }

    func testInvalidAndStaleItemEditsLeaveManifestUnchanged() throws {
        try withStore { store, sandbox in
            let input = sandbox.appendingPathComponent("reaction.png")
            try image(at: input)
            let pack = try store.importImages([input], name: "Reactions")
            let item = try XCTUnwrap(pack.items.first)
            let manifestURL = store.root.appendingPathComponent(pack.id).appendingPathComponent("manifest.json")
            let before = try Data(contentsOf: manifestURL)
            let invalid = [
                LocalPackItemMetadata(name: " ", description: "Good", aliases: [], tags: [], altText: "Good"),
                LocalPackItemMetadata(name: "Good", description: String(repeating: "x", count: 301), aliases: [], tags: [], altText: "Good"),
                LocalPackItemMetadata(name: "Good", description: "Good", aliases: Array(repeating: "alias", count: 33), tags: [], altText: "Good"),
                LocalPackItemMetadata(name: "Good", description: "Good", aliases: [String(repeating: "x", count: 81)], tags: [], altText: "Good"),
                LocalPackItemMetadata(name: "Good", description: "Good", aliases: [], tags: ["bad\nvalue"], altText: "Good"),
                LocalPackItemMetadata(name: "Good", description: "Good", aliases: [], tags: [], altText: "\u{0000}bad")
            ]
            for metadata in invalid {
                XCTAssertThrowsError(try store.updateItem(item, metadata: metadata))
                XCTAssertEqual(try Data(contentsOf: manifestURL), before)
            }

            let valid = LocalPackItemMetadata(name: "New reaction", description: "New description",
                aliases: [], tags: [], altText: "New description")
            let edited = try store.updateItem(item, metadata: valid)
            XCTAssertEqual(edited.tags, ["Reactions"])
            let after = try Data(contentsOf: manifestURL)
            XCTAssertThrowsError(try store.updateItem(item, metadata: valid)) // stale snapshot
            XCTAssertEqual(try Data(contentsOf: manifestURL), after)
            XCTAssertEqual(try store.loadItems(), [edited])
        }
    }
    func testRestoreCollectionSkipsDuplicatesAndReportsBrokenPacks() throws {
        try withStore { store, sandbox in
            let source = sandbox.appendingPathComponent("reaction.png")
            try image(at: source, width: 32, height: 32)
            let author = LocalContentPackStore(root: sandbox.appendingPathComponent("author"))
            let first = try author.importImages([source], name: "First")
            let second = try author.importImages([source], name: "Second")
            let collection = sandbox.appendingPathComponent("collection", isDirectory: true)
            try FileManager.default.createDirectory(at: collection, withIntermediateDirectories: false)
            let firstFolder = try author.exportPack(first.id, to: collection)
            _ = try author.exportPack(second.id, to: collection)
            let broken = collection.appendingPathComponent("broken.popmojipack")
            try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: false)
            try Data("broken".utf8).write(to: broken.appendingPathComponent("manifest.json"))
            // An unrelated file or nested collection is not treated as a pack.
            try Data("index".utf8).write(to: collection.appendingPathComponent("README.txt"))
            let nested = collection.appendingPathComponent("nested")
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
            _ = try author.exportPack(first.id, to: nested)
            _ = try store.restorePack(from: firstFolder)

            let report = try store.restoreCollection(from: [collection, firstFolder])
            XCTAssertEqual(report.restored, [second])
            XCTAssertEqual(report.restoredImageCount, 1)
            XCTAssertEqual(report.skipped, [firstFolder.lastPathComponent])
            XCTAssertEqual(report.failures.map(\.folder), ["broken.popmojipack"])
            XCTAssertEqual(Set(try store.loadItems().map(\.id)), Set((first.items + second.items).map(\.id)))
        }
    }

    func testRestoreCollectionRejectsOversizedDiscoveryBeforePublishing() throws {
        try withStore { store, sandbox in
            let source = sandbox.appendingPathComponent("reaction.png")
            try image(at: source, width: 32, height: 32)
            let author = LocalContentPackStore(root: sandbox.appendingPathComponent("author"))
            let first = try author.importImages([source], name: "First")
            let collection = sandbox.appendingPathComponent("collection")
            try FileManager.default.createDirectory(at: collection, withIntermediateDirectories: false)
            _ = try author.exportPack(first.id, to: collection)
            for index in 0..<LocalContentPackStore.maxPacksPerRestore {
                try FileManager.default.createDirectory(at: collection.appendingPathComponent("\(index).popmojipack"),
                    withIntermediateDirectories: false)
            }
            XCTAssertThrowsError(try store.restoreCollection(from: [collection]))
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.root.path))
            XCTAssertThrowsError(try store.restoreCollection(from: []))
        }
    }

    func testRestoreCollectionReportsEmptyAndSymlinkFolders() throws {
        try withStore { store, sandbox in
            let empty = sandbox.appendingPathComponent("empty")
            try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
            let linked = sandbox.appendingPathComponent("linked.popmojipack")
            try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: empty)
            let report = try store.restoreCollection(from: [empty, linked])
            XCTAssertTrue(report.restored.isEmpty)
            XCTAssertTrue(report.skipped.isEmpty)
            XCTAssertEqual(report.failures.map(\.folder), ["empty", "linked.popmojipack"])
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.root.path))
        }
    }
}
