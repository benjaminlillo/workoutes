import SwiftUI

struct TrainingControlButton: View {
    enum Kind { case pause, finish, previousBlock, advance }

    let kind: Kind
    let run: TrainingRun
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    #if os(watchOS)
    private let reservesLabelSpace = false
    #else
    private let reservesLabelSpace = true
    #endif

    private var appearance: (title: LocalizedStringKey, symbol: String, color: Color, enabled: Bool) {
        switch kind {
        case .pause:
            let paused = run.pausedAt != nil
            let gold = colorScheme == .light ? Color(red: 0.50, green: 0.32, blue: 0) : .yellow
            return (paused ? "Resume" : "Pause", paused ? "play.fill" : "pause.fill", gold, true)
        case .finish:
            return ("Finish", "xmark", .red, true)
        case .previousBlock:
            return ("Previous Block", "backward.end.fill", .primary, run.canReturnToPreviousBlock)
        case .advance:
            return (run.progress.stage == .series ? "Finish Series" : "Skip Rest",
                    "forward.end.fill", .primary, run.canAdvance)
        }
    }

    var body: some View {
        let style = appearance
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: style.symbol)
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(style.color)
                    .frame(width: 54, height: 54)
                    .background(style.color.opacity(0.18), in: .circle)
                Text(style.title)
                    .font(.caption.weight(.medium))
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: reservesLabelSpace)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!style.enabled)
        .opacity(style.enabled ? 1 : 0.35)
        .accessibilityLabel(Text(style.title))
    }
}

struct TrainingBumpButton: View {
    let action: () -> Void

    var body: some View {
        Button("Finish & Bump", systemImage: "arrow.up.right.circle", action: action)
            .buttonStyle(.bordered)
    }
}
