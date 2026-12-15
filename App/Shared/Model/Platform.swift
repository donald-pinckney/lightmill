import Foundation
import LightmillCore
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The few things that differ between iOS and macOS outside the views.
enum Platform {
    /// What the import pickers offer: photos by type, and raws the system has no type for
    /// (GoPro's .GPR) by their extension (#34).
    static let importTypes: [UTType] = [.rawImage, .image]
        + PhotoInfo.rawExtensions.sorted().compactMap { UTType(filenameExtension: $0) }.filter { !$0.conforms(to: .rawImage) }

    static var name: String {
        #if os(macOS)
        "macOS"
        #elseif os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
        #else
        "unknown"
        #endif
    }

    @MainActor static var deviceName: String {
        #if os(macOS)
        Host.current().localizedName ?? String(localized: "Mac")
        #elseif os(iOS)
        UIDevice.current.name
        #else
        "Device"
        #endif
    }

    /// How much brighter than SDR white this screen can show (EDR headroom), at most:
    /// above 1 on HDR screens (XDR, OLED iPhones). 1 on SDR screens.
    @MainActor static var hdrHeadroom: Float {
        #if os(macOS)
        Float(NSScreen.main?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1)
        #elseif os(iOS)
        Float(UIScreen.main.potentialEDRHeadroom)
        #else
        1
        #endif
    }

    /// Whether the screen can show HDR at all.
    @MainActor static var supportsHDR: Bool { hdrHeadroom > 1.05 }

    /// Long-lived access to a user-chosen file. On macOS (sandboxed) this needs an
    /// app-scoped security bookmark; on iOS a plain bookmark from a security-scoped URL.
    static func bookmark(for url: URL) throws -> Data {
        #if os(macOS)
        try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
    }

    static func resolve(bookmark: Data) throws -> URL {
        var stale = false
        #if os(macOS)
        return try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
        #else
        return try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
        #endif
    }

    /// Runs `body` with access to a user-chosen file.
    static func withAccess<T>(to url: URL, _ body: (URL) throws -> T) rethrows -> T {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try body(url)
    }

    static func withAccess<T>(to url: URL, _ body: (URL) async throws -> T) async rethrows -> T {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try await body(url)
    }
}
