import SwiftUI
#if os(iOS)
import UIKit
#endif

@main
struct LightmillApp: App {
    /// The library, or why it couldn't be opened.
    @State private var opened = Result { try LocalData.openLibrary() }
    #if os(macOS)
    @State private var updates = AppUpdates()
    #endif

    init() {
        #if os(iOS)
        Self.styleNavigationBars()
        #endif
    }

    var body: some Scene {
        #if os(macOS)
        WindowGroup {
            withLibrary { MacRootView() }
                .frame(minWidth: 900, minHeight: 600)
                .environment(updates)
                .task { if !LocalData.uiTesting { await updates.start() } }
        }
        .defaultSize(width: 1400, height: 900)
        .commands { LightmillCommands() }
        Settings {
            if case .success(let library) = opened {
                MacSettings().environment(library).environment(updates).preferredColorScheme(.dark).tint(Theme.accent)
            }
        }
        #else
        WindowGroup {
            withLibrary { LibraryView() }
        }
        #endif
    }

    @ViewBuilder
    func withLibrary(@ViewBuilder _ content: () -> some View) -> some View {
        switch opened {
        case .success(let library): window(content(), library)
        case .failure(let error): LibraryProblemView(error: error).preferredColorScheme(.dark).tint(Theme.accent)
        }
    }

    func window(_ content: some View, _ library: Library) -> some View {
        content
            .environment(library)
            // `@AppStorage`'s settings: a UI test's are its own.
            .defaultAppStorage(LocalData.defaults)
            .preferredColorScheme(.dark)
            .tint(Theme.accent)
            .task { if !LocalData.uiTesting { await library.cloud.start() } }
            // Email links and social sign-in come back as lightmill://auth-callback.
            .onOpenURL { url in _ = library.cloud.handle(url) }
            .alert("Lightmill", isPresented: Binding(get: { library.lastError != nil }, set: { if !$0 { library.lastError = nil } })) {
                Button("OK") { library.lastError = nil }
            } message: { Text(library.lastError ?? "") }
    }

    #if os(iOS)
    /// Serif screen titles in warm white, as in the rest of Lightmill's type.
    static func styleNavigationBars() {
        func serif(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            guard let descriptor = base.fontDescriptor.withDesign(.serif) else { return base }
            return UIFont(descriptor: descriptor, size: size)
        }
        let ink = UIColor(Theme.ink)
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = [.font: serif(34, .semibold), .foregroundColor: ink]
        bar.titleTextAttributes = [.font: serif(17, .semibold), .foregroundColor: ink]
    }
    #endif
}
