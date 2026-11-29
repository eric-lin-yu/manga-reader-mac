import AppKit
import Combine
import Foundation

@MainActor
final class ReaderStore: ObservableObject {
    @Published private(set) var volumes: [MangaVolume] = []
    @Published private(set) var catalogRevision = 0
    @Published var selectedID: String?
    @Published var errorMessage: String?

    private struct SavedSource: Codable {
        var bookmark: Data
        var mode: String
        let authorName: String?
        let component: String?
        var path: String
    }

    private struct OpenSource {
        let accessURL: URL
        let root: URL
        let scoped: Bool
        let volumes: [MangaVolume]

        func stopAccess() {
            if scoped { accessURL.stopAccessingSecurityScopedResource() }
        }
    }

    private let sourcesKey = "mangaReader.sources.v1"
    private let metadataKey = "mangaReader.nativeMetadataOverrides.v1"
    private nonisolated static let backupManifest = ".manga-reader-backup.json"
    private var savedSources: [SavedSource] = []
    private var openSources: [String: OpenSource] = [:]
    private var isExporting = false
    private var didAttemptRestore = false

    var sourceDetails: [[String: Any]] {
        savedSources.map { source in
            ["path": source.path, "mode": source.mode, "connected": openSources[source.path] != nil]
        }
    }

    func refreshSource(path: String, confirm: (String) -> Bool) -> String {
        guard !isExporting else { return "請等待備份完成。" }
        guard let index = savedSources.firstIndex(where: { $0.path == path }),
              let mode = LibraryScanMode(rawValue: savedSources[index].mode) else { return "找不到這個來源。" }
        var record = savedSources[index]
        let existing = openSources[path]
        do {
            var stale = false
            let accessURL: URL
            if let existing {
                accessURL = existing.accessURL
            } else {
                accessURL = try URL(resolvingBookmarkData: record.bookmark, options: [.withSecurityScope, .withoutUI],
                                    relativeTo: nil, bookmarkDataIsStale: &stale)
            }
            let scoped = existing?.scoped ?? accessURL.startAccessingSecurityScopedResource()
            var retained = false
            defer {
                if existing == nil && scoped && !retained { accessURL.stopAccessingSecurityScopedResource() }
            }

            let root = existing?.root ?? (record.component.map { accessURL.appendingPathComponent($0, isDirectory: true) } ?? accessURL)
            let scanned = try LibraryScanner.scan(root: root, mode: mode, authorName: record.authorName)
            let resolvedPath = root.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolvedPath == path || !savedSources.contains(where: { $0.path == resolvedPath }) else {
                return "這個資料夾已由另一筆來源連結，請更新該來源。"
            }
            let overrides = UserDefaults.standard.dictionary(forKey: metadataKey) as? [String: [String: Any]] ?? [:]
            let knownIDs = Set(volumes.map(\.id))
            let added = scanned.filter { !knownIDs.contains($0.id) && overrides[$0.id]?["hidden"] as? Bool != true }
            guard !added.isEmpty else { return "沒有發現新漫畫。" }

            let knownAuthors = Set(volumes.compactMap { volume -> String? in
                let fields = overrides[volume.id]
                guard fields?["hidden"] as? Bool != true else { return nil }
                return fields?["author"] as? String ?? volume.author
            })
            let details = added.map { volume in
                let fields = overrides[volume.id]
                return (author: fields?["author"] as? String ?? volume.author,
                        title: fields?["title"] as? String ?? volume.title)
            }
            let newAuthors = Set(details.map(\.author)).subtracting(knownAuthors)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let authorNames = newAuthors.prefix(8).joined(separator: "、")
            let authorSuffix = newAuthors.count > 8 ? "等" : ""
            let titles = details.prefix(8).map { "・\($0.author)／\($0.title)" }.joined(separator: "\n")
            let titleSuffix = details.count > 8 ? "\n另有 \(details.count - 8) 本。" : ""
            var message = "找到 \(details.count) 本新漫畫，涉及 \(newAuthors.count) 位新作者。"
            if !newAuthors.isEmpty { message += "\n新作者：\(authorNames)\(authorSuffix)" }
            message += "\n\n\(titles)\(titleSuffix)"
            guard confirm(message) else { return "已取消，書櫃未變更。" }

            let previous = existing?.volumes ?? []
            let previousIDs = Set(previous.map(\.id))
            if stale, let bookmark = try? Self.bookmark(for: accessURL) { record.bookmark = bookmark }
            record.path = resolvedPath
            savedSources[index] = record
            openSources.removeValue(forKey: path)
            openSources[resolvedPath] = OpenSource(accessURL: accessURL, root: root, scoped: scoped,
                                                    volumes: previous + scanned.filter { !previousIDs.contains($0.id) })
            retained = true
            saveSources()
            publishCatalog()
            return "已新增 \(details.count) 本漫畫、\(newAuthors.count) 位作者。"
        } catch {
            return "無法更新來源，請確認硬碟已接上：\(error.localizedDescription)"
        }
    }

    func changeSourceMode(path: String, mode: LibraryScanMode) -> String {
        guard !isExporting else { return "請等待備份完成。" }
        guard let index = savedSources.firstIndex(where: { $0.path == path }),
              let source = openSources[path] else { return "請先接上來源硬碟，再重新開啟 App。" }
        do {
            let scanned = try LibraryScanner.scan(root: source.root, mode: mode,
                                                  authorName: savedSources[index].authorName)
            savedSources[index].mode = mode.rawValue
            openSources[path] = OpenSource(accessURL: source.accessURL, root: source.root,
                                           scoped: source.scoped, volumes: scanned)
            saveSources()
            publishCatalog()
            return scanned.isEmpty ? "已儲存掃描方式。這個資料夾在新分類方式下沒有找到漫畫。" : "已更新掃描方式。"
        } catch {
            return "無法更新掃描方式：\(error.localizedDescription)"
        }
    }

    func unlinkSource(path: String) -> String {
        guard !isExporting else { return "請等待備份完成。" }
        guard let index = savedSources.firstIndex(where: { $0.path == path }) else { return "找不到這個來源。" }
        savedSources.remove(at: index)
        openSources.removeValue(forKey: path)?.stopAccess()
        saveSources()
        publishCatalog()
        return "已解除來源連結。"
    }

    func chooseFolder() { chooseAuthorFolder() }

    func chooseAuthorFolder() { chooseFolder(mode: .authorFolder) }
    func chooseLibraryRoot() { chooseFolder(mode: .libraryRoot) }

    private func chooseFolder(mode: LibraryScanMode) {
        guard !isExporting else { return }
        let panel = NSOpenPanel()
        panel.title = mode == .authorFolder ? "選取作者資料夾" : "選取多作者漫畫收藏根目錄"
        panel.message = mode == .authorFolder ? "選取的資料夾名稱就是作者。只讀取圖片，不會修改原始檔案。" : "下方第一層資料夾為作者。只讀取圖片，不會修改原始檔案。"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        do {
            let root = url.standardizedFileURL
            let path = root.resolvingSymlinksInPath().path
            let bookmark = try Self.bookmark(for: url)
            let scanned = try LibraryScanner.scan(root: root, mode: mode)
            let source = SavedSource(bookmark: bookmark, mode: mode.rawValue, authorName: nil, component: nil, path: path)
            if let index = savedSources.firstIndex(where: { $0.path == path }) {
                savedSources[index] = source
            } else {
                savedSources.append(source)
            }
            openSources.removeValue(forKey: path)?.stopAccess()
            openSources[path] = OpenSource(accessURL: url, root: root, scoped: scoped, volumes: scanned)
            saveSources()
            publishCatalog()
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            errorMessage = "無法加入漫畫來源：\(error.localizedDescription)"
        }
    }

    func restoreSources() {
        guard !didAttemptRestore else { return }
        didAttemptRestore = true
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: sourcesKey),
           let records = try? PropertyListDecoder().decode([SavedSource].self, from: data) {
            savedSources = records
        } else if let bookmark = defaults.data(forKey: "mangaReader.libraryRootBookmark.v1") {
            savedSources = [SavedSource(
                bookmark: bookmark,
                mode: defaults.string(forKey: "mangaReader.scanMode.v1") ?? LibraryScanMode.libraryRoot.rawValue,
                authorName: defaults.string(forKey: "mangaReader.scanAuthorName.v1"),
                component: nil, path: "先前連結的收藏資料夾"
            )]
        }

        for index in savedSources.indices {
            var source = savedSources[index]
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: source.bookmark, options: [.withSecurityScope, .withoutUI],
                                     relativeTo: nil, bookmarkDataIsStale: &stale),
                  let mode = LibraryScanMode(rawValue: source.mode) else { continue }
            let scoped = url.startAccessingSecurityScopedResource()
            let root = source.component.map { url.appendingPathComponent($0, isDirectory: true) } ?? url
            do {
                let scanned = try LibraryScanner.scan(root: root, mode: mode, authorName: source.authorName)
                source.path = root.resolvingSymlinksInPath().standardizedFileURL.path
                if stale, let bookmark = try? Self.bookmark(for: url) { source.bookmark = bookmark }
                savedSources[index] = source
                if openSources[source.path] == nil {
                    openSources[source.path] = OpenSource(accessURL: url, root: root, scoped: scoped, volumes: scanned)
                } else if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            } catch {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
        }
        var paths = Set<String>()
        savedSources = savedSources.filter { paths.insert($0.path).inserted }
        saveSources()
        publishCatalog()
    }

    private static func bookmark(for url: URL) throws -> Data {
        try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                             includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private func saveSources() {
        if let data = try? PropertyListEncoder().encode(savedSources) {
            UserDefaults.standard.set(data, forKey: sourcesKey)
        }
    }

    private func publishCatalog() {
        var ids = Set<String>()
        volumes = savedSources.flatMap { openSources[$0.path]?.volumes ?? [] }
            .filter { ids.insert($0.id).inserted }
        if let selectedID, !ids.contains(selectedID) { self.selectedID = nil }
        catalogRevision += 1
        let offline = savedSources.filter { openSources[$0.path] == nil }
        errorMessage = offline.isEmpty ? nil : "有 \(offline.count) 個漫畫來源尚未連線。來源已保留，可在設定查看。"
    }

    /// 漫畫資訊僅存標題等欄位，原始圖片仍留在使用者選取的目錄。
    func metadataOverride(for id: String) -> [String: Any] {
        let overrides = UserDefaults.standard.dictionary(forKey: metadataKey) as? [String: [String: Any]] ?? [:]
        return overrides[id] ?? [:]
    }

    func saveMetadata(id: String, changes: [String: Any]) {
        var overrides = UserDefaults.standard.dictionary(forKey: metadataKey) as? [String: [String: Any]] ?? [:]
        var item = overrides[id] ?? [:]
        for key in ["title", "author", "series", "category", "episode", "hidden"] {
            guard let value = changes[key] else { continue }
            if value is NSNull { item.removeValue(forKey: key) }
            else if value is String || value is NSNumber { item[key] = value }
        }
        overrides[id] = item
        UserDefaults.standard.set(overrides, forKey: metadataKey)
    }

    func exportBackup(shelf: [String: Any], status: (String) -> Void) async -> String {
        guard !isExporting else { return "備份正在進行中。" }
        guard !savedSources.isEmpty else { return "請先連結漫畫收藏資料夾。" }
        let sources = savedSources.compactMap { openSources[$0.path] }
        guard sources.count == savedSources.count else { return "請先接上所有漫畫來源並重新開啟 App，再匯出完整備份。" }
        let paths = savedSources.map(\.path)
        let topLevelPaths = paths.filter { path in
            !paths.contains { parent in parent != path && path.hasPrefix(parent + "/") }
        }
        let roots = topLevelPaths.compactMap { openSources[$0]?.root }
        let panel = NSOpenPanel()
        panel.title = "選擇備份位置"
        panel.message = "請選擇另一顆硬碟或其他備份位置。"
        panel.prompt = "開始備份"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return "已取消備份。" }

        let destinationPath = destination.resolvingSymlinksInPath().standardizedFileURL.path
        guard !savedSources.contains(where: {
            destinationPath == $0.path || destinationPath.hasPrefix($0.path + "/")
        }) else {
            return "請選擇收藏資料夾以外的位置。"
        }
        let scoped = destination.startAccessingSecurityScopedResource()
        isExporting = true
        defer {
            if scoped { destination.stopAccessingSecurityScopedResource() }
            isExporting = false
        }
        status("正在複製漫畫原檔與書櫃資料…")
        do {
            let overrides = UserDefaults.standard.dictionary(forKey: metadataKey) as? [String: [String: Any]] ?? [:]
            let records: [[String: Any]] = zip(savedSources, sources).map { record, source in
                var metadata: [String: [String: Any]] = [:]
                for volume in source.volumes {
                    if let relative = Self.relativeDirectory(of: volume, in: source.root),
                       let fields = overrides[volume.id], !fields.isEmpty {
                        metadata[relative] = fields
                    }
                }
                let index = topLevelPaths.firstIndex { record.path == $0 || record.path.hasPrefix($0 + "/") }!
                let suffix = record.path.dropFirst(topLevelPaths[index].count)
                return ["scanMode": record.mode, "rootName": record.authorName ?? source.root.lastPathComponent,
                        "location": Self.backupComponent(index) + suffix, "metadata": metadata]
            }
            let data = try JSONSerialization.data(withJSONObject: [
                "version": 2, "sources": records, "shelf": shelf
            ], options: [.prettyPrinted, .sortedKeys])
            let backup = try await Task.detached(priority: .utility) {
                try Self.writeBackup(roots: roots, destination: destination, manifest: data)
            }.value
            return "備份完成：\n\(backup.path)"
        } catch {
            return "備份失敗：\(error.localizedDescription)"
        }
    }

    func restoreBackup() throws -> [String: Any]? {
        guard !isExporting else { return nil }
        let panel = NSOpenPanel()
        panel.title = "選擇漫畫備份資料夾"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        do {
            let data = try Data(contentsOf: url.appendingPathComponent(Self.backupManifest))
            guard let manifest = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let shelf = manifest["shelf"] as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
            let version = manifest["version"] as? Int
            let records: [[String: Any]]
            switch version {
            case 1: records = [manifest]
            case 2:
                guard let sources = manifest["sources"] as? [[String: Any]], !sources.isEmpty else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                records = sources
            default: throw CocoaError(.fileReadCorruptFile)
            }
            let bookmark = try Self.bookmark(for: url)
            var restoredSources: [SavedSource] = []
            var restoredCatalogs: [String: OpenSource] = [:]
            var overrides = UserDefaults.standard.dictionary(forKey: metadataKey) as? [String: [String: Any]] ?? [:]
            for record in records {
                guard let modeName = record["scanMode"] as? String, let mode = LibraryScanMode(rawValue: modeName),
                      let name = record["rootName"] as? String, !name.isEmpty,
                      let metadata = record["metadata"] as? [String: [String: Any]] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let component = record["location"] as? String
                if version == 2 {
                    guard let component, Self.isSafeBackupLocation(component) else { throw CocoaError(.fileReadCorruptFile) }
                }
                let root = component.map { url.appendingPathComponent($0, isDirectory: true) } ?? url
                let path = root.resolvingSymlinksInPath().standardizedFileURL.path
                let backupPath = url.resolvingSymlinksInPath().standardizedFileURL.path
                guard (version == 1 && component == nil) || (version == 2 && path.hasPrefix(backupPath + "/")),
                      restoredCatalogs[path] == nil else { throw CocoaError(.fileReadCorruptFile) }
                let scanned = try LibraryScanner.scan(root: root, mode: mode, authorName: name)
                restoredSources.append(SavedSource(bookmark: bookmark, mode: modeName,
                                                   authorName: name, component: component, path: path))
                restoredCatalogs[path] = OpenSource(accessURL: url, root: root, scoped: false, volumes: scanned)
                for volume in scanned {
                    guard let relative = Self.relativeDirectory(of: volume, in: root) else { continue }
                    overrides[volume.id] = metadata[relative]
                }
            }
            for source in openSources.values { source.stopAccess() }
            savedSources = restoredSources
            openSources = restoredCatalogs.mapValues { source in
                OpenSource(accessURL: url, root: source.root, scoped: url.startAccessingSecurityScopedResource(),
                           volumes: source.volumes)
            }
            if scoped { url.stopAccessingSecurityScopedResource() }
            saveSources()
            UserDefaults.standard.set(overrides, forKey: metadataKey)
            publishCatalog()
            return shelf
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    private static func relativeDirectory(of volume: MangaVolume, in root: URL) -> String? {
        let prefix = root.standardizedFileURL.path + "/"
        guard let directory = volume.pages.first?.deletingLastPathComponent().standardizedFileURL.path,
              directory.hasPrefix(prefix) else { return nil }
        return String(directory.dropFirst(prefix.count))
    }

    private static func isSafeBackupLocation(_ location: String) -> Bool {
        let segments = location.split(separator: "/", omittingEmptySubsequences: false)
        guard let first = segments.first, first.hasPrefix("source-"),
              let number = Int(first.dropFirst("source-".count)), number > 0 else { return false }
        return segments.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private nonisolated static func backupComponent(_ index: Int) -> String { "source-\(index + 1)" }

    private nonisolated static func writeBackup(roots: [URL], destination: URL, manifest: Data) throws -> URL {
        let manager = FileManager.default
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let suffix = UUID().uuidString
        let staging = destination.appendingPathComponent(".manga-backup-\(suffix)", isDirectory: true)
        let backup = destination.appendingPathComponent("漫畫備份-\(stamp)-\(suffix.prefix(8))", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        var finished = false
        defer { if !finished { try? manager.removeItem(at: staging) } }
        for (index, root) in roots.enumerated() {
            let folder = staging.appendingPathComponent(backupComponent(index), isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            let files = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            for file in files where file.lastPathComponent != backupManifest {
                try manager.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
            }
        }
        try manifest.write(to: staging.appendingPathComponent(backupManifest), options: .atomic)
        try manager.moveItem(at: staging, to: backup)
        finished = true
        return backup
    }
}
