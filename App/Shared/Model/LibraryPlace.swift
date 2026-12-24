import Foundation

/// Where a library keeps its things on this device. The app's is `LocalData.place`; a test makes
/// one of its own, and can't get at the app's (`LocalData` isn't built into the tests).
struct LibraryPlace {
    /// The library itself.
    let support: URL
    let proxies: URL
    /// lensfun's database, as downloaded (it can always be downloaded again).
    let lensProfiles: URL
    /// Originals the app holds itself (copied out of Photos, or a UI test's photos).
    let ownedOriginals: URL
    /// Originals downloaded from the cloud.
    let downloadedOriginals: URL
    let defaults: UserDefaults
}
