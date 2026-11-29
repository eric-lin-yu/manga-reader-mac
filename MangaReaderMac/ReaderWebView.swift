import SwiftUI
import WebKit

struct ReaderWebView: NSViewRepresentable {
    @ObservedObject var store: ReaderStore

    func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(context.coordinator.pageHandler, forURLScheme: "manga")
        configuration.userContentController.add(context.coordinator, name: "reader")
        if let bridgeURL = Bundle.main.url(forResource: "native-bridge", withExtension: "js"),
           let source = try? String(contentsOf: bridgeURL, encoding: .utf8) {
            let script = WKUserScript(source: source,
                                      injectionTime: .atDocumentEnd,
                                      forMainFrameOnly: true,
                                      in: .page)
            configuration.userContentController.addUserScript(script)
        } else {
            store.errorMessage = "閱讀器：缺少 native-bridge.js，請確認此檔案列入 Copy Bundle Resources。"
        }

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.webView = webView
        if let url = Bundle.main.url(forResource: "reader", withExtension: "html") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.loadHTMLString("<h2>缺少 reader.html</h2>", baseURL: nil)
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.pageHandler.updateCatalog(store.volumes)
        context.coordinator.syncCatalogIfNeeded()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        let store: ReaderStore
        let pageHandler = PageSchemeHandler()
        weak var webView: WKWebView?
        private var isReady = false
        private var displayedCatalogRevision: Int?

        init(store: ReaderStore) { self.store = store }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            guard frame.isMainFrame, frame.request.url?.isFileURL == true,
                  let window = webView.window else {
                completionHandler(false)
                return
            }
            let alert = NSAlert()
            alert.messageText = "請確認操作"
            alert.informativeText = message
            let cancel = alert.addButton(withTitle: "取消")
            cancel.keyEquivalent = "\r"
            let confirm = alert.addButton(withTitle: "確認")
            confirm.keyEquivalent = ""
            alert.beginSheetModal(for: window) { response in
                completionHandler(response == .alertSecondButtonReturn)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isReady = true
            if store.errorMessage?.hasPrefix("閱讀器：") == true {
                store.errorMessage = nil
            }
            pageHandler.updateCatalog(store.volumes)
            syncCatalogIfNeeded()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            reportWebViewError("頁面載入失敗：\(error.localizedDescription)")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            reportWebViewError("無法啟動頁面：\(error.localizedDescription)")
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            isReady = false
            displayedCatalogRevision = nil
            reportWebViewError("WebContent 子程序中止。請確認 App Sandbox 的 Outgoing Connections 權限，並查看 Xcode Console。")
        }

        private func reportWebViewError(_ message: String) {
            NSLog("MangaReaderMac WebKit: %@", message)
            store.errorMessage = "閱讀器：\(message)"
        }

        func syncCatalogIfNeeded() {
            guard isReady, let webView else { return }
            guard displayedCatalogRevision != store.catalogRevision else { return }
            displayedCatalogRevision = store.catalogRevision
            webView.callAsyncJavaScript("window.NativeBridge.setSources?.(sources)",
                                        arguments: ["sources": store.sourceDetails],
                                        in: nil, in: .page) { _ in }
            let payload: [[String: Any]] = store.volumes.map { volume in
                let override = store.metadataOverride(for: volume.id)
                var result: [String: Any] = [
                    "id": volume.id,
                    "title": volume.title,
                    "author": volume.author,
                    "series": volume.series,
                    "category": "未分類",
                    "pages": volume.pages.indices.map { "manga://page/\(volume.id)/\($0)" }
                ]
                for key in ["title", "author", "series", "category", "episode", "hidden"] {
                    if let value = override[key] { result[key] = value }
                }
                return result
            }
            guard let data = try? JSONSerialization.data(withJSONObject: payload),
                  let json = String(data: data, encoding: .utf8) else { return }
            webView.evaluateJavaScript("window.NativeBridge.setCatalog(\(json))") { _, error in
                if let error {
                    NSLog("Reader UI update failed: %@", error.localizedDescription)
                    Task { @MainActor in self.store.errorMessage = "閱讀器：Native Bridge 呼叫失敗：\(error.localizedDescription)" }
                }
            }
        }

        private func confirmNewManga(_ summary: String) -> Bool {
            let alert = NSAlert()
            alert.messageText = "要加入新漫畫嗎？"
            alert.informativeText = summary
            let cancel = alert.addButton(withTitle: "取消")
            cancel.keyEquivalent = "\u{1b}"
            alert.addButton(withTitle: "新增").keyEquivalent = "\r"
            return alert.runModal() == .alertSecondButtonReturn
        }

        private func sourceStatus(_ status: String) {
            webView?.callAsyncJavaScript("window.NativeBridge.sourceStatus(status)",
                                        arguments: ["status": status], in: nil, in: .page) { _ in }
        }

        private func backupStatus(_ status: String, busy: Bool = false) {
            webView?.callAsyncJavaScript("window.NativeBridge.backupStatus(status, busy)",
                                         arguments: ["status": status, "busy": busy],
                                         in: nil, in: .page) { _ in }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.isFileURL == true,
                  let body = message.body as? [String: Any],
                  let action = body["action"] as? String else { return }
            if action == "chooseFolder" || action == "chooseAuthorFolder" {
                Task { @MainActor in self.store.chooseAuthorFolder() }
            } else if action == "chooseLibraryRoot" {
                Task { @MainActor in self.store.chooseLibraryRoot() }
            } else if action == "refreshSource", let path = body["path"] as? String {
                Task { @MainActor in
                    self.sourceStatus(self.store.refreshSource(path: path, confirm: self.confirmNewManga))
                }
            } else if action == "changeSourceMode",
                      let path = body["path"] as? String,
                      let value = body["mode"] as? String,
                      let mode = LibraryScanMode(rawValue: value) {
                Task { @MainActor in self.sourceStatus(self.store.changeSourceMode(path: path, mode: mode)) }
            } else if action == "unlinkSource", let path = body["path"] as? String {
                Task { @MainActor in self.sourceStatus(self.store.unlinkSource(path: path)) }
            } else if action == "exportBackup", let shelf = body["shelf"] as? [String: Any] {
                Task { @MainActor in
                    let status = await self.store.exportBackup(shelf: shelf) {
                        self.backupStatus($0, busy: true)
                    }
                    self.backupStatus(status)
                }
            } else if action == "restoreBackup" {
                Task { @MainActor in
                    do {
                        guard let shelf = try self.store.restoreBackup() else {
                            self.backupStatus("已取消還原。")
                            return
                        }
                        self.webView?.callAsyncJavaScript("window.NativeBridge.restoreShelf(shelf)",
                                                           arguments: ["shelf": shelf], in: nil, in: .page) { result in
                            switch result {
                            case .success: self.backupStatus("已還原書櫃資料，並連結備份中的漫畫。")
                            case .failure(let error): self.backupStatus("書櫃設定還原失敗：\(error.localizedDescription)")
                            }
                        }
                    } catch {
                        self.backupStatus("還原失敗：\(error.localizedDescription)")
                    }
                }
            } else if action == "saveMetadata",
                      let id = body["id"] as? String,
                      let changes = body["changes"] as? [String: Any] {
                Task { @MainActor in self.store.saveMetadata(id: id, changes: changes) }
            }
        }
    }
}
