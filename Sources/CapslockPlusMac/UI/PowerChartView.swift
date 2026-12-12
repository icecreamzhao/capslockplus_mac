import AppKit

/// 系统窗口里的功耗折线：最近 60 个样本，不画刻度文字。
///
/// 纵轴自适应到过去样本最大值并向上取整到 1W；空数据时画一条灰色基线占位，
/// 不让这一行凭空消失。
final class PowerChartView: NSView {
    static let capacity = 60

    var values: [Double] = [] {
        didSet {
            if values.count > Self.capacity {
                values = Array(values.suffix(Self.capacity))
            }
            recomputeMax()
            updateToolTip()
            needsDisplay = true
        }
    }

    private(set) var maxValue: Double = 1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    private func recomputeMax() {
        let peak = values.max() ?? 0
        // 留 15% 余量再向上取整：峰顶贴着上边缘看不出高低，视觉上像被裁切
        maxValue = max(ceil(peak * 1.15), 1)
    }

    private func updateToolTip() {
        guard let latest = values.last, let peak = values.max() else {
            toolTip = "功耗：暂无数据"
            return
        }
        toolTip = String(format: "最新 %.2f W · 最高 %.2f W · %d 个样本",
                         latest, peak, values.count)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        guard rect.width > 0, rect.height > 0 else { return }

        guard !values.isEmpty else {
            NSColor.tertiaryLabelColor.setStroke()
            let line = NSBezierPath()
            line.move(to: NSPoint(x: rect.minX, y: rect.midY))
            line.line(to: NSPoint(x: rect.maxX, y: rect.midY))
            line.lineWidth = 1
            line.stroke()
            return
        }

        let count = values.count
        let stepX = count > 1 ? rect.width / CGFloat(count - 1) : 0
        func point(at index: Int) -> NSPoint {
            let fraction = min(max(values[index] / maxValue, 0), 1)
            return NSPoint(x: rect.minX + CGFloat(index) * stepX,
                           y: rect.minY + rect.height * CGFloat(fraction))
        }

        let fill = NSBezierPath()
        fill.move(to: NSPoint(x: rect.minX, y: rect.minY))
        fill.line(to: point(at: 0))
        if count > 1 {
            for index in 1..<count {
                fill.line(to: point(at: index))
            }
        }
        fill.line(to: NSPoint(x: rect.maxX, y: rect.minY))
        fill.close()

        if let gradient = NSGradient(starting: NSColor.systemOrange.withAlphaComponent(0.30),
                                     ending: NSColor.systemOrange.withAlphaComponent(0.02)) {
            gradient.draw(in: fill, angle: 90)
        }

        if count > 1 {
            let line = NSBezierPath()
            line.move(to: point(at: 0))
            for index in 1..<count {
                line.line(to: point(at: index))
            }
            line.lineWidth = 1.5
            line.lineJoinStyle = .round
            line.lineCapStyle = .round
            NSColor.systemOrange.setStroke()
            line.stroke()
        } else {
            let dot = point(at: 0)
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: NSRect(x: dot.x - 1.5, y: dot.y - 1.5,
                                        width: 3, height: 3)).fill()
        }

        // 极简基线
        NSColor.separatorColor.setStroke()
        let baseline = NSBezierPath()
        baseline.move(to: NSPoint(x: rect.minX, y: rect.minY))
        baseline.line(to: NSPoint(x: rect.maxX, y: rect.minY))
        baseline.lineWidth = 1
        baseline.stroke()
    }
}
