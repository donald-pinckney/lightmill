import LightmillCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Under the photo in the editor: the photos around this one, to move through them while
/// editing, with reject at the left end and keep at the right (as culling: swipe left to
/// reject, right to keep). Culling has its own place; this is for the odd decision made
/// while editing.
struct EditorFilmstrip: View {
    /// The photos in order (the library, a search, an album…).
    let ids: [String]
    let current: String
    let go: (String) -> Void
    @Environment(Library.self) private var library

    var body: some View {
        let photo = library.photo(current)
        let rejected = photo?.rejected ?? false
        let rating = photo?.rating ?? 0
        let kept = !rejected && rating > 0
        HStack(spacing: 0) {
            flag(symbol: "xmark", on: rejected, tint: .red,
                 label: rejected ? "Rejected" : "Reject") {
                library.setRejected(!rejected, for: [current])
            }
            strip
            flag(symbol: "checkmark", on: kept, tint: .green,
                 label: kept ? (rating > 1 ? "Kept, \(rating) stars" : "Kept") : "Keep",
                 stars: kept && rating > 1 ? rating : nil) {
                // Keep gives a star if it has none (as culling does); tapping again takes
                // that one star back. More stars are left alone: the star menu sets them.
                if !kept { library.setRating(max(rating, 1), for: [current]) }
                else if rating == 1 { library.setRating(0, for: [current]) }
            }
        }
        .frame(height: Self.height)
    }

    static let height: CGFloat = 54

    var strip: some View {
        ScrollViewReader { scroller in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 3) {
                    ForEach(ids, id: \.self) { id in
                        StripCell(id: id, current: id == current)
                            .id(id)
                            .onTapGesture { if id != current { go(id) } }
                    }
                }
                .padding(.horizontal, 4)
            }
            .onAppear { scroller.scrollTo(current, anchor: .center) }
            .onChange(of: current) { _, id in withAnimation(.snappy) { scroller.scrollTo(id, anchor: .center) } }
        }
        .mask {
            // Fade the ends into the flag buttons.
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                                   .init(color: .black, location: 0.96), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
    }

    func flag(symbol: String, on: Bool, tint: Color, label: LocalizedStringResource, stars: Int? = nil,
              action: @escaping () -> Void) -> some View {
        Button {
            action()
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            #endif
        } label: {
            // Quiet even when set: the mark takes the colour, with a thin ring, rather than
            // a filled disc that reads as the screen's main action.
            ZStack {
                Circle().fill(Theme.raised)
                Circle().strokeBorder(tint.opacity(on ? 0.8 : 0), lineWidth: 1.5)
                Image(systemName: symbol).font(.system(size: 14, weight: .bold))
                    .foregroundStyle(on ? tint : Theme.inkTertiary)
            }
            .frame(width: 34, height: 34)
            .overlay(alignment: .bottom) {
                if let stars {
                    Text("\(stars)★").font(.system(size: 9, weight: .bold)).foregroundStyle(tint)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Theme.raised, in: Capsule())
                        .offset(y: 7)
                }
            }
            .frame(width: 52, height: Self.height)
            .contentShape(Rectangle())
            .animation(.snappy(duration: 0.2), value: on)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// One photo in the strip: its current edit, dimmed when rejected, with a dot when kept.
private struct StripCell: View {
    let id: String
    let current: Bool
    @Environment(Library.self) private var library
    @State private var image: CGImage?

    var body: some View {
        let photo = library.photo(id)
        let size: CGFloat = current ? 46 : 38
        RoundedRectangle(cornerRadius: 4).fill(Theme.raised)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .opacity(photo?.rejected == true ? 0.35 : 1)
            .overlay {
                if current { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.ink, lineWidth: 2) }
            }
            .overlay(alignment: .bottomTrailing) {
                if photo?.rejected == true {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.red)
                        .padding(3)
                } else if (photo?.rating ?? 0) > 0 {
                    Circle().fill(.green).frame(width: 6, height: 6).padding(3)
                }
            }
            .frame(height: EditorFilmstrip.height)
            .animation(.snappy(duration: 0.2), value: current)
            .accessibilityElement()
            .accessibilityLabel(photo?.info.filename ?? String(localized: "Photo"))
            .accessibilityAddTraits(current ? .isSelected : .isButton)
            .task(id: ThumbnailKey(edit: library.edit(for: id), revision: library.editsRevision)) {
                image = await library.thumbnail(for: id)
            }
    }
}
