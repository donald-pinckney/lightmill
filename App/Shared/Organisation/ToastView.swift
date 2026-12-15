import SwiftUI

/// The message after an organising action ("Added 12 photos to “Iceland”"), with Undo.
/// Goes away after a few seconds; a warning (an import that left raws out) stays longer,
/// with a button to close it.
struct ToastOverlay: ViewModifier {
    @Environment(Library.self) private var library

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if library.importsPending > 0 {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Importing \(library.importsPending) photos…")
                }
                .font(.callout)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(radius: 6, y: 2)
                .padding(.bottom, 70)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .combine)
            } else if let toast = library.toast {
                HStack(spacing: 12) {
                    Text(toast.message).lineLimit(2)
                    if toast.undoable && library.undoName != nil {
                        Button("Undo") { library.toast = nil; library.undo() }.bold()
                    }
                    if toast.warning {
                        Button { withAnimation { library.toast = nil } } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Close")
                            .accessibilityLabel("Close")
                    }
                }
                .font(.callout)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(radius: 6, y: 2)
                .padding(.bottom, 70)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: toast.id) {
                    try? await Task.sleep(for: .seconds(toast.duration))
                    if library.toast?.id == toast.id { withAnimation { library.toast = nil } }
                }
                .accessibilityAddTraits(.isStaticText)
            }
        }
        .animation(.snappy, value: library.toast)
        .animation(.snappy, value: library.importsPending > 0)
    }
}

extension View {
    func toasts() -> some View { modifier(ToastOverlay()) }
}
