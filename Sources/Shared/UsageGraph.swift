import AppKit

enum UsageSampling {
    static let interval: TimeInterval = 2
    static let capacity = 150   // 5 minutes
}

/// CPU and memory usage over time per process group.
/// CPU is in percent of one core (as in Activity Monitor), memory in bytes of footprint.
struct UsageHistory<Group: Hashable> {
    let groups: [Group]
    private var cpuSeries: [Group: [Double]] = [:]
    private var memorySeries: [Group: [Double]] = [:]
    private var previous: ProcessUsage<Group>?
    private var previousTime: UInt64 = 0

    init(groups: [Group]) { self.groups = groups }

    func cpu(_ group: Group) -> [Double] { cpuSeries[group] ?? [] }
    func memory(_ group: Group) -> [Double] { memorySeries[group] ?? [] }

    /// Adds a sample. CPU is computed from the CPU time used since the previous sample:
    /// processes that started in between count from zero; ones that exited are left out.
    mutating func add(_ usage: ProcessUsage<Group>) {
        let now = DispatchTime.now().uptimeNanoseconds
        defer { previous = usage; previousTime = now }
        for group in groups {
            Self.append(Double(usage[group].bytes), to: &memorySeries[group, default: []])
        }
        guard let previous, now > previousTime else { return }
        let elapsed = Double(now - previousTime)
        for group in groups {
            let before = previous[group].cpuTimes
            let used = usage[group].cpuTimes.reduce(0.0) { sum, entry in
                let start = before[entry.key] ?? 0
                return sum + (entry.value > start ? Double(entry.value - start) : 0)
            }
            Self.append(used / elapsed * 100, to: &cpuSeries[group, default: []])
        }
    }

    private static func append(_ value: Double, to values: inout [Double]) {
        values.append(value)
        if values.count > UsageSampling.capacity { values.removeFirst(values.count - UsageSampling.capacity) }
    }
}

/// Line graph of CPU or memory usage with a title above and a legend below, one
/// row per series with its latest value. Shown in pairs by `UsageGraphPairView`.
final class UsageGraphView: NSView {
    struct Series {
        let name: String
        let values: [Double]
        let color: NSColor
    }

    enum Unit {
        case percent   // CPU, in percent of one core
        case bytes     // memory
    }

    var series: [Series] = [] { didSet { needsDisplay = true } }
    let title: String
    let unit: Unit
    /// Space to the left and right of the plot.
    var leadingInset: CGFloat = 20
    var trailingInset: CGFloat = 20

    private static let titleHeight: CGFloat = 18
    private static let plotHeight: CGFloat = 56
    private static let rowHeight: CGFloat = 15

    /// The height for a graph with `rows` series.
    static func height(rows: Int) -> CGFloat { titleHeight + plotHeight + 4 + CGFloat(rows) * rowHeight + 4 }

    override var isFlipped: Bool { true }

    init(title: String, unit: Unit) {
        self.title = title
        self.unit = unit
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The top of the scale: the highest value shown, rounded up to a readable step.
    private func scaleTop(peak: Double) -> Double {
        let steps: [Double]
        switch unit {
        case .percent: steps = [5, 10, 25, 50, 100, 200, 400, 800, 1600]
        case .bytes: steps = [128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536].map { $0 * 1_048_576 }
        }
        return steps.first { $0 >= peak } ?? peak
    }

    private func format(_ value: Double) -> String {
        switch unit {
        case .percent:
            return "\(Int(value.rounded()))%"
        case .bytes:
            let f = ByteCountFormatter()
            f.countStyle = .memory
            f.allowedUnits = [.useMB, .useGB]
            return f.string(fromByteCount: Int64(value))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let plot = NSRect(x: leadingInset, y: Self.titleHeight,
                          width: bounds.width - leadingInset - trailingInset, height: Self.plotHeight)
        let smallFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize - 1, weight: .regular)

        NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ]).draw(at: NSPoint(x: plot.minX, y: 1))

        let top = max(scaleTop(peak: series.flatMap(\.values).max() ?? 0), 1)

        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: plot, xRadius: 4, yRadius: 4).fill()
        let grid = NSBezierPath()
        grid.move(to: NSPoint(x: plot.minX, y: plot.midY))
        grid.line(to: NSPoint(x: plot.maxX, y: plot.midY))
        grid.lineWidth = 0.5
        grid.setLineDash([2, 2], count: 2, phase: 0)
        NSColor.tertiaryLabelColor.setStroke()
        grid.stroke()
        NSAttributedString(string: format(top), attributes: [
            .font: smallFont, .foregroundColor: NSColor.secondaryLabelColor,
        ]).draw(at: NSPoint(x: plot.minX + 4, y: plot.minY + 2))

        // Newest sample at the right edge.
        let step = plot.width / CGFloat(UsageSampling.capacity - 1)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: plot, xRadius: 4, yRadius: 4).addClip()
        for s in series where s.values.count > 1 {
            let path = NSBezierPath()
            for (i, v) in s.values.enumerated() {
                let x = plot.maxX - CGFloat(s.values.count - 1 - i) * step
                let y = plot.maxY - 1 - CGFloat(v / top) * (plot.height - 2)
                i == 0 ? path.move(to: NSPoint(x: x, y: y)) : path.line(to: NSPoint(x: x, y: y))
            }
            path.lineWidth = 1.5
            path.lineJoinStyle = .round
            s.color.setStroke()
            path.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()

        // Legend: one row per series, the name on the left and its latest value on the right.
        let attributes: [NSAttributedString.Key: Any] = [.font: smallFont, .foregroundColor: NSColor.labelColor]
        for (row, s) in series.enumerated() {
            let y = plot.maxY + 4 + CGFloat(row) * Self.rowHeight
            s.color.setFill()
            NSBezierPath(ovalIn: NSRect(x: plot.minX, y: y + 4, width: 7, height: 7)).fill()
            let value = NSAttributedString(string: s.values.last.map(format) ?? "–", attributes: attributes)
            let valueWidth = value.size().width
            value.draw(at: NSPoint(x: plot.maxX - valueWidth, y: y))
            NSAttributedString(string: s.name, attributes: attributes).draw(
                with: NSRect(x: plot.minX + 11, y: y, width: max(plot.width - 11 - valueWidth - 6, 0), height: Self.rowHeight),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }
}

/// Two usage graphs side by side, half the menu's width each, as one menu item view.
/// `width` is the minimum; the view stretches to the width of the menu.
final class UsageGraphPairView: NSView, MenuGraphView {
    let left: UsageGraphView
    let right: UsageGraphView

    override var isFlipped: Bool { true }

    init(width: CGFloat, rows: Int, left: UsageGraphView, right: UsageGraphView) {
        self.left = left
        self.right = right
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: UsageGraphView.height(rows: rows)))
        // Menus widen item views with a flexible width to the menu's width.
        autoresizingMask = [.width]
        left.trailingInset = 8
        right.leadingInset = 8
        addSubview(left)
        addSubview(right)
        layoutGraphs()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layoutGraphs()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) { layoutGraphs() }

    private func layoutGraphs() {
        let half = (bounds.width / 2).rounded(.down)
        left.frame = NSRect(x: 0, y: 0, width: half, height: bounds.height)
        right.frame = NSRect(x: half, y: 0, width: bounds.width - half, height: bounds.height)
    }
}
