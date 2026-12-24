import Foundation

/// Whether tests that repeat something go through all of it: with `LIGHTMILL_FULL_TESTS` set, as
/// before a release (`tools/check.sh --full`) and on GitHub (the Full tests workflow). Otherwise
/// they do a part, so that nobody waits for them every day.
public let fullTests = ProcessInfo.processInfo.environment["LIGHTMILL_FULL_TESTS"] != nil

/// How many of a test's random trials to run: all, or a quarter.
public func trials(_ all: Int) -> Int { fullTests ? all : (all + 3) / 4 }
