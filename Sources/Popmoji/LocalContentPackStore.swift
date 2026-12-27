import Foundation
import ImageIO
import CoreGraphics

enum LocalPackError: LocalizedError {
    case invalidName, invalidCount, libraryFull, invalidImage(String), invalidManifest

    var errorDescription: String? {
        switch self {
        case .invalidName: return "Enter a pack name between 1 and 80 characters."
        case .invalidCount: return "Choose between 1 and 40 images."
        case .libraryFull: return "Your local library is limited to 200 images in this preview."
        case .invalidImage(let name): return "\(name) is not a supported static PNG or JPEG (20 MB and 8192 pixels per side maximum)."
        case .invalidManifest: return "The local pack is damaged or unsupported."
        }
    }
}

/// Local-only, app-managed packs. Every import is staged and committed as one directory.
struct LocalContentPackStore: ContentProvider, ContentAssetResolver {
    static let maxImagesPerPack = 40
    static let maxLibraryImages = 200
    static let maxBytes = 20 * 1024 * 1024
    static let maxInputDimension = 8192
    static let outputDimension = 512

    let root: URL
    private let files = FileManager.default

    init(root: URL = LocalContentPackStore.defaultRoot) { self.root = root }

    static var defaultRoot: URL {
        let files = FileManager.default
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("Popmoji/LocalPacks", isDirectory: true)
    }

    var identifier: String { "local-packs" }
    var displayName: String { "My packs" }

    static func isLocal(_ item: ContentItem) -> Bool { item.source.hasPrefix("local-") }

    private static func validPackID(_ id: String) -> Bool {
        id.hasPrefix("local-") && UUID(uuidString: String(id.dropFirst(6))) != nil
    }

    private static func validItem(_ item: ContentItem, packID: String) -> Bool {
        guard validPackID(packID), item.source == packID, item.kind == .customEmoji,
              item.textValue == nil, item.id.hasPrefix(packID + ":") else { return false }
        let suffix = String(item.id.dropFirst(packID.count + 1))
        return UUID(uuidString: suffix) != nil && item.assetPath == suffix + ".png"
    }

    private func regularFile(_ url: URL, maxBytes: Int) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize else { return false }
        return size > 0 && size <= maxBytes
    }

    private func directory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    func url(for item: ContentItem) -> URL? {
        guard Self.validItem(item, packID: item.source), let path = item.assetPath else { return nil }
        let folder = root.appendingPathComponent(item.source, isDirectory: true)
        let asset = folder.appendingPathComponent(path)
        guard directory(root), directory(folder), regularFile(asset, maxBytes: Self.maxBytes) else { return nil }
        return asset
    }

    func loadItems() throws -> [ContentItem] {
        guard files.fileExists(atPath: root.path) else { return [] }
        guard directory(root) else { throw LocalPackError.invalidManifest }
        let folders = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var items: [ContentItem] = []
        for folder in folders where Self.validPackID(folder.lastPathComponent) && directory(folder) {
            do {
                let manifestURL = folder.appendingPathComponent("manifest.json")
                guard regularFile(manifestURL, maxBytes: 512 * 1024) else { throw LocalPackError.invalidManifest }
                let manifest = try JSONDecoder().decode(ContentPackManifest.self, from: Data(contentsOf: manifestURL))
                guard manifest.version == 1, manifest.id == folder.lastPathComponent,
                      (1...Self.maxImagesPerPack).contains(manifest.items.count),
                      Set(manifest.items.map(\.id)).count == manifest.items.count,
                      manifest.items.allSatisfy({ Self.validItem($0, packID: manifest.id) })
                else { throw LocalPackError.invalidManifest }
                let available = manifest.items.filter { url(for: $0) != nil }
                items.append(contentsOf: available.prefix(max(0, Self.maxLibraryImages - items.count)))
            } catch {
                NSLog("Skipping damaged local pack %@", folder.lastPathComponent)
            }
        }
        return items
    }

    /// Imports only explicit user-selected static images. Original files are never modified.
    /// Call serially; the UI permits a single import at a time.
    @discardableResult
    func importImages(_ urls: [URL], name: String) throws -> ContentPackManifest {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80, !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw LocalPackError.invalidName }
        guard (1...Self.maxImagesPerPack).contains(urls.count) else { throw LocalPackError.invalidCount }
        guard try loadItems().count + urls.count <= Self.maxLibraryImages else { throw LocalPackError.libraryFull }

        try files.createDirectory(at: root, withIntermediateDirectories: true)
        guard directory(root) else { throw LocalPackError.invalidManifest }
        let packID = "local-" + UUID().uuidString.lowercased()
        let staging = root.appendingPathComponent(".staging-" + packID, isDirectory: true)
        let final = root.appendingPathComponent(packID, isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }

        var items: [ContentItem] = []
        for input in urls {
            let token = UUID().uuidString.lowercased()
            let asset = token + ".png"
            let title = String(input.deletingPathExtension().lastPathComponent.prefix(120))
            let display = title.isEmpty ? "Custom image" : title
            try normalizeImage(input, to: staging.appendingPathComponent(asset))
            items.append(ContentItem(id: packID + ":" + token, kind: .customEmoji,
                name: display, description: display, category: name,
                aliases: [], tags: [name], textValue: nil, assetPath: asset,
                altText: display, source: packID))
        }
        let manifest = ContentPackManifest(id: packID, name: name, version: 1, items: items)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)
        try files.moveItem(at: staging, to: final)
        return manifest
    }

    private func normalizeImage(_ input: URL, to output: URL) throws {
        let error = LocalPackError.invalidImage(input.lastPathComponent)
        guard input.isFileURL, regularFile(input, maxBytes: Self.maxBytes),
              let source = CGImageSourceCreateWithURL(input as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source),
              ["public.png", "public.jpeg"].contains(type as String),
              CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              (1...Self.maxInputDimension).contains(width), (1...Self.maxInputDimension).contains(height)
        else { throw error }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.outputDimension,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithURL(output as CFURL, "public.png" as CFString, 1, nil)
        else { throw error }
        // Re-encode pixels, without copying the source image's metadata.
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw error }
    }
}
