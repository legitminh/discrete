import SwiftUI

/// Shared by the SwiftUI rows and the native field placed in the first row.
enum PopupLayout {
    static let padding: CGFloat = 16
    static let sectionSpacing: CGFloat = 10
    static let titleHeight: CGFloat = 16
    static let contextHeight: CGFloat = 14
    static let rowHeight: CGFloat = 22
    static let rowSpacing: CGFloat = 8
    static let symbolWidth: CGFloat = 24
    static let symbolSpacing: CGFloat = 12

    static func rowsTop(hasContext: Bool) -> CGFloat {
        padding + titleHeight + sectionSpacing + (hasContext ? contextHeight + sectionSpacing : 0)
    }
}

/// Renders whatever content it's given, Raycast-style: the state's name
/// as a header (plus which configure screen, if any), then its rows below. Knows nothing about the graph,
/// modes, or what triggered it.
struct PopupContentView: View {
    let content: OverlayContent
    @ObservedObject var settings: UserSettings

    var body: some View {
        VStack(alignment: .leading, spacing: PopupLayout.sectionSpacing) {
            // The state's name exactly as typed; an empty name is a blank line.
            OverflowScrollingText(text: content.title.isEmpty ? " " : content.title,
                                  font: .systemFont(ofSize: 13, weight: .semibold),
                                  charactersPerSecond: settings.overflowScrollRate)
                .foregroundStyle(.white.opacity(0.6))
                .frame(height: PopupLayout.titleHeight)

            if let context = content.context {
                OverflowScrollingText(text: context, font: .systemFont(ofSize: 12),
                                      charactersPerSecond: settings.overflowScrollRate)
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(height: PopupLayout.contextHeight)
            }

            VStack(alignment: .leading, spacing: PopupLayout.rowSpacing) {
                // Identity is the row's position. A new identity per render would
                // rebuild every row, and restart its scrolling, on each update.
                ForEach(Array(content.rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: PopupLayout.symbolSpacing) {
                        Text(row.symbol)
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                            .frame(minWidth: PopupLayout.symbolWidth, alignment: .center)
                        if !row.isTextField {
                            OverflowScrollingText(text: row.label, font: .systemFont(ofSize: 14),
                                                  charactersPerSecond: settings.overflowScrollRate)
                        }
                        if let detail = row.detail {
                            OverflowScrollingText(text: detail, font: .systemFont(ofSize: 12),
                                                  charactersPerSecond: settings.overflowScrollRate,
                                                  truncationMode: .middle)
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        Spacer(minLength: 0)
                        if let preview = row.arrangementPreview {
                            WindowArrangementPreview(layout: preview)
                                .frame(width: 38, height: 24)
                        }
                    }
                    .frame(height: PopupLayout.rowHeight)
                    .opacity(row.isUnavailable ? 0.4 : 1)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(PopupLayout.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.1))
        )
    }
}

private struct WindowArrangementPreview: View {
    let layout: WindowArrangementLayout

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                RoundedRectangle(cornerRadius: 3)
                    .stroke(.white.opacity(0.48), lineWidth: 1)
                ForEach(Array(layout.unitFrames.enumerated()), id: \.offset) { index, frame in
                    let rect = CGRect(x: frame.minX * geometry.size.width,
                                      y: (1 - frame.maxY) * geometry.size.height,
                                      width: frame.width * geometry.size.width,
                                      height: frame.height * geometry.size.height)
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(index == 0 ? .white.opacity(0.62) : .white.opacity(0.24))
                        .overlay(RoundedRectangle(cornerRadius: 1.5).stroke(.black.opacity(0.75), lineWidth: 1))
                        .frame(width: max(1, rect.width - 1), height: max(1, rect.height - 1))
                        .position(x: rect.midX, y: rect.midY)
                }
            }
        }
        .accessibilityLabel(layout.name)
    }
}

#Preview {
    PopupContentView(content: OverlayContent(title: "root", context: nil, rows: [
        OverlayRow(symbol: "⌘", label: "configure"),
        OverlayRow(symbol: "c", label: "code"),
        OverlayRow(symbol: "m", label: "mail"),
        OverlayRow(symbol: "⇪", label: "exit discrete")
    ]), settings: UserSettings())
    .padding(40)
    .background(Color.gray)
}
