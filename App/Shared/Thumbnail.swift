import LightmillCore
import SwiftUI

/// A library grid cell: the photo with its current edit, plus rating, reject, labels, a
/// stack badge and, in apply mode, whether the photo has the tool's keyword/label/album.
struct Thumbnail: View {
    let photo: PhotoSummary
    var selected = false
    /// In apply mode, for a photo that already has what the tool applies: the chip to show.
    var applied: ApplyMark? = nil
    @Environment(Library.self) private var library
    @State private var image: CGImage?
    /// Neither the original nor a proxy could be had on this device.
    @State private var unavailable = false

    static let labelColors: [Color] = [.red, .yellow, .green, .blue, .purple]

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Rectangle().fill(.quaternary).aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    } else if unavailable {
                        Image(systemName: "icloud").font(.title2).foregroundStyle(.secondary)
                    }
                }
                .clipped()
                .opacity(photo.rejected ? 0.4 : 1)
            HStack(spacing: 3) {
                if photo.rejected {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .red)
                } else if photo.rating > 0 {
                    let marked = applied?.badge == .stars
                    Text(String(repeating: "★", count: photo.rating)).font(marked ? .caption.bold() : .caption2)
                        .foregroundStyle(marked ? applied!.tint : .white).shadow(radius: 2)
                }
                Spacer()
                ForEach(photo.colorLabels.sorted(), id: \.self) { l in
                    let marked = applied?.badge == .label(l)
                    Circle().fill(Self.labelColors[min(l, 4)]).frame(width: marked ? 14 : 8, height: marked ? 14 : 8)
                        .overlay { if marked { Circle().strokeBorder(.white, lineWidth: 2) } }
                }
            }
            .padding(6)
        }
        .overlay(alignment: .topTrailing) {
            if photo.stackSize > 1 {
                Label("\(photo.stackSize)", systemImage: "square.stack.fill")
                    .font(.caption2.bold()).labelStyle(.titleAndIcon)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(5)
                    .accessibilityLabel("Stack of \(photo.stackSize)")
            }
        }
        .overlay(alignment: .topLeading) {
            if let applied, applied.badge == nil {
                ApplyChip(mark: applied).padding(5).transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.25), value: applied)
        .overlay { if selected { RoundedRectangle(cornerRadius: 3).stroke(Color.accentColor, lineWidth: 3) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(selected ? .isSelected : [])
        // Again when the edit changes, or when the library says thumbnails may have (a
        // proxy made for a photo that showed its embedded preview).
        .task(id: ThumbnailKey(edit: library.edit(for: photo.id), revision: library.editsRevision)) {
            image = await library.thumbnail(for: photo.id)
            unavailable = image == nil
        }
    }

    var accessibilityText: String {
        var parts = [photo.info.filename]
        if photo.rejected { parts.append(String(localized: "rejected")) } else if photo.rating > 0 { parts.append(String(localized: "\(photo.rating) stars")) }
        parts += photo.colorLabels.sorted().map { library.labelTitle($0) }
        if let applied { parts.append(String(localized: "has \(applied.title)", comment: "The photo has the apply-mode tool's keyword, label, album…")) }
        return parts.formatted(.list(type: .and, width: .narrow))
    }
}

struct ThumbnailKey: Equatable {
    var edit: EditHistory
    var revision: Int
}

extension Thumbnail {
    /// A colour label's dot as an image menus keep in colour (they draw SF Symbols and
    /// SwiftUI colours in their own tint otherwise).
    static func labelSwatch(_ label: Int) -> Image {
        let color = labelColors[min(max(label, 0), 4)]
        #if os(iOS)
        return Image(uiImage: labelSwatchImage(label))
        #else
        let config = NSImage.SymbolConfiguration(paletteColors: [NSColor(color)])
        let image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) ?? NSImage()
        image.isTemplate = false
        return Image(nsImage: image)
        #endif
    }

    #if os(iOS)
    static func labelSwatchImage(_ label: Int) -> UIImage {
        (UIImage(systemName: "circle.fill") ?? UIImage())
            .withTintColor(UIColor(labelColors[min(max(label, 0), 4)]), renderingMode: .alwaysOriginal)
    }
    #endif
}
