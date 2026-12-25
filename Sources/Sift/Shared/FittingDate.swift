import SwiftUI

/// A photo's date and time that shortens itself instead of being cut off when the tile is narrow or the text is large.
struct FittingDate: View {
    let date: Date?

    var body: some View {
        if let date {
            ViewThatFits(in: .horizontal) {
                Text(date.formatted(date: .abbreviated, time: .shortened))
                Text(date.formatted(date: .numeric, time: .shortened))
                Text(date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                Text(date.formatted(date: .numeric, time: .omitted))
            }
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(date.formatted(date: .abbreviated, time: .shortened))
        } else {
            Text("No date").lineLimit(1)
        }
    }
}
