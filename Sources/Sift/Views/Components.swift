import SwiftUI

/// Spacing and shape tokens, so every screen lines up the same way.
enum Layout {
    static let pagePadding: CGFloat = 24
    static let sectionSpacing: CGFloat = 20
    static let cardRadius: CGFloat = 14
    static let cardPadding: CGFloat = 16
    static let gridSpacing: CGFloat = 12
}

/// iOS Settings-style coloured rounded-square icon.
struct IconTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 30

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(color.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}

/// Rounded, softly filled container (like an iOS inset grouped list).
struct CardBackground: ViewModifier {
    var padding: CGFloat = Layout.cardPadding
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous).strokeBorder(.separator.opacity(0.6)))
    }
}

extension View {
    func card(padding: CGFloat = Layout.cardPadding) -> some View { modifier(CardBackground(padding: padding)) }
}

/// Title block at the top of every screen.
struct PageHeader: View {
    let title: String
    let symbol: String
    let color: Color
    let subtitle: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            IconTile(symbol: symbol, color: color, size: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title.bold())
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

/// The row under a header: what's here on the left, what you can do on the right.
/// Falls back to two lines when the window is narrow, so nothing gets cut off.
struct ActionBar<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                leading.fixedSize()
                Spacer(minLength: 12)
                HStack(spacing: 8) { trailing }.fixedSize()
            }
            VStack(alignment: .leading, spacing: 10) {
                leading.fixedSize()
                HStack(spacing: 8) { trailing }.fixedSize()
            }
            VStack(alignment: .leading, spacing: 10) {
                leading.lineLimit(1)
                FlowLayout(spacing: 8) { trailing }
            }
        }
        // Always as wide as the cards below it, whichever layout fits.
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 12)
    }
}

/// "123 photos · 1.2 GB" in a consistent style.
struct StatLabel: View {
    let count: Int
    let unit: String
    var bytes: Int64 = 0

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(count.formatted()).font(.title3.weight(.semibold)).monospacedDigit()
            Text(unit).foregroundStyle(.secondary)
            if bytes > 0 {
                Text("·").foregroundStyle(.tertiary)
                Text(Format.bytes(bytes)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

/// Small coloured capsule label.
struct Tag: View {
    let text: String
    var symbol: String? = nil
    var color: Color = .accentColor

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(color.opacity(0.16), in: Capsule())
        .foregroundStyle(color)
    }
}

/// Screen scaffold: scrolling page with consistent padding.
struct Page<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) { content }
                .padding(Layout.pagePadding)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .spaceToPreview()
    }
}

/// Lays out small tags left to right, wrapping onto new lines.
struct FlowLayout: SwiftUI.Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for i in row.items {
                let size = Self.size(subviews[i], within: bounds.width)
                subviews[i].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    /// Natural size, but never wider than the row: a long label shortens instead of sticking out.
    private static func size(_ view: LayoutSubview, within width: CGFloat) -> CGSize {
        let natural = view.sizeThatFits(.unspecified)
        return natural.width <= width ? natural : CGSize(width: width, height: view.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
    }

    private struct Row { var items: [Int] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [], row = Row(), y: CGFloat = 0
        for i in subviews.indices {
            let size = Self.size(subviews[i], within: width)
            let needed = row.items.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.items.isEmpty {
                rows.append(row); y += row.height + spacing
                row = Row(y: y)
            }
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.items.append(i)
            row.height = max(row.height, size.height)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}
