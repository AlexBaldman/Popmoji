import Foundation
import ImageIO
import CoreGraphics

enum LocalPackError: LocalizedError {
    case invalidName, invalidCount, libraryFull, invalidImage(String), invalidManifest, packExists, incompletePack
    case invalidItemMetadata(String), itemChanged, manifestTooLarge, invalidBatchCount

    var errorDescription: String? {
        switch self {
        case .invalidName: return "Enter a pack name between 1 and 80 characters."
        case .invalidCount: return "Choose between 1 and 40 images."
        case .libraryFull: return "Your local library is limited to 200 images in this preview."
        case .invalidImage(let name): return "\(name) is not a supported PNG, JPEG or GIF within the import limits (20 MB; GIFs up to 512 px per side and 120 frames)."
        case .invalidManifest: return "The local pack is damaged or unsupported."
        case .packExists: return "A pack with this identity already exists. Nothing was replaced."
        case .incompletePack: return "One or more pack images are missing or unavailable."
        case .invalidItemMetadata(let field): return "Check \(field). Enter a valid value within the stated limits."
        case .itemChanged: return "This item changed or is no longer in your library. Reopen the picker and try again."
        case .manifestTooLarge: return "This pack's metadata exceeds the supported manifest size."
        case .invalidBatchCount: return "Select between 1 and 40 pack folders per restore."
        }
    }
}

/// Editable search/display fields only. Identity, source and asset path are not editable.
struct LocalPackItemMetadata {
    let name: String
    let description: String
    let aliases: [String]
    let tags: [String]
    let altText: String
}

/// The restore operation is atomic per pack; failures never roll back other successful packs.
struct LocalPackRestoreReport {
    struct Failure {
        let folder: String
        let reason: String
    }

    var restored: [ContentPackManifest] = []
    var skipped: [String] = []
    var failures: [Failure] = []

    var restoredImageCount: Int {
        restored.reduce(0) { $0 + $1.items.count }
    }
}

/// Local-only, app-managed packs. Every import is staged and committed as one directory.
struct LocalContentPackStore: ContentProvider, ContentAssetResolver {
    static let maxImagesPerPack = 40
    static let maxPacksPerRestore = 40
    static let maxLibraryImages = 200
    static let maxBytes = 20 * 1024 * 1024
    static let maxInputDimension = 8192
    static let outputDimension = 512
    static let maxGIFFrames = 120
    static let maxGIFDimension = 512
    private static let maxGIFPixels = 32 * 1024 * 1024
    private static let maxManifestBytes = 512 * 1024
    static let maxItemNameLength = 120
    static let maxItemTextLength = 300
    static let maxItemTerms = 32
    static let maxItemTermLength = 80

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
        guard id.hasPrefix("local-"), let uuid = UUID(uuidString: String(id.dropFirst(6))) else { return false }
        return id == "local-" + uuid.uuidString.lowercased()
    }

    private static func validItem(_ item: ContentItem, packID: String) -> Bool {
        guard validPackID(packID), item.source == packID, (item.kind == .customEmoji || item.kind == .gif),
              item.textValue == nil, item.id.hasPrefix(packID + ":") else { return false }
        let suffix = String(item.id.dropFirst(packID.count + 1))
        guard let uuid = UUID(uuidString: suffix), suffix == uuid.uuidString.lowercased() else { return false }
        return item.assetPath == suffix + (item.kind == .gif ? ".gif" : ".png")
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

    private func cleanName(_ input: String) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80,
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw LocalPackError.invalidName }
        return name
    }

    private func readManifest(in folder: URL, expectedID: String? = nil) throws -> ContentPackManifest {
        let manifestURL = folder.appendingPathComponent("manifest.json")
        guard directory(folder), regularFile(manifestURL, maxBytes: Self.maxManifestBytes)
        else { throw LocalPackError.invalidManifest }
        let manifest = try JSONDecoder().decode(ContentPackManifest.self, from: Data(contentsOf: manifestURL))
        guard manifest.version == 1, Self.validPackID(manifest.id),
              expectedID == nil || manifest.id == expectedID,
              (1...Self.maxImagesPerPack).contains(manifest.items.count),
              Set(manifest.items.map(\.id)).count == manifest.items.count,
              manifest.items.allSatisfy({ Self.validItem($0, packID: manifest.id) })
        else { throw LocalPackError.invalidManifest }
        _ = try cleanName(manifest.name)
        return manifest
    }

    private func localFolder(_ id: String) throws -> URL {
        guard Self.validPackID(id), directory(root) else { throw LocalPackError.invalidManifest }
        let folder = root.appendingPathComponent(id, isDirectory: true)
        guard directory(folder) else { throw LocalPackError.invalidManifest }
        return folder
    }

    private func writeManifest(_ manifest: ContentPackManifest, in folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(manifest)
        guard data.count <= Self.maxManifestBytes else { throw LocalPackError.manifestTooLarge }
        try data.write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
    }

    /// Lists valid pack metadata, including packs whose assets are partially unavailable.
    func listPacks() throws -> [ContentPackManifest] {
        guard files.fileExists(atPath: root.path) else { return [] }
        guard directory(root) else { throw LocalPackError.invalidManifest }
        let folders = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        return folders.compactMap { folder in
            guard Self.validPackID(folder.lastPathComponent), directory(folder) else { return nil }
            do { return try readManifest(in: folder, expectedID: folder.lastPathComponent) }
            catch {
                NSLog("Skipping damaged local pack %@", folder.lastPathComponent)
                return nil
            }
        }.sorted { a, b in
            a.name == b.name ? a.id < b.id : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    func loadItems() throws -> [ContentItem] {
        var items: [ContentItem] = []
        // Retain deterministic ID ordering even if a pack is renamed.
        for pack in try listPacks().sorted(by: { $0.id < $1.id }) {
            let available = pack.items.filter { url(for: $0) != nil }
            items.append(contentsOf: available.prefix(max(0, Self.maxLibraryImages - items.count)))
        }
        return items
    }

    /// Changes display metadata atomically, keeping item IDs and asset bytes unchanged.
    @discardableResult
    func renamePack(_ id: String, to newName: String) throws -> ContentPackManifest {
        let name = try cleanName(newName)
        let folder = try localFolder(id)
        let old = try readManifest(in: folder, expectedID: id)
        let items = old.items.map { item in
            ContentItem(id: item.id, kind: item.kind, name: item.name, description: item.description,
                category: name, aliases: item.aliases, tags: item.tags.filter { $0 != old.name } + [name],
                textValue: item.textValue, assetPath: item.assetPath, altText: item.altText, source: item.source)
        }
        let renamed = ContentPackManifest(id: id, name: name, version: old.version, items: items)
        try writeManifest(renamed, in: folder)
        return renamed
    }

    private func cleanItemText(_ input: String, field: String, limit: Int) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= limit, value.utf8.count <= limit * 4,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw LocalPackError.invalidItemMetadata(field) }
        return value
    }

    private func cleanItemTerms(_ inputs: [String], field: String) throws -> [String] {
        guard inputs.count <= Self.maxItemTerms else { throw LocalPackError.invalidItemMetadata(field) }
        var seen = Set<String>()
        var terms: [String] = []
        for input in inputs {
            let value = try cleanItemText(input, field: field, limit: Self.maxItemTermLength)
            // Case-insensitive exact duplicates are redundant; preserve the first spelling.
            if seen.insert(value.lowercased()).inserted { terms.append(value) }
        }
        return terms
    }

    /// Atomically edits one local item against its current manifest.
    /// The editor's source snapshot prevents silently overwriting a concurrent metadata change.
    /// Call serially with other store mutations, as for import and pack management.
    @discardableResult
    func updateItem(_ item: ContentItem, metadata: LocalPackItemMetadata) throws -> ContentItem {
        guard Self.validItem(item, packID: item.source) else { throw LocalPackError.invalidManifest }
        let folder = try localFolder(item.source)
        let old = try readManifest(in: folder, expectedID: item.source)
        guard let index = old.items.firstIndex(where: { $0.id == item.id }),
              old.items[index] == item
        else { throw LocalPackError.itemChanged }
        guard url(for: item) != nil else { throw LocalPackError.incompletePack }

        let name = try cleanItemText(metadata.name, field: "the reaction name", limit: Self.maxItemNameLength)
        let description = try cleanItemText(metadata.description, field: "the description", limit: Self.maxItemTextLength)
        let altText = try cleanItemText(metadata.altText, field: "the accessibility text", limit: Self.maxItemTextLength)
        let aliases = try cleanItemTerms(metadata.aliases, field: "search aliases")
        // The pack name remains searchable independently of edited tags.
        let customTags = metadata.tags.filter {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != old.name.lowercased()
        }
        let tags = try cleanItemTerms(customTags, field: "tags") + [old.name]
        let edited = ContentItem(id: item.id, kind: item.kind, name: name, description: description,
            category: item.category, aliases: aliases, tags: tags, textValue: item.textValue,
            assetPath: item.assetPath, altText: altText, source: item.source)
        var items = old.items
        items[index] = edited
        let updated = ContentPackManifest(id: old.id, name: old.name, version: old.version, items: items)
        try writeManifest(updated, in: folder)
        return edited
    }

    /// Writes a portable directory into a user-selected destination, without replacing existing data.
    @discardableResult
    func exportPack(_ id: String, to parent: URL) throws -> URL {
        let folder = try localFolder(id)
        let manifest = try readManifest(in: folder, expectedID: id)
        guard parent.isFileURL, directory(parent) else { throw LocalPackError.invalidManifest }
        // Never create exports inside the managed library.
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        let parentPath = parent.resolvingSymlinksInPath().standardizedFileURL.path
        guard parentPath != rootPath, !parentPath.hasPrefix(rootPath + "/") else { throw LocalPackError.invalidManifest }
        let final = parent.appendingPathComponent(id + ".popmojipack", isDirectory: true)
        guard !files.fileExists(atPath: final.path) else { throw LocalPackError.packExists }
        let stage = parent.appendingPathComponent(".popmoji-export-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: stage) }
        for item in manifest.items {
            guard let asset = url(for: item), let path = item.assetPath else { throw LocalPackError.incompletePack }
            try files.copyItem(at: asset, to: stage.appendingPathComponent(path))
        }
        try writeManifest(manifest, in: stage)
        try files.moveItem(at: stage, to: final)
        return final
    }

    /// Revalidates portable pack data; normalizes static pixels and preserves original GIF bytes. Restoring keeps IDs, never overwrites.
    @discardableResult
    func restorePack(from folder: URL) throws -> ContentPackManifest {
        guard folder.isFileURL else { throw LocalPackError.invalidManifest }
        let manifest = try readManifest(in: folder)
        let final = root.appendingPathComponent(manifest.id, isDirectory: true)
        guard !files.fileExists(atPath: final.path) else { throw LocalPackError.packExists }
        guard try loadItems().count + manifest.items.count <= Self.maxLibraryImages else { throw LocalPackError.libraryFull }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        guard directory(root) else { throw LocalPackError.invalidManifest }
        let stage = root.appendingPathComponent(".staging-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: stage) }
        for item in manifest.items {
            guard let path = item.assetPath else { throw LocalPackError.invalidManifest }
            let input = folder.appendingPathComponent(path)
            let output = stage.appendingPathComponent(path)
            if item.kind == .gif {
                try validatedGIFData(input).write(to: output)
            } else {
                try normalizeImage(input, to: output)
            }
        }
        // Derive category and pack tag from the manifest instead of trusting external metadata.
        let name = try cleanName(manifest.name)
        let items = manifest.items.map { item in
            ContentItem(id: item.id, kind: item.kind, name: item.name, description: item.description,
                category: name, aliases: item.aliases, tags: item.tags.contains(name) ? item.tags : item.tags + [name],
                textValue: nil, assetPath: item.assetPath, altText: item.altText, source: item.source)
        }
        let restored = ContentPackManifest(id: manifest.id, name: name, version: manifest.version, items: items)
        try writeManifest(restored, in: stage)
        try files.moveItem(at: stage, to: final)
        return restored
    }

    /// Accepts direct pack folders or a collection folder with immediate .popmojipack children.
    /// No archive extraction, recursive traversal, overwrite, or follow-on symlink traversal.
    /// Discover all candidates before publishing anything, then restore each independently.
    func restoreCollection(from selections: [URL]) throws -> LocalPackRestoreReport {
        guard (1...Self.maxPacksPerRestore).contains(selections.count) else {
            throw LocalPackError.invalidBatchCount
        }
        var report = LocalPackRestoreReport()
        var candidates: [URL] = []
        var seen = Set<String>()

        func add(_ candidate: URL) throws {
            guard seen.insert(candidate.standardizedFileURL.path).inserted else { return }
            candidates.append(candidate)
            guard candidates.count <= Self.maxPacksPerRestore else { throw LocalPackError.invalidBatchCount }
        }

        for selection in selections {
            guard selection.isFileURL, directory(selection) else {
                report.failures.append(.init(folder: selection.lastPathComponent, reason: "Not a regular directory."))
                continue
            }
            let directManifest = selection.appendingPathComponent("manifest.json")
            if selection.pathExtension.lowercased() == "popmojipack" || files.fileExists(atPath: directManifest.path) {
                try add(selection)
                continue
            }
            let children: [URL]
            do {
                children = try files.contentsOfDirectory(at: selection, includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles])
                    .filter { $0.pathExtension.lowercased() == "popmojipack" }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
            } catch {
                report.failures.append(.init(folder: selection.lastPathComponent, reason: error.localizedDescription))
                continue
            }
            if children.isEmpty {
                report.failures.append(.init(folder: selection.lastPathComponent, reason: "No .popmojipack folders found. Unzip the collection first."))
            }
            for child in children { try add(child) }
        }

        for folder in candidates {
            do {
                report.restored.append(try restorePack(from: folder))
            } catch LocalPackError.packExists {
                report.skipped.append(folder.lastPathComponent)
            } catch {
                report.failures.append(.init(folder: folder.lastPathComponent, reason: error.localizedDescription))
            }
        }
        return report
    }

    /// Move only a validated app-managed directory to the system Trash. Keep preferences for restores.
    func trashPack(_ id: String, moveToTrash: (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) throws {
        let folder = try localFolder(id)
        _ = try readManifest(in: folder, expectedID: id)
        try moveToTrash(folder)
    }

    /// Imports only explicit user-selected PNG, JPEG and GIF images. Original files are never modified.
    /// Call serially; the UI permits a single import at a time.
    @discardableResult
    func importImages(_ urls: [URL], name: String) throws -> ContentPackManifest {
        let name = try cleanName(name)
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
            let animated = try isGIF(input)
            let asset = token + (animated ? ".gif" : ".png")
            let title = String(input.deletingPathExtension().lastPathComponent.prefix(120))
            let display = title.isEmpty ? "Custom image" : title
            let output = staging.appendingPathComponent(asset)
            if animated {
                try validatedGIFData(input).write(to: output)
            } else {
                try normalizeImage(input, to: output)
            }
            items.append(ContentItem(id: packID + ":" + token, kind: animated ? .gif : .customEmoji,
                name: display, description: display, category: name,
                aliases: [], tags: [name], textValue: nil, assetPath: asset,
                altText: display, source: packID))
        }
        let manifest = ContentPackManifest(id: packID, name: name, version: 1, items: items)
        try writeManifest(manifest, in: staging)
        try files.moveItem(at: staging, to: final)
        return manifest
    }

    /// Identify by decoded file type, never a filename extension.
    private func isGIF(_ input: URL) throws -> Bool {
        guard input.isFileURL, regularFile(input, maxBytes: Self.maxBytes),
              let source = CGImageSourceCreateWithURL(input as CFURL, nil),
              let type = CGImageSourceGetType(source)
        else { throw LocalPackError.invalidImage(input.lastPathComponent) }
        return type as String == "com.compuserve.gif"
    }

    /// Keep the original bytes, including frame delays, transparency and looping metadata.
    /// Bound both the canvas and total decoded pixels before asking ImageIO to decode frames.
    private func validatedGIFData(_ input: URL) throws -> Data {
        let error = LocalPackError.invalidImage(input.lastPathComponent)
        guard input.isFileURL, regularFile(input, maxBytes: Self.maxBytes) else { throw error }
        let data = try Data(contentsOf: input)
        guard (1...Self.maxBytes).contains(data.count),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source), type as String == "com.compuserve.gif",
              CGImageSourceGetStatus(source) == .statusComplete
        else { throw error }
        let count = CGImageSourceGetCount(source)
        guard (1...Self.maxGIFFrames).contains(count),
              let canvas = CGImageSourceCopyProperties(source, nil) as? [CFString: Any],
              let width = (canvas[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (canvas[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              (1...Self.maxGIFDimension).contains(width), (1...Self.maxGIFDimension).contains(height),
              width * height * count <= Self.maxGIFPixels
        else { throw error }
        for index in 0..<count {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                  (1...Self.maxGIFDimension).contains(w), (1...Self.maxGIFDimension).contains(h)
            else { throw error }
        }
        for index in 0..<count {
            guard CGImageSourceGetStatusAtIndex(source, index) == .statusComplete,
                  CGImageSourceCreateImageAtIndex(source, index,
                      [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil
            else { throw error }
        }
        return data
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
