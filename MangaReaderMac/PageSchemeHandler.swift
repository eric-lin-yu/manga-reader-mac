import Foundation
import WebKit

/// 僅讓網頁取得掃描索引中存在的圖片，不接受檔案系統絕對路徑。
final class PageSchemeHandler: NSObject, WKURLSchemeHandler {
    private let lock = NSLock()
    private var pagesByVolume: [String: [URL]] = [:]

    func updateCatalog(_ volumes: [MangaVolume]) {
        lock.lock()
        pagesByVolume = Dictionary(uniqueKeysWithValues: volumes.map { ($0.id, $0.pages) })
        lock.unlock()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              url.scheme == "manga", url.host == "page" else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 2, let index = Int(parts[1]), index >= 0 else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }

        lock.lock()
        let pages = pagesByVolume[parts[0]]
        lock.unlock()
        guard let pages, pages.indices.contains(index) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let imageURL = pages[index]
        let mime: String
        switch imageURL.pathExtension.lowercased() {
        case "jpg", "jpeg": mime = "image/jpeg"
        case "png": mime = "image/png"
        case "webp": mime = "image/webp"
        case "gif": mime = "image/gif"
        default: mime = "application/octet-stream"
        }
        do {
            let data = try Data(contentsOf: imageURL, options: .mappedIfSafe)
            let response = URLResponse(url: url, mimeType: mime,
                                       expectedContentLength: data.count,
                                       textEncodingName: nil)
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        } catch {
            urlSchemeTask.didFailWithError(error)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        // v0.1 為同步小範圍讀取；後續改為可取消的非同步串流。
    }
}
