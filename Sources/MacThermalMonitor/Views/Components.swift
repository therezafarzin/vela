import SwiftUI
import Charts
import AppKit
import MTMCore

struct Card<Content: View>: View {
    let title: String; let icon: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title.uppercased(), systemImage: icon).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }
}

struct BigValue: View {
    let text: String; var color: Color = .primary
    var body: some View { Text(text).font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6) }
}

func loadColor(_ pct: Double) -> Color { pct < 60 ? .green : (pct < 85 ? .orange : .red) }

struct UsageBar: View {
    let fraction: Double; var tint: Color = .green
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(tint).frame(width: max(4, g.size.width * CGFloat(min(1, max(0, fraction)))))
            }
        }.frame(height: 6).accessibilityValue(Fmt.percent(fraction * 100))
    }
}

struct EmptyState: View {
    let icon: String; let title: String; var message: String = ""
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 34)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }
}

struct UnavailableNote: View {
    let reason: String
    var body: some View { Label(L(reason), systemImage: "questionmark.circle").font(.callout).foregroundStyle(.secondary) }
}

struct ChartSeries: Identifiable { let id: String; let color: Color; let points: [HistoryPoint] }

struct HistoryChart: View {
    let series: [ChartSeries]
    var yMax: Double? = nil
    var format: (Double) -> String = { Fmt.number($0, digits: 0) }
    var height: CGFloat = 110
    var body: some View {
        if series.allSatisfy({ $0.points.count < 2 }) {
            Text(L("Collecting data…")).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: height)
        } else {
            Chart {
                ForEach(series) { s in
                    ForEach(s.points) { p in
                        if series.count == 1 { AreaMark(x: .value("t", p.date), y: .value("v", p.value)).foregroundStyle(s.color.opacity(0.18)) }
                        LineMark(x: .value("t", p.date), y: .value("v", p.value), series: .value("s", s.id)).foregroundStyle(s.color)
                    }
                }
            }
            .chartYScale(domain: 0...(yMax ?? max(1, (series.flatMap { $0.points.map(\.value) }.max() ?? 1) * 1.15)))
            .chartYAxis { AxisMarks(position: .trailing) { v in AxisGridLine(); AxisValueLabel { if let d = v.as(Double.self) { Text(format(d)) } } } }
            .chartXAxis(.hidden)
            .frame(height: height)
        }
    }
}

struct RangePicker: View {
    @Binding var range: HistoryRange
    var body: some View {
        Picker("", selection: $range) {
            Text(L("1 min")).tag(HistoryRange.minute); Text(L("5 min")).tag(HistoryRange.fiveMinutes)
            Text(L("1 hour")).tag(HistoryRange.hour); Text(L("1 day")).tag(HistoryRange.day)
        }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 280)
    }
}

enum AppIcons {
    private static var cache: [String: NSImage] = [:]
    static func icon(appPath: String?, fallbackSymbol: Bool = true) -> NSImage {
        let key = appPath ?? "_exec"
        if let c = cache[key] { return c }
        let img: NSImage
        if let p = appPath { img = NSWorkspace.shared.icon(forFile: p) }
        else { img = NSWorkspace.shared.icon(for: .unixExecutable) }
        img.size = NSSize(width: 18, height: 18)
        cache[key] = img
        return img
    }
}
struct AppIconView: View {
    let path: String?
    var body: some View { Image(nsImage: AppIcons.icon(appPath: path)).resizable().frame(width: 18, height: 18) }
}

func revealInFinder(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
func copyToPasteboard(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }
func openActivityMonitor() { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")) }
func openSystemSettings(_ anchor: String) { if let u = URL(string: "x-apple.systempreferences:\(anchor)") { NSWorkspace.shared.open(u) } }
func fullDiskAccessSettings() { openSystemSettings("com.apple.preference.security?Privacy_AllFiles") }

struct Pill: View {
    let text: String; let color: Color
    var body: some View { Text(text).font(.caption2.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(color.opacity(0.18))).foregroundStyle(color) }
}
