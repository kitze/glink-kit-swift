import SwiftUI

struct GlinkDateLabel: View {
    let date: Date

    var body: some View {
        let fullDate = date.formatted(date: .long, time: .shortened)
        TimelineView(.everyMinute) { _ in
            Text(GlinkDateFormatter.humanDate(date))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .accessibilityLabel(fullDate)
                #if os(macOS)
                .help(fullDate)
                #endif
        }
    }
}
