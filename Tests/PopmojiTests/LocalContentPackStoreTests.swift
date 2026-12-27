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
}
