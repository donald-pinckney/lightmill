import Foundation

/// Which darktable Lightmill's sidecars are written for.
///
/// darktable upgrades a module's settings from older versions when it reads them, but
/// can't read versions newer than its own: an edit Lightmill writes must use versions the
/// latest darktable *release* knows, even where Lightmill follows darktable's development
/// branch. Each module says which version that is (`DarktableModule.sidecarVersion`).
public enum DarktableRelease {
    /// The release `sidecarVersion`s are chosen for.
    public static let name = "darktable 5.6"
}

extension EditHistory {
    /// This edit as the latest darktable release reads it: modules Lightmill knows, at a
    /// version newer than their `sidecarVersion`, are written at that version. Everything
    /// else, including modules Lightmill doesn't implement, is kept byte for byte, except
    /// that a converted tone mapper (AgX) the user replaced in Lightmill is switched off.
    public func forDarktableRelease() -> EditHistory {
        var out = self
        out.items = items.map { item in
            guard let type = ModuleRegistry.type(for: item.operation), item.moduleVersion > type.sidecarVersion,
                  let module = try? ModuleRegistry.decode(item),
                  let blob = module.darktableBlob(version: type.sidecarVersion) else { return item }
            var older = item
            older.moduleVersion = type.sidecarVersion
            older.params = blob
            return older
        }
        // Tone mapping changed in Lightmill on an AgX edit: the sigmoid item has taken over
        // (ToneMappingConversion), so darktable must not apply AgX as well.
        if current(ModuleInstanceID(operation: SigmoidModule.operation)) != nil {
            for id in Set(items.prefix(end).map(\.instance)) where ToneMappingConversion.converted.contains(id.operation) {
                guard var original = out.current(id), original.enabled else { continue }
                original.enabled = false
                out.items.insert(original, at: out.end)
                out.end += 1
            }
        }
        return out
    }
}
