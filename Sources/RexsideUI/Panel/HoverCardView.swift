import SwiftUI
import RexsideCore

/// The detail card beside the panel, laid out like Rex's activity popover: the tab's title and session,
/// then a line per program with its glyph, title and a state badge in the state's color, the message (or
/// the last lines on its screen) and the directory. Drawn on the panel's chrome.
struct HoverCardView: View {
    let content: HoverCardContent

    static let width: CGFloat = 280
    static let radius: CGFloat = 12

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Text(content.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(2)
            Text(content.session)
                .font(Theme.detailFont)
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .padding(.top, 2)
            ForEach(Array(content.programs.enumerated()), id: \.offset) { i, p in
                ProgramLine(program: p).padding(.top, i == 0 ? 10 : 8)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 11)
        .frame(width: Self.width, alignment: .leading)
        .clipShape(shape)
        .modifier(RexChromeBackground(shape: shape))
        .environment(\.colorScheme, Theme.isDark ? .dark : .light)
    }
}

private struct ProgramLine: View {
    let program: HoverCardContent.Program

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            AgentIcon(kind: program.icon)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(program.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                    if let state = program.state { StateBadge(state: state) }
                }
                .frame(minHeight: 16)
                if let message = program.message {
                    Text(message)
                        .font(Theme.detailFont)
                        .foregroundStyle(program.state == .blocked ? Theme.blocked : Theme.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !program.lines.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(program.lines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(Theme.secondary)
                                .lineLimit(1).truncationMode(.tail)
                        }
                    }
                    .padding(.top, 1)
                }
                if let path = program.path {
                    Text(path)
                        .font(Theme.detailFont)
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
}

/// "Failed", "Blocked", …: the state's color on a faint wash of it, like Rex's popover badge.
private struct StateBadge: View {
    let state: AgentState

    var body: some View {
        let color = Theme.color(state)
        Text(HoverCardContent.badge(state))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(Theme.isDark ? 0.18 : 0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .fixedSize()
    }
}
