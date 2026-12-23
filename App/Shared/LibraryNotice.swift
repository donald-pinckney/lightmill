import LightmillCore
import SwiftUI

/// The line at the top of the window while the library can't be changed because a newer
/// Lightmill has used it (`Library.isReadOnly`).
///
/// No `fixedSize` on its text: the Mac's split view asks its columns how small they can
/// be, and text that insists on its full height answers with a line per word. That made
/// the window's content 1,700 points tall, with everything pushed off its top.
struct NewerLibraryNotice: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "lock.fill").foregroundStyle(Theme.warning)
            VStack(alignment: .leading, spacing: 3) {
                Text("This library was last used by a newer version of Lightmill. You can look at your photos, but changes need the newer version.")
                    .foregroundStyle(Theme.ink)
                Link("Get the newer version", destination: UpdateCheck.downloadURL)
                    .foregroundStyle(Theme.accent)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairlineStrong).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }
}

extension View {
    /// This view under the notice, when the library is a newer version's. (That's settled
    /// when the library is opened, so the view never moves from one branch to the other.)
    @ViewBuilder
    func newerLibraryNotice(_ library: Library) -> some View {
        if library.isReadOnly {
            VStack(spacing: 0) {
                NewerLibraryNotice()
                self
            }
        } else {
            self
        }
    }
}

/// The window's content when the library couldn't be opened or upgraded.
struct LibraryProblemView: View {
    let error: Error

    var upgrading: Bool { if case StoreError.upgradeFailed = error { true } else { noRoom } }
    var noRoom: Bool { error as? StoreError == .noRoomToUpgrade }

    var body: some View {
        EmptyState(symbol: "exclamationmark.triangle",
                   title: upgrading ? "Your library couldn't be upgraded" : "Your library couldn't be opened",
                   message: noRoom
                       ? "There isn't enough free space on this device. Lightmill keeps a copy of your library before it upgrades it. Your photos and edits are still there, as they were before. Free up some space, then quit and open Lightmill again."
                       : upgrading
                       ? "Your photos and edits are still there, as they were before. Quit and open Lightmill again, and report the problem if it keeps happening."
                       : "Lightmill couldn't read the library on this device. Your original photos aren't touched. Quit and open Lightmill again, and report the problem if it keeps happening.") {
            Text(String(describing: error))
                .font(.caption).foregroundStyle(Theme.inkSecondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            Link("Report the Problem", destination: URL(string: "https://github.com/donald-pinckney/lightmill/issues")!)
                .buttonStyle(LightmillButtonStyle(.secondary))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas.ignoresSafeArea())
    }
}

extension View {
    /// Develop's controls: off and dimmed in a library that can't be changed.
    func editControls(_ library: Library) -> some View {
        disabled(library.isReadOnly).opacity(library.isReadOnly ? 0.5 : 1)
    }

    /// A context menu whose items all change the library, so they're off when it can't be.
    func changesMenu<Items: View>(_ library: Library, @ViewBuilder _ items: () -> Items) -> some View {
        let items = items()
        return contextMenu { Group { items }.disabled(library.isReadOnly) }
    }
}
