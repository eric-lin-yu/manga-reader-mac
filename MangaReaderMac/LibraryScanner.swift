import Foundation
import CryptoKit

struct MangaVolume: Identifiable, Equatable {
    let id: String
    let author: String
    let series: String
    let title: String
    let pages: [URL]

    static func == (lhs: MangaVolume, rhs: MangaVolume) -> Bool {
        lhs.id == rhs.id && lhs.pages == rhs.pages
    }
}

enum LibraryScanMode: String {
    case authorFolder
    case libraryRoot
}

enum LibraryScanner {
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif"]

    // 只根據「使用者選擇的模式」切開相對路徑；不可從最後一層回推作者或作品。
    // 作者模式：作者(選取根目錄) / 作品 / [集數] / 圖片
    // 根目錄模式：漫畫庫(選取根目錄) / 作者 / 作品 / [集數] / 圖片
    private static func classify(parts: [String], rootName: String, mode: LibraryScanMode) -> (author: String, series: String, title: String)? {
        switch mode {
        case .authorFolder:
            guard let work = parts.first else { return nil }
            let episode = parts.count >= 2 ? parts.dropFirst().joined(separator: " / ") : nil
            return (rootName, work, episode ?? work)
        case .libraryRoot:
            guard parts.count >= 2 else { return nil }
            let author = parts[0]
            let work = parts[1]
            let episode = parts.count >= 3 ? parts.dropFirst(2).joined(separator: " / ") : nil
            return (author, work, episode ?? work)
        }
    }

    static func scan(root: URL, mode: LibraryScanMode = .authorFolder, authorName: String? = nil) throws -> [MangaVolume] {
        let manager = FileManager.default
        let base = root.standardizedFileURL
        let rootValues = try base.resourceValues(forKeys: [.isDirectoryKey])
        guard rootValues.isDirectory == true, manager.isReadableFile(atPath: base.path) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        guard let enumerator = manager.enumerator(
            at: base,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else { throw CocoaError(.fileReadUnknown) }

        var imageGroups: [URL: [URL]] = [:]
        while let file = enumerator.nextObject() as? URL {
            guard imageExtensions.contains(file.pathExtension.lowercased()),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            imageGroups[file.deletingLastPathComponent(), default: []].append(file)
        }

        let volumes = imageGroups.compactMap { directory, files -> MangaVolume? in
            let directoryPath = directory.standardizedFileURL.path
            let basePath = base.path
            guard directoryPath.hasPrefix(basePath + "/") else { return nil }
            let relative = String(directoryPath.dropFirst(basePath.count + 1))
            let parts = relative.split(separator: "/").map(String.init)
            guard let identity = classify(parts: parts, rootName: authorName ?? base.lastPathComponent, mode: mode) else { return nil }

            let pages = files.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            // 延用 v0.2.2 絕對路徑 ID，確保原有編輯／隱藏 metadata 不因修正分類而丟失。
            let id = SHA256.hash(data: Data(directoryPath.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
            return MangaVolume(id: id, author: identity.author, series: identity.series, title: identity.title, pages: pages)
        }
        return volumes.sorted { lhs, rhs in
            let left = "\(lhs.author)/\(lhs.series)/\(lhs.title)"
            let right = "\(rhs.author)/\(rhs.series)/\(rhs.title)"
            return left.localizedStandardCompare(right) == .orderedAscending
        }
    }
}
