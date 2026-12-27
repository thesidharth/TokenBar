import SwiftUI

@main
struct TokenBarApp: App {
    @StateObject private var store = UsageStore()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(store: store)
        } label: {
            Image(nsImage: store.menuBarImage)
                .renderingMode(.original)
        }
        .menuBarExtraStyle(.window)
    }
}
