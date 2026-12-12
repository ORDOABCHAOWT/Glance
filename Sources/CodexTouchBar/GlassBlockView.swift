import AppKit
import CodexTouchBarCore
import QuartzCore

enum GlassAccent {
    case blue, purple, orange, green, red, teal, indigo, gray

    var color: NSColor {
        switch self {
        case .blue: return NSColor(srgbRed: 0.15, green: 0.55, blue: 1.00, alpha: 1)
        case .purple: return NSColor(srgbRed: 0.63, green: 0.37, blue: 1.00, alpha: 1)
        case .orange: return NSColor(srgbRed: 1.00, green: 0.57, blue: 0.18, alpha: 1)
        case .green: return NSColor(srgbRed: 0.20, green: 0.82, blue: 0.49, alpha: 1)
        case .red: return NSColor(srgbRed: 1.00, green: 0.30, blue: 0.36, alpha: 1)
        case .teal: return NSColor(srgbRed: 0.14, green: 0.78, blue: 0.76, alpha: 1)
        case .indigo: return NSColor(srgbRed: 0.36, green: 0.45, blue: 1.00, alpha: 1)
        case .gray: return NSColor(srgbRed: 0.50, green: 0.54, blue: 0.62, alpha: 1)
        }
    }

    static func forPhase(_ phase: TaskPhase) -> GlassAccent {
        switch phase {
        case .thinking: return .blue
        case .usingTool: return .purple
        case .waitingApproval, .waitingInput: return .orange
        case .completed: return .green
        case .failed: return .red
        case .idle: return .gray
        }
    }

    static func forAntigravity(_ level: AntigravityAccentLevel) -> GlassAccent {
        switch level {
        case .fiveHour: return .teal
        case .weekly: return .indigo
        case .other: return .blue
        case .low: return .orange
        case .critical: return .red
        }
    }
}

enum VisualVariant: Int {
    case native = 1
    case frosted = 2
    case balanced = 3
    case contrast = 4
    case minimal = 5

    static var current: VisualVariant = .balanced

    var tintAlpha: CGFloat {
        switch self {
        case .native: return 0.16
        case .frosted: return 0.27
        case .balanced: return 0.22
        case .contrast: return 0.36
        case .minimal: return 0.12
        }
    }

    var borderAlpha: CGFloat {
        switch self {
        case .native: return 0.42
        case .frosted: return 0.58
        case .balanced: return 0.50
        case .contrast: return 0.78
        case .minimal: return 0.32
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .native: return 6
        case .frosted: return 10
        case .balanced: return 8
        case .contrast: return 5
        case .minimal: return 7
        }
    }

    var textSize: CGFloat {
        self == .contrast ? 12 : 11.5
    }
}

/// A real AppKit button, rather than a gesture recognizer on a passive view.
/// This is important on the physical Touch Bar, where AppKit owns hit testing.
final class GlassBlockView: NSButton {
    var onTap: (() -> Void)? {
        didSet {
            target = self
            action = #selector(handleTap)
            toolTip = onTap == nil ? nil : "打开此任务"
            setAccessibilityRole(onTap == nil ? .group : .button)
        }
    }

    private let tintLayer = CALayer()
    private let borderLayer = CAShapeLayer()
    private var adaptiveCandidates: [String] = []
    private var adaptiveAccent: GlassAccent = .blue
    private var adaptiveDot = "● "
    private var appliedText: String?
    private var appliedAccent: GlassAccent?
    private var appliedDot: String?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        isBordered = false
        bezelStyle = .recessed
        focusRingType = .none
        refusesFirstResponder = true
        imagePosition = .noImage
        cell?.usesSingleLineMode = true
        cell?.wraps = false
        cell?.lineBreakMode = .byTruncatingTail
        cell?.truncatesLastVisibleLine = true
        cell?.alignment = .center
        // Trigger on touch-down so the physical Touch Bar's first tap is not
        // lost while AppKit waits for a mouse-up event.
        sendAction(on: [.leftMouseDown])
        layer?.cornerRadius = VisualVariant.current.cornerRadius
        layer?.masksToBounds = true
        layer?.addSublayer(tintLayer)

        borderLayer.fillColor = NSColor.clear.cgColor
        borderLayer.strokeColor = NSColor.white.withAlphaComponent(VisualVariant.current.borderAlpha).cgColor
        borderLayer.lineWidth = 0.9
        layer?.addSublayer(borderLayer)

        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([heightAnchor.constraint(equalToConstant: 30)])
        set(text: "Codex · 连接中", accent: .blue)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func handleTap() { onTap?() }

    func set(text: String, accent: GlassAccent, dot: String = "● ") {
        adaptiveCandidates = []
        apply(text: text, accent: accent, dot: dot)
    }

    func setAdaptive(candidates: [String], accent: GlassAccent, dot: String = "● ") {
        adaptiveCandidates = candidates
        adaptiveAccent = accent
        adaptiveDot = dot
        updateAdaptiveTitleIfNeeded()
    }

    private func updateAdaptiveTitleIfNeeded() {
        guard let fallback = adaptiveCandidates.last else { return }
        let chosen: String
        if bounds.width > 1 {
            let maxWidth = max(0, bounds.width - 6)
            chosen = adaptiveCandidates.first { Self.estimatedButtonWidth(text: $0, dot: adaptiveDot) <= maxWidth } ?? fallback
        } else {
            chosen = adaptiveCandidates[0]
        }
        apply(text: chosen, accent: adaptiveAccent, dot: adaptiveDot)
    }

    private func apply(text: String, accent: GlassAccent, dot: String) {
        guard appliedText != text || appliedAccent != accent || appliedDot != dot else { return }
        appliedText = text
        appliedAccent = accent
        appliedDot = dot
        let dotString = NSAttributedString(
            string: dot,
            attributes: [
                .foregroundColor: accent.color.withAlphaComponent(0.98),
                .font: NSFont.systemFont(ofSize: 10, weight: .bold),
            ]
        )
        let label = NSAttributedString(
            string: text,
            attributes: [
                .foregroundColor: NSColor.white,
                .font: NSFont.systemFont(ofSize: VisualVariant.current.textSize, weight: .semibold),
            ]
        )
        let title = NSMutableAttributedString()
        title.append(dotString)
        title.append(label)
        attributedTitle = title
        tintLayer.backgroundColor = accent.color.withAlphaComponent(VisualVariant.current.tintAlpha).cgColor
        needsDisplay = true
    }

    private static func estimatedButtonWidth(text: String, dot: String) -> CGFloat {
        let dotWidth = (dot as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10, weight: .bold)]).width
        let labelWidth = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: VisualVariant.current.textSize, weight: .semibold)]).width
        return ceil(dotWidth + labelWidth) + 5
    }

    private struct QuotaPair {
        let name: String
        let windows: [QuotaWindow?]
        let status: String
        let stale: Bool
        let compactName: Bool
    }
    private var pair: QuotaPair?

    func setPair(_ group: ModelQuotaGroup, stale: Bool, loading: Bool) {
        let windows = group.buckets.map {
            QuotaWindow(kind: $0.kind, usedPercent: 100 - $0.remainingPercent,
                        durationMinutes: $0.durationMinutes, resetsAt: $0.resetsAt)
        }
        setPair(QuotaPair(name: group.shortName, windows: windows,
                          status: stale ? "旧数据" : loading ? "更新中" : "剩余", stale: stale, compactName: false))
    }

    func setCodexQuotas(_ snapshot: DashboardSnapshot) {
        let windows = [QuotaKind.fiveHour, .weekly].map { kind in snapshot.quotas.first { $0.kind == kind } }
        let empty = windows.allSatisfy { $0 == nil }
        let failed = snapshot.quotaError != nil
        let stale = !empty && (failed || Date().timeIntervalSince(snapshot.refreshedAt ?? .distantPast) > 120)
        let status = empty ? (failed ? "重试" : "读取中") : stale ? "旧数据" : "剩余"
        setPair(QuotaPair(name: "Codex", windows: windows, status: status, stale: stale, compactName: true))
        var lines = ["Codex · " + status]
        for (i, window) in windows.enumerated() {
            let period = i == 0 ? "5小时" : "本周"
            guard let window else { lines.append(period + " 暂无数据"); continue }
            var text = period + "剩余 \(window.remainingPercent)%"
            if let reset = window.resetsAt {
                text += " · 重置 " + reset.formatted(date: .abbreviated, time: .shortened)
            }
            lines.append(text)
        }
        if let date = snapshot.refreshedAt { lines.append("更新于 " + date.formatted(date: .abbreviated, time: .standard)) }
        if let error = snapshot.quotaError { lines.append(error) }
        lines.append("点按刷新额度")
        toolTip = lines.joined(separator: "\n")
        setAccessibilityLabel(lines.joined(separator: "，"))
    }

    private func setPair(_ value: QuotaPair) {
        pair = value
        adaptiveCandidates = []
        title = ""
        tintLayer.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        borderLayer.strokeColor = NSColor.white.withAlphaComponent(0.16).cgColor
        needsDisplay = true
    }

    private func drawPair(_ pair: QuotaPair) {
        let width = bounds.width
        let nameWidth = pair.compactName ? 51 : min(108, max(min(width * 0.35, 72), width * 0.27))
        let cellWidth = (width - nameWidth) / 2
        let white = NSColor.white
        let muted = white.withAlphaComponent(0.76)
        func label(_ string: String, x: CGFloat, w: CGFloat, y: CGFloat, size: CGFloat,
                   color: NSColor, weight: NSFont.Weight = .medium) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            style.alignment = .center
            let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            (string as NSString).draw(in: NSRect(x: x, y: y, width: w, height: 18),
                                      withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        }
        let name = nameWidth < 62 && pair.name == "Claude/GPT" ? "C/GPT" : pair.name
        label(name, x: 2, w: nameWidth - 4, y: 1, size: nameWidth < 73 ? 10 : 11.5, color: white, weight: .bold)
        label(pair.status, x: 0, w: nameWidth, y: 16, size: 9.5,
              color: pair.stale ? .systemOrange : muted)
        for (index, window) in pair.windows.enumerated() {
            let value = window?.remainingPercent ?? 0
            let accent: NSColor = (value < 10 ? GlassAccent.red : value < 25 ? .orange : index == 0 ? .teal : .indigo).color
            let x = nameWidth + CGFloat(index) * cellWidth
            let narrow = cellWidth < 74
            let period = index == 0 ? (narrow ? "5h" : "5小时") : (narrow ? "周" : "本周")
            let number = window == nil ? "—" : value == 0 && !narrow ? "已用完" : "\(value)%"
            let timer = window?.resetsAt.flatMap { AntigravityUsageFormatter.countdown(until: $0, now: Date()) }
            let showTime = cellWidth >= 137 && value < 100 && timer != nil
            let core = showTime ? cellWidth - 52 : cellWidth
            let divider = core * (narrow ? 0.36 : 0.44)
            label(period, x: x, w: divider, y: 5, size: cellWidth < 56 ? 9 : narrow ? 10 : 11, color: muted)
            label(number, x: x + divider, w: core - divider, y: 3, size: cellWidth < 56 ? 9 : narrow ? 11 : 13,
                  color: window == nil ? muted : value < 10 ? .systemRed : value < 25 ? .systemOrange : white, weight: .bold)
            if showTime, let timer {
                label("↻" + timer, x: x + core, w: 52, y: 5, size: 10, color: muted)
            }
            var track = NSRect(x: x + 6, y: 23, width: max(0, cellWidth - 12), height: 3)
            white.withAlphaComponent(0.17).setFill()
            NSBezierPath(roundedRect: track, xRadius: 1.5, yRadius: 1.5).fill()
            track.size.width *= CGFloat(value) / 100
            if value > 0 {
                accent.setFill()
                NSBezierPath(roundedRect: track, xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if let pair {
            drawPair(pair)
        } else {
            super.draw(dirtyRect)
        }
        // Give the custom glass button the same clear press feedback as native buttons.
        tintLayer.opacity = isHighlighted ? 0.58 : 1
    }

    override func layout() {
        super.layout()
        tintLayer.frame = bounds
        borderLayer.frame = bounds
        borderLayer.path = CGPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            cornerWidth: VisualVariant.current.cornerRadius - 0.5,
            cornerHeight: VisualVariant.current.cornerRadius - 0.5,
            transform: nil
        )
        if !adaptiveCandidates.isEmpty {
            updateAdaptiveTitleIfNeeded()
        }
    }
}

/// Uses AppKit's native Touch Bar templates and button bezel.
final class MediaButtonView: NSButton {
    init(symbolName: String, label: String, target: AnyObject, action: Selector) {
        let image = Self.nativeImage(symbolName, label: label)
        super.init(frame: .zero)
        self.image = image
        self.target = target
        self.action = action
        translatesAutoresizingMaskIntoConstraints = false
        bezelStyle = .rounded
        isBordered = true
        focusRingType = .none
        refusesFirstResponder = true
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        toolTip = label
        setAccessibilityLabel(label)
        sendAction(on: [.leftMouseDown])
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 48),
            heightAnchor.constraint(equalToConstant: 30),
        ])
    }

    required init?(coder: NSCoder) { nil }

    private static func nativeImage(_ symbol: String, label: String) -> NSImage {
        let names: [String: NSImage.Name] = [
            "backward.fill": NSImage.touchBarSkipToStartTemplateName,
            "forward.fill": NSImage.touchBarSkipToEndTemplateName,
            "play.fill": NSImage.touchBarPlayTemplateName,
            "pause.fill": NSImage.touchBarPauseTemplateName,
            "playpause.fill": NSImage.touchBarPlayPauseTemplateName,
        ]
        return names[symbol].flatMap { NSImage(named: $0) }
            ?? NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            ?? NSImage()
    }

    func setSymbol(_ symbolName: String, label: String) {
        image = Self.nativeImage(symbolName, label: label)
        toolTip = label
        setAccessibilityLabel(label)
    }
}

final class DashboardStripView: NSView {
    var onTaskSelected: ((String) -> Void)?
    var onTaskRouteSelected: ((TaskRoute) -> Void)?
    var onRefreshRequested: ((TaskProvider) -> Void)?
    private let rootStack = NSStackView()
    private let leftMediaStack = NSStackView()
    private let statusStack = NSStackView()
    private let taskStack = NSStackView()
    private let quotaStack = NSStackView()
    private lazy var preferredQuotaWidth = quotaStack.widthAnchor.constraint(equalToConstant: 211)
    private var codexBlock: GlassBlockView?
    private let usageStack = NSStackView()
    private var snapshot = DashboardSnapshot()
    private var tickTimer: Timer?
    private var statusLayoutKey: [String]?
    private var taskBlocks: [GlassBlockView] = []
    var visibleTaskCount: Int { taskStack.isHidden ? 0 : taskBlocks.count }
    private var quotaBlocks: [QuotaKind: GlassBlockView] = [:]
    private var usageBlocks: [GlassBlockView] = []
    private var playPauseButton: MediaButtonView?
    private var playbackStateKnown = false
    private var playbackIsPlaying = false
    private var playbackReadGeneration: UInt64 = 0
    private var pendingPlaybackState: Bool?
    private var pendingPlaybackDeadline = Date.distantPast
    private var lastMediaCommandAt = Date.distantPast
    private var musicStateObserver: NSObjectProtocol?
    private var musicStateIsAuthoritative = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        musicStateObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.Music.playerInfo"),
            object: nil, queue: .main
        ) { [weak self] notification in
            guard let self,
                  let state = notification.userInfo?["Player State"] as? String,
                  ["Playing", "Paused", "Stopped"].contains(state) else { return }
            self.musicStateIsAuthoritative = true
            self.playbackReadGeneration &+= 1
            self.pendingPlaybackState = nil
            self.applyPlaybackState(known: true, playing: state == "Playing")
        }
        translatesAutoresizingMaskIntoConstraints = false
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.orientation = .horizontal
        rootStack.alignment = .centerY
        rootStack.spacing = 6
        rootStack.distribution = .fill

        leftMediaStack.orientation = .horizontal
        leftMediaStack.alignment = .centerY
        leftMediaStack.spacing = 4
        leftMediaStack.setContentHuggingPriority(.required, for: .horizontal)
        leftMediaStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        let mediaGroupWidth = leftMediaStack.widthAnchor.constraint(equalToConstant: 152)
        statusStack.orientation = .horizontal
        statusStack.alignment = .centerY
        statusStack.spacing = 5
        statusStack.distribution = .fill
        statusStack.detachesHiddenViews = true
        statusStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        taskStack.orientation = .horizontal
        taskStack.alignment = .centerY
        taskStack.spacing = 5
        taskStack.distribution = .fillEqually
        taskStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        taskStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        quotaStack.orientation = .horizontal
        quotaStack.alignment = .centerY
        quotaStack.spacing = 5
        quotaStack.distribution = .fill
        quotaStack.setContentHuggingPriority(.required, for: .horizontal)
        quotaStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        usageStack.orientation = .horizontal
        usageStack.alignment = .centerY
        usageStack.spacing = 5
        usageStack.distribution = .fillEqually
        usageStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        usageStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        usageStack.isHidden = true
        preferredQuotaWidth.priority = .defaultHigh
        // Use the native 13-inch Touch Bar width as a preferred size. The
        // constraint is intentionally high-but-breakable: on a narrower bar
        // AppKit must shrink the equal-fill status blocks instead of clipping
        // the rightmost one.
        let preferredStatusWidth = statusStack.widthAnchor.constraint(greaterThanOrEqualToConstant: 520)
        preferredStatusWidth.priority = .defaultHigh

        rootStack.addArrangedSubview(leftMediaStack)
        rootStack.addArrangedSubview(statusStack)
        statusStack.addArrangedSubview(taskStack)
        statusStack.addArrangedSubview(quotaStack)
        statusStack.addArrangedSubview(usageStack)
        addSubview(rootStack)

        let preferredStripWidth = widthAnchor.constraint(equalToConstant: 1000)
        preferredStripWidth.priority = .defaultLow
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            rootStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            mediaGroupWidth,
            preferredStripWidth,
            preferredStatusWidth,
            preferredQuotaWidth,
            heightAnchor.constraint(equalToConstant: 30),
        ])
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.rebuild()
            self?.refreshPlaybackState()
        }
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        // NSTouchBar sizes custom items from their intrinsic content size.
        // 1000 points fits the usable width of the 13-inch Touch Bar while
        // leaving AppKit enough room to compress task tabs on smaller bars.
        NSSize(width: 1000, height: 30)
    }

    func update(snapshot: DashboardSnapshot) {
        self.snapshot = snapshot
        rebuild()
    }

    private func rebuild() {
        // Keep the actual NSButton instances alive between timer ticks. Replacing
        // them every second can invalidate a touch that is already in progress.
        if leftMediaStack.arrangedSubviews.isEmpty {
            leftMediaStack.addArrangedSubview(MediaButtonView(
                symbolName: "backward.fill",
                label: "上一首",
                target: self,
                action: #selector(previousTrack)
            ))
            let playButton = MediaButtonView(
                symbolName: "playpause.fill",
                label: "播放或暂停",
                target: self,
                action: #selector(togglePlayPause)
            )
            playPauseButton = playButton
            leftMediaStack.addArrangedSubview(playButton)
            refreshPlaybackState()
            leftMediaStack.addArrangedSubview(MediaButtonView(
                symbolName: "forward.fill",
                label: "下一首",
                target: self,
                action: #selector(nextTrack)
            ))
        }

        if snapshot.provider == .antigravity {
            rebuildAntigravity()
            return
        }

        taskStack.isHidden = false
        quotaStack.isHidden = false
        usageStack.isHidden = true

        let visibleTasks = Array(snapshot.tasks.prefix(6))
        let needsClaudeAccess = snapshot.provider == .claude && snapshot.taskError?.contains("辅助功能") == true
        let layoutKey = [snapshot.provider.rawValue] + (visibleTasks.isEmpty ? [needsClaudeAccess ? "__access_required__" : "__waiting__"] : visibleTasks.map { "\($0.route.provider.rawValue)|\($0.route.identifier)|\($0.route.category.rawValue)|\($0.route.requiresAccessibility)|\($0.route.supported)" })
        if statusLayoutKey != layoutKey {
            [taskStack, quotaStack].forEach { stack in
                stack.arrangedSubviews.forEach { view in
                    stack.removeArrangedSubview(view)
                    view.removeFromSuperview()
                }
            }
            taskBlocks = []
            quotaBlocks = [:]

            if visibleTasks.isEmpty {
                let block = GlassBlockView()
                // Same idle text for both providers. A missing Accessibility grant only
                // hides Claude's sidebar chats (Code sessions come from the registry), so
                // it is explained in the tooltip and the status menu, not on the bar.
                block.set(text: "等待任务", accent: .gray)
                block.toolTip = needsClaudeAccess ? snapshot.taskError : nil
                taskStack.addArrangedSubview(block)
            } else {
                for task in visibleTasks {
                    let block = GlassBlockView()
                    block.onTap = { [weak self] in
                        if let onTaskRouteSelected = self?.onTaskRouteSelected {
                            onTaskRouteSelected(task.route)
                        } else {
                            self?.onTaskSelected?(task.sessionID)
                        }
                    }
                    taskBlocks.append(block)
                    taskStack.addArrangedSubview(block)
                }
            }
            codexBlock = nil
            if snapshot.provider == .codex {
                let block = GlassBlockView()
                block.onTap = { [weak self] in self?.onRefreshRequested?(.codex) }
                quotaStack.addArrangedSubview(block)
                codexBlock = block
                preferredQuotaWidth.constant = visibleTasks.count <= 3 ? 338 : 211
            } else {
                preferredQuotaWidth.constant = 211
                quotaBlocks[.fiveHour] = addQuotaBlock(kind: .fiveHour, accent: .teal)
                quotaBlocks[.weekly] = addQuotaBlock(kind: .weekly, accent: .indigo)
            }
            statusLayoutKey = layoutKey
        }

        for (task, block) in zip(visibleTasks, taskBlocks) {
            let elapsed = Self.elapsedString(since: task.startedAt)
            let compactTitle = String(task.title.prefix(80))
            // Sidebar rows have no reliable start time, so they show the title
            // only. Registry-backed Claude Code tasks time like Codex tasks.
            let text = task.route.requiresAccessibility ? compactTitle : "\(compactTitle) · \(Self.phaseGlyph(task.phase)) \(elapsed)"
            block.set(text: text, accent: .forPhase(task.phase))
            block.toolTip = "\(task.title)\n\(task.workspaceName) · \(task.phase.shortLabel) · 点按切换"
            block.setAccessibilityLabel(block.toolTip)
        }

        if let codexBlock {
            codexBlock.setCodexQuotas(snapshot)
            return
        }
        let quotaByKind = Dictionary(snapshot.quotas.map { ($0.kind, $0) }, uniquingKeysWith: { first, _ in first })
        updateQuotaBlock(quotaBlocks[.fiveHour], kind: .fiveHour, window: quotaByKind[.fiveHour], accent: .teal)
        updateQuotaBlock(quotaBlocks[.weekly], kind: .weekly, window: quotaByKind[.weekly], accent: .indigo)

    }

    @discardableResult
    private func addQuotaBlock(kind: QuotaKind, accent: GlassAccent) -> GlassBlockView {
        let block = GlassBlockView()
        let width = block.widthAnchor.constraint(equalToConstant: kind == .fiveHour ? 108 : 98)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([width])
        quotaStack.addArrangedSubview(block)
        updateQuotaBlock(block, kind: kind, window: nil, accent: accent)
        return block
    }

    private func updateQuotaBlock(_ block: GlassBlockView?, kind: QuotaKind, window: QuotaWindow?, accent: GlassAccent) {
        guard let block else { return }
        let prefix = kind == .fiveHour ? "5h" : "周"
        let isClaude = snapshot.provider == .claude
        let value = window.map { isClaude ? "\(prefix)余\($0.remainingPercent)%" : "\(prefix) \($0.remainingPercent)%" } ?? "\(prefix) …"
        let age = snapshot.refreshedAt.map { Date().timeIntervalSince($0) } ?? .infinity
        let isStale = isClaude && (snapshot.refreshError != nil || snapshot.quotaSource == "Claude 桌面历史" || age > 120)
        let suffix = isStale && window != nil ? "·旧" : ""
        block.set(text: value + suffix, accent: accent)
        block.onTap = isClaude ? { [weak self] in self?.onRefreshRequested?(.claude) } : nil
        var details = ["\(isClaude ? "Claude" : "Codex") · \(kind.label)剩余额度"]
        if let source = snapshot.quotaSource { details.append("来源：\(source)") }
        if let sampled = snapshot.refreshedAt { details.append("数据时间：\(sampled.formatted(date: .abbreviated, time: .standard))") }
        if let reset = window?.resetsAt { details.append("重置：\(reset.formatted(date: .abbreviated, time: .shortened))") }
        if let error = snapshot.refreshError ?? snapshot.quotaError { details.append(error) }
        if isStale { details.append("旧数据，可能已过期") }
        if isClaude { details.append("点按刷新用量") }
        block.toolTip = details.joined(separator: "\n")
        block.setAccessibilityLabel(([value + suffix] + details).joined(separator: " · "))
    }

    private func rebuildAntigravity() {
        taskStack.isHidden = true
        quotaStack.isHidden = true
        usageStack.isHidden = false

        let now = Date()
        let age = snapshot.refreshedAt.map { now.timeIntervalSince($0) } ?? .infinity
        let isStale = !snapshot.modelQuotas.isEmpty && (snapshot.refreshError != nil || age > AntigravityStore.staleInterval)
        let plan = AntigravityUsageFormatter.layout(for: snapshot.modelQuotas, now: now, stale: isStale)

        let layoutKey: [String]
        let requiredBlocks: Int
        if !plan.blocks.isEmpty {
            let paired = snapshot.modelQuotas.allSatisfy { $0.buckets.map(\.kind) == [.fiveHour, .weekly] }
            let modeKey = paired ? "pair" : plan.mode == .perBucket ? "bucket" : "group"
            let boundaryKey = plan.blocks.map { $0.isGroupEnd ? "1" : "0" }.joined()
            layoutKey = ["antigravity", modeKey, "\(plan.blocks.count)", boundaryKey]
            requiredBlocks = plan.blocks.count
        } else if snapshot.isLoadingQuotas {
            layoutKey = ["antigravity", "__loading__"]
            requiredBlocks = 1
        } else if snapshot.refreshError != nil {
            layoutKey = ["antigravity", "__error__"]
            requiredBlocks = 1
        } else {
            layoutKey = ["antigravity", "__idle__"]
            requiredBlocks = 1
        }

        if statusLayoutKey != layoutKey {
            usageStack.arrangedSubviews.forEach { view in
                usageStack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            usageBlocks = []
            let interactive = !(!plan.blocks.isEmpty ? false : snapshot.isLoadingQuotas)
            for index in 0..<requiredBlocks {
                let block = GlassBlockView()
                block.onTap = interactive ? { [weak self] in self?.onRefreshRequested?(.antigravity) } : nil
                usageBlocks.append(block)
                usageStack.addArrangedSubview(block)
                if !plan.blocks.isEmpty, plan.mode == .perBucket,
                   plan.blocks[index].isGroupEnd, index < requiredBlocks - 1 {
                    usageStack.setCustomSpacing(9, after: block)
                }
            }
            statusLayoutKey = layoutKey
        }

        if !plan.blocks.isEmpty {
            let dot = snapshot.isLoadingQuotas ? "◌ " : "● "
            for (spec, block) in zip(plan.blocks, usageBlocks) {
                if layoutKey[1] == "pair" {
                    block.setPair(snapshot.modelQuotas[spec.groupIndex], stale: isStale, loading: snapshot.isLoadingQuotas)
                } else {
                    block.setAdaptive(candidates: spec.candidates, accent: .forAntigravity(spec.level), dot: dot)
                }
                let tip = antigravityTooltip(for: spec, mode: plan.mode, isStale: isStale, now: now)
                if block.toolTip != tip { block.toolTip = tip }
                if block.accessibilityLabel() != spec.accessibilityText {
                    block.setAccessibilityLabel(spec.accessibilityText)
                }
            }
            return
        }

        guard let block = usageBlocks.first else { return }
        if snapshot.isLoadingQuotas {
            block.set(text: "正在读取 Antigravity 用量…", accent: .blue)
            let tip = "正在通过 Antigravity CLI 读取模型剩余额度…"
            if block.toolTip != tip { block.toolTip = tip }
            if block.accessibilityLabel() != "正在读取 Antigravity 用量" {
                block.setAccessibilityLabel("正在读取 Antigravity 用量")
            }
        } else if let error = snapshot.refreshError {
            let category = snapshot.refreshErrorCategory
            let text: String
            let accent: GlassAccent
            switch category {
            case "cli_missing":
                text = "未安装 agy CLI · 点按重试"
                accent = .orange
            case "unavailable":
                text = "Antigravity 用量暂不可用 · 点按重试"
                accent = .gray
            case "timeout":
                text = "读取 Antigravity 用量超时 · 点按重试"
                accent = .gray
            default:
                text = "Antigravity 用量读取失败 · 点按重试"
                accent = .gray
            }
            block.set(text: text, accent: accent)
            let tip = "\(error)\n点按重试"
            if block.toolTip != tip { block.toolTip = tip }
            let label = text.replacingOccurrences(of: " · ", with: "，")
            if block.accessibilityLabel() != label { block.setAccessibilityLabel(label) }
        } else {
            block.set(text: "Antigravity 用量 · 点按读取", accent: .gray)
            let tip = "Antigravity · 尚未读取用量\n点按立即读取"
            if block.toolTip != tip { block.toolTip = tip }
            let label = "Antigravity 用量，尚未读取，点按读取"
            if block.accessibilityLabel() != label { block.setAccessibilityLabel(label) }
        }
    }

    private func antigravityTooltip(for spec: AntigravityBlock, mode: AntigravityBlockMode, isStale: Bool, now: Date) -> String {
        guard spec.groupIndex < snapshot.modelQuotas.count else { return "Antigravity 剩余额度\n点按刷新用量" }
        let group = snapshot.modelQuotas[spec.groupIndex]
        var lines: [String] = []
        if mode == .perBucket, let bucketIndex = spec.bucketIndex, bucketIndex < group.buckets.count {
            let bucket = group.buckets[bucketIndex]
            lines.append("Antigravity · \(group.name) · \(bucket.kind.label)剩余额度")
            lines.append(antigravityBucketDetail(bucket, includeWindowLabel: false, now: now))
        } else {
            lines.append("Antigravity · \(group.name) 剩余额度")
            for bucket in group.buckets {
                lines.append(antigravityBucketDetail(bucket, includeWindowLabel: true, now: now))
            }
        }
        if let summary = group.modelsSummary, !summary.isEmpty {
            lines.append("包含模型：\(summary)")
        }
        if let source = snapshot.quotaSource {
            lines.append("来源：\(source)")
        }
        if let sampled = snapshot.refreshedAt {
            lines.append("数据时间：\(sampled.formatted(date: .abbreviated, time: .standard))")
        }
        if let error = snapshot.refreshError ?? snapshot.quotaError {
            lines.append(error)
        }
        if isStale {
            lines.append("旧数据，可能已过期")
        }
        lines.append("点按刷新用量")
        return lines.joined(separator: "\n")
    }

    private func antigravityBucketDetail(_ bucket: ModelQuotaBucket, includeWindowLabel: Bool, now: Date) -> String {
        let prefix = includeWindowLabel ? "\(bucket.kind.label)：剩余 \(bucket.remainingPercent)%" : "剩余 \(bucket.remainingPercent)%"
        guard let reset = bucket.resetsAt else { return "\(prefix) · 尚未开始计时" }
        let formatted = reset.formatted(date: .abbreviated, time: .shortened)
        if let countdown = AntigravityUsageFormatter.countdown(until: reset, now: now) {
            return "\(prefix) · 重置：\(formatted)（约 \(countdown) 后）"
        }
        return "\(prefix) · 重置：\(formatted)"
    }

    @objc private func previousTrack() {
        guard beginMediaCommand() else { return }
        _ = MediaController.send(.previousTrack)
    }
    @objc private func togglePlayPause() {
        guard beginMediaCommand() else { return }
        let expectedState = !playbackIsPlaying
        beginPendingPlaybackState(expectedState)
        // CTBSendMediaCommand already uses the system MediaRemote path and
        // its controller fallback. Sending a second toggle after an ambiguous
        // return value can immediately undo a command that did reach the
        // player, leaving both playback and the icon in the original state.
        _ = MediaController.send(.togglePlayPause)
    }
    @objc private func nextTrack() {
        guard beginMediaCommand() else { return }
        _ = MediaController.send(.nextTrack)
    }

    private func beginMediaCommand() -> Bool {
        let now = Date()
        guard now.timeIntervalSince(lastMediaCommandAt) >= 0.18 else { return false }
        lastMediaCommandAt = now
        return true
    }

    private func beginPendingPlaybackState(_ playing: Bool) {
        pendingPlaybackState = playing
        pendingPlaybackDeadline = Date().addingTimeInterval(3)
        applyPlaybackState(known: true, playing: playing)

        for delay in [0.35, 0.9, 1.8, 3.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.refreshPlaybackState()
            }
        }
    }

    private func refreshPlaybackState() {
        if musicStateIsAuthoritative {
            if NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty {
                musicStateIsAuthoritative = false
            } else {
                return
            }
        }
        playbackReadGeneration &+= 1
        let generation = playbackReadGeneration
        MediaController.readPlaybackState { [weak self] known, playing in
            guard let self, generation == self.playbackReadGeneration else { return }
            if let expected = self.pendingPlaybackState {
                if known, playing == expected {
                    self.pendingPlaybackState = nil
                } else if Date() < self.pendingPlaybackDeadline {
                    return
                } else {
                    self.pendingPlaybackState = nil
                }
            }
            self.applyPlaybackState(known: known, playing: playing)
        }
    }

    private func applyPlaybackState(known: Bool, playing: Bool) {
        guard known || !playbackStateKnown else { return }
        playbackStateKnown = known
        playbackIsPlaying = known && playing
        let symbol = known ? (playing ? "pause.fill" : "play.fill") : "playpause.fill"
        let label = known
            ? (playing ? "暂停（正在播放）" : "播放（已暂停）")
            : "播放或暂停（状态不可用）"
        playPauseButton?.setSymbol(symbol, label: label)
    }

    private static func elapsedString(since start: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(start)))
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return String(format: "%d:%02d", seconds / 60, seconds % 60) }
        return String(format: "%dh%02d", seconds / 3600, (seconds % 3600) / 60)
    }

    private static func phaseGlyph(_ phase: TaskPhase) -> String {
        switch phase {
        case .thinking: return "思"
        case .usingTool: return "工"
        case .waitingApproval: return "批"
        case .waitingInput: return "等"
        case .completed: return "成"
        case .failed: return "错"
        case .idle: return "闲"
        }
    }
}
