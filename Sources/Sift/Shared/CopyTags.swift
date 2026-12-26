import SwiftUI
import SiftCore

/// How a copy compares, as small ovals: "JPEG" "No location" "Smaller". Signs of the original are green.
struct CopyTags: View {
    let facts: [CopyFact]
    private static let good = Color(light: Color(rgb: 0x1B7A37), dark: .green)

    var body: some View {
        if !facts.isEmpty {
            PackedRows {
                ForEach(facts, id: \.text) { fact in
                    let color = fact.good ? Self.good : Color.secondary
                    Text(fact.text)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .foregroundStyle(color)
                        .background(color.opacity(0.15), in: Capsule())
                        .accessibilityHint(fact.help)
                        .help(fact.help)
                }
            }
        }
    }
}

/// Fills each line before starting another: an oval that doesn't fit goes further down, and a later, shorter one takes its place.
struct PackedRows: SwiftUI.Layout {
    var spacing: CGFloat = 4
    var centered = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = pack(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: centered ? proposal.width ?? rows.map(\.width).max() ?? 0 : rows.map(\.width).max() ?? 0,
                      height: rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        // Half a point of slack, so rounding can't change the lines that were measured to fit.
        for row in pack(subviews, width: bounds.width + 0.5) {
            var x = bounds.minX + (centered ? (bounds.width - row.width) / 2 : 0)
            for (i, size) in row.items {
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [(Int, CGSize)] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func pack(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        for i in subviews.indices {
            var size = subviews[i].sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            let n = rows.firstIndex { $0.width + spacing + size.width <= width } ?? rows.count
            if n == rows.count { rows.append(Row()) }
            rows[n].width += (rows[n].items.isEmpty ? 0 : spacing) + size.width
            rows[n].height = max(rows[n].height, size.height)
            rows[n].items.append((i, size))
        }
        return rows
    }
}
