import SwiftUI

struct PlaybackControlBar: View {
    @Binding var progress: Double
    let timeText: String
    let isPlaying: Bool
    let onToggle: () -> Void
    let onSeek: (Double) -> Void
    let isSeekEnabled: Bool
    @State private var isEditing = false
    @State private var draftProgress = 0.0

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onToggle) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 28)
            }
            .accessibilityLabel(isPlaying ? "Пауза" : "Воспроизвести")

            Slider(
                value: Binding(
                    get: { isEditing ? draftProgress : progress },
                    set: { draftProgress = $0 }
                ),
                in: 0...1,
                onEditingChanged: { editing in
                    if editing {
                        draftProgress = progress
                        isEditing = true
                    } else {
                        isEditing = false
                        onSeek(draftProgress)
                    }
                }
            )
            .disabled(!isSeekEnabled || timeText == "0:00 / 0:00")

            Text(timeText)
                .font(.caption.monospacedDigit())
                .lineLimit(1)
                .fixedSize()
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
        .padding(.bottom, 34)
    }
}

// MARK: - Картинка с зумом

/// Прокручиваемая картинка: щипок приближает к точке между пальцами, двойное касание — к месту касания,
/// приближенную картинку можно свободно двигать, листание медиа при этом не срабатывает.