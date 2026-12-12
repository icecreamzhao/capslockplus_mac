import AppKit

/// 菜单栏里的两行读数：上面一行小字标签（CPU / 内存），下面一行数值。
///
/// 为什么自己画而不是用 `button.title`：
/// NSStatusBarButton 只排一行文字，塞不下"标签在上、数值在下"，
/// 也没法让两列的标签正好压在两列的数值上方。
/// 这个视图盖在按钮上，自己画图标 + 两行文字，`hitTest` 返回 nil 让点击穿透到按钮。
final class StatusReadoutView: NSView {
    private enum Metrics {
        static let iconSizeBelowText: CGFloat = 13
        static let iconGap: CGFloat = 5
        static let columnGap: CGFloat = 8
        static let labelFont = NSFont.systemFont(ofSize: 7.5, weight: .medium)
        static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        static let capsFont = NSFont.systemFont(ofSize: 7.5, weight: .bold)
        static let hotspotWidth: CGFloat = 11
        static let labelHeight: CGFloat = 9
        static let valueHeight: CGFloat = 12
    }

    var glyph: NSImage? {
        didSet { needsDisplay = true }
    }

    private var capsOn = false
    private var cpuText = ""
    private var memText = ""
    private var downText = ""
    private var upText = ""
    private var powerText = ""
    private var hotspot = false

    override var isFlipped: Bool { true }

    /// 点击交给 NSStatusBarButton 处理，否则菜单打不开
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(caps: Bool, cpu: String, mem: String, down: String = "", up: String = "",
                power: String = "", hotspot: Bool = false) {
        guard caps != capsOn || cpu != cpuText || mem != memText
                || down != downText || up != upText || power != powerText
                || hotspot != self.hotspot else { return }
        capsOn = caps
        cpuText = cpu
        memText = mem
        downText = down
        upText = up
        powerText = power
        self.hotspot = hotspot
        needsDisplay = true
    }

    // MARK: - 布局

    private struct Column {
        let label: String
        let value: String
        let labelFont: NSFont
        let width: CGFloat
    }

    private func columns() -> [Column] {
        var result: [Column] = []
        // 列宽必须按"最宽可能值"预留：8% → 16% → 100% 位数变化时若跟着算宽度，
        // 列位置和整个状态栏长度都会变，看起来就是数字在跳。
        if !cpuText.isEmpty {
            result.append(Column(label: "CPU", value: cpuText, labelFont: Metrics.labelFont,
                                 width: columnWidth(label: "CPU", reserves: Self.percentReserve)))
        }
        if !memText.isEmpty {
            result.append(Column(label: "内存", value: memText, labelFont: Metrics.labelFont,
                                 width: columnWidth(label: "内存", reserves: Self.percentReserve)))
        }
        if !downText.isEmpty {
            result.append(Column(label: "下载", value: downText, labelFont: Metrics.labelFont,
                                 width: columnWidth(label: "下载", reserves: Self.rateReserve)))
        }
        if !upText.isEmpty {
            result.append(Column(label: "上传", value: upText, labelFont: Metrics.labelFont,
                                 width: columnWidth(label: "上传", reserves: Self.rateReserve)))
        }
        if !powerText.isEmpty {
            result.append(Column(label: "功耗", value: powerText, labelFont: Metrics.labelFont,
                                 width: columnWidth(label: "功耗", reserves: Self.powerReserve)))
        }
        return result
    }

    /// caps 区块宽度：永远按较宽的那个状态预留，否则 on/off 切换时整条状态栏会抖。
    private var capsBlockWidth: CGFloat {
        max(Metrics.iconSizeBelowText, textWidth("caps off", font: Metrics.capsFont))
    }

    /// 需要的总宽度：caps 区块 + 各列 + 列间距
    func requiredWidth() -> CGFloat {
        let list = columns()
        let columnsWidth = list.reduce(CGFloat(0)) { $0 + $1.width }
            + CGFloat(max(list.count - 1, 0)) * Metrics.columnGap
        let hotspotWidth = hotspot ? Metrics.hotspotWidth : 0
        let content = capsBlockWidth + Metrics.iconGap + hotspotWidth + columnsWidth
        return ceil(content + 6)          // 两侧各留 3pt，别贴着图标
    }

    struct DebugGeometry {
        let capsBlockWidth: CGFloat
        let capsText: NSRect
        let icon: NSRect
    }

    /// 给 `--status-readout-probe` 用：返回与 draw 同一套计算出的几何。
    func debugGeometry() -> DebugGeometry {
        let layout = capsLayout(in: bounds)
        return DebugGeometry(capsBlockWidth: layout.block.width,
                             capsText: layout.text,
                             icon: layout.icon)
    }

    private typealias CapsLayout = (block: NSRect, text: NSRect, icon: NSRect)

    /// 左侧 caps 区块：上行文字、下行图标，横向都居中于同一块宽度。
    private func capsLayout(in bounds: NSRect) -> CapsLayout {
        let blockHeight = Metrics.labelHeight + Metrics.valueHeight
        let top = max((bounds.height - blockHeight) / 2, 0)
        var x: CGFloat = 3
        if hotspot { x += Metrics.hotspotWidth }
        let width = capsBlockWidth
        let iconSize = Metrics.iconSizeBelowText
        let block = NSRect(x: x, y: top, width: width, height: blockHeight)
        let text = NSRect(x: x, y: top, width: width, height: Metrics.labelHeight)
        let icon = NSRect(x: x + (width - iconSize) / 2,
                          y: top + Metrics.labelHeight,
                          width: iconSize,
                          height: Metrics.valueHeight)
        return (block: block, text: text, icon: icon)
    }

    /// 列宽只看标签和最坏情况的数值样本，**不看当前值** ——
    /// 否则 8% → 16% → 100% 时列宽变化，整条状态栏会跟着抖。
    private func columnWidth(label: String, reserves: [String]) -> CGFloat {
        let labelWidth = textWidth(label, font: Metrics.labelFont)
        let valueWidth = reserves.map { textWidth($0, font: Metrics.valueFont) }.max() ?? 0
        return ceil(max(labelWidth, valueWidth))
    }

    private static let percentReserve = ["100%"]
    private static let rateReserve = ["999M", "1.0G", "9.9K"]
    private static let powerReserve = ["999W"]

    private func textWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        let height = bounds.height

        if hotspot, let wifi = NSImage(systemSymbolName: "wifi", accessibilityDescription: "热点") {
            let size: CGFloat = 9
            let rect = NSRect(x: 3, y: (height - size) / 2, width: size, height: size)
            let orange = wifi.withSymbolConfiguration(.init(paletteColors: [.systemOrange]))
            orange?.draw(in: rect)
        }

        let caps = capsLayout(in: bounds)
        draw(text: capsOn ? "caps on" : "caps off", font: Metrics.capsFont,
             color: capsOn ? .systemOrange : .secondaryLabelColor,
             rect: caps.text, alignment: .center)
        if let glyph {
            tinted(glyph).draw(in: caps.icon)
        }

        var x = caps.block.maxX + Metrics.iconGap
        for column in columns() {
            draw(text: column.label, font: column.labelFont, color: .secondaryLabelColor,
                 rect: NSRect(x: x, y: caps.block.minY, width: column.width,
                              height: Metrics.labelHeight),
                 alignment: .right)
            if !column.value.isEmpty {
                draw(text: column.value, font: Metrics.valueFont, color: .labelColor,
                     rect: NSRect(x: x, y: caps.block.minY + Metrics.labelHeight, width: column.width,
                                  height: Metrics.valueHeight), alignment: .right)
            }
            x += column.width + Metrics.columnGap
        }
    }

    private func draw(text: String, font: NSFont, color: NSColor, rect: NSRect,
                      alignment: NSTextAlignment = .left) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byClipping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        (text as NSString).draw(in: rect, withAttributes: attributes)
    }

    /// 模板图按菜单栏当前前景色重画（深色菜单栏变白，浅色变黑）
    private func tinted(_ image: NSImage) -> NSImage {
        guard image.isTemplate else { return image }
        return NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            NSColor.controlTextColor.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}
