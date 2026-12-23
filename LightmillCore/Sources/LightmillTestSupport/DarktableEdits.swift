import LightmillCore

/// For writing darktable's edits in tests, a history item at a time, as darktable does. The
/// apps edit graphs.
public extension EditHistory {
    /// An instance's settings, or the module's defaults if the edit has none.
    func settings<M: DarktableModule>(_ type: M.Type, multiPriority: Int32 = 0) -> M? {
        guard let item = current(ModuleInstanceID(operation: M.operation, multiPriority: multiPriority)) else { return M() }
        return try? M(darktable: item.params, version: item.moduleVersion)
    }

    mutating func update<M: DarktableModule>(_ module: M, multiPriority: Int32 = 0, enabled: Bool = true) {
        let id = ModuleInstanceID(operation: M.operation, multiPriority: multiPriority)
        record(module.historyItem(enabled: enabled, multiPriority: multiPriority, carryingOver: current(id)))
    }

    mutating func setEnabled(_ enabled: Bool, for id: ModuleInstanceID) {
        guard var item = current(id), item.enabled != enabled else { return }
        item.enabled = enabled
        record(item)
    }
}
