import os

/// The app's diagnostic log, in the system log under the subsystem "app.lightmill", so a
/// session on a device can be followed and its failures read afterwards:
///
///     log show --last 1h --info --predicate 'subsystem == "app.lightmill"'
///
/// Messages say what happened and how many; they never carry photo contents, and errors
/// are public so they're readable without a debugger attached.
enum Log {
    static let sync = Logger(subsystem: "app.lightmill", category: "sync")
    static let library = Logger(subsystem: "app.lightmill", category: "library")
    static let editor = Logger(subsystem: "app.lightmill", category: "editor")
    static let export = Logger(subsystem: "app.lightmill", category: "export")
}
