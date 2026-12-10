import os

/// The app's diagnostic log, in the system log under the subsystem "app.scenic", so a
/// session on a device can be followed and its failures read afterwards:
///
///     log show --last 1h --info --predicate 'subsystem == "app.scenic"'
///
/// Messages say what happened and how many; they never carry photo contents, and errors
/// are public so they're readable without a debugger attached.
enum Log {
    static let sync = Logger(subsystem: "app.scenic", category: "sync")
    static let library = Logger(subsystem: "app.scenic", category: "library")
    static let editor = Logger(subsystem: "app.scenic", category: "editor")
    static let export = Logger(subsystem: "app.scenic", category: "export")
}
