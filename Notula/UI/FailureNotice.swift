import SwiftUI

/// An inline report of something that failed, with the button that fixes it.
///
/// Deliberately not an alert. Transcription and enhancement fail *after* the
/// meeting, often while the user is somewhere else entirely, and an alert that
/// gets dismissed on the way past takes the only explanation with it. This sits
/// with the meeting it belongs to until the retry succeeds.
struct FailureNotice: View {
    let title: String
    let detail: String
    let actionTitle: String
    /// Set while the retry is already running, or when it cannot succeed —
    /// missing audio, for instance.
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                // The endpoint's own words. "HTTP 402: insufficient credits"
                // tells the user whether retrying can possibly work; "something
                // went wrong" does not.
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            Button(actionTitle, action: action)
                .disabled(isDisabled)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(.orange.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.orange.opacity(0.3)))
    }
}
