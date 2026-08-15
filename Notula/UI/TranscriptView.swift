import SwiftUI

/// The running transcript, with "me" and "them" visually distinct.
struct TranscriptView: View {
    let chunks: [TranscriptChunk]
    var autoScroll: Bool = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(chunks) { chunk in
                        row(chunk).id(chunk.id)
                    }
                }
                .padding(12)
            }
            .onChange(of: chunks.count) {
                guard autoScroll, let last = chunks.last else { return }
                withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private func row(_ chunk: TranscriptChunk) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(chunk.speaker ?? (chunk.source == .me ? "Me" : "Them"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(chunk.source == .me ? Color.accentColor : .secondary)
                Text(LiveContextBuffer.timestamp(chunk.startTime))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            Text(chunk.text)
                .textSelection(.enabled)
                // Interim results are dimmed so the user can tell what may still change.
                .opacity(chunk.isFinal ? 1 : 0.55)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
