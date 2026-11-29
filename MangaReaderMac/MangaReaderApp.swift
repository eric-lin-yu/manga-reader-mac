import SwiftUI

@main
struct MangaReaderApp: App {
    @StateObject private var store = ReaderStore()

    var body: some Scene {
        WindowGroup("漫畫瀏覽器") {
            ReaderWebView(store: store)
                .frame(minWidth: 900, minHeight: 600)
                .onAppear { store.restoreSources() }
                .overlay(alignment: .bottom) {
                    if let message = store.errorMessage {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.white)
                            .padding(12)
                            .background(.red.opacity(0.9), in: RoundedRectangle(cornerRadius: 10))
                            .padding()
                    }
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) { }
        }
    }
}

