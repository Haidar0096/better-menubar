import SwiftUI

/// The small popup that says why nothing happened: the bar is only swapped when there
/// is something hidden to show.
struct PopupContentView: View {
    let message: String

    var body: some View {
        Text(message)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .fixedSize()
    }
}
