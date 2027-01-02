import UIKit

// MARK: - Blueprint & Schematic Backdrop

/// Architectural blueprint and schematic-trace backdrop for the iOS 18+ / 27+ document launch screen.
/// Adapts seamlessly between deep midnight-blueprint (Dark Mode) and crisp drafting-paper (Light Mode),
/// with precision major/minor grids, 45° chamfered PCB traces, solder pads, and softly glowing signal nodes.
final class LaunchBlueprintBackgroundView: UIView {
    private let baseGradientLayer = CAGradientLayer()
    private let heroSpotlightLayer = CAGradientLayer()

    private let blueprintContainerLayer = CALayer()
    private let blueprintMaskLayer = CAGradientLayer()
    private let minorGridLayer = CAShapeLayer()
    private let majorGridLayer = CAShapeLayer()
    private let traceLayer = CAShapeLayer()
    private let padFillLayer = CAShapeLayer()
    private let padRingLayer = CAShapeLayer()
    private let nodeGlowLayer = CAShapeLayer()
    private let nodeCoreLayer = CAShapeLayer()

    private let vignetteLayer = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false

        layer.addSublayer(baseGradientLayer)
        layer.addSublayer(heroSpotlightLayer)

        blueprintContainerLayer.addSublayer(minorGridLayer)
        blueprintContainerLayer.addSublayer(majorGridLayer)
        blueprintContainerLayer.addSublayer(traceLayer)
        blueprintContainerLayer.addSublayer(padFillLayer)
        blueprintContainerLayer.addSublayer(padRingLayer)
        blueprintContainerLayer.addSublayer(nodeGlowLayer)
        blueprintContainerLayer.addSublayer(nodeCoreLayer)
        blueprintContainerLayer.mask = blueprintMaskLayer
        layer.addSublayer(blueprintContainerLayer)

        layer.addSublayer(vignetteLayer)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: LaunchBlueprintBackgroundView, _) in
            self.applyAppearance()
        }
        applyAppearance()
        configureAmbientNodePulse()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        baseGradientLayer.frame = bounds
        heroSpotlightLayer.frame = bounds
        blueprintContainerLayer.frame = bounds
        blueprintMaskLayer.frame = bounds
        minorGridLayer.frame = bounds
        majorGridLayer.frame = bounds
        traceLayer.frame = bounds
        padFillLayer.frame = bounds
        padRingLayer.frame = bounds
        nodeGlowLayer.frame = bounds
        nodeCoreLayer.frame = bounds
        vignetteLayer.frame = bounds

        rebuildGridAndTraces()

        CATransaction.commit()
    }

    private func applyAppearance() {
        let isDark = traitCollection.userInterfaceStyle == .dark

        if isDark {
            baseGradientLayer.colors = [
                UIColor(red: 0.035, green: 0.062, blue: 0.118, alpha: 1).cgColor,
                UIColor(red: 0.052, green: 0.088, blue: 0.160, alpha: 1).cgColor,
                UIColor(red: 0.028, green: 0.044, blue: 0.086, alpha: 1).cgColor
            ]
            heroSpotlightLayer.colors = [
                UIColor(red: 0.00, green: 0.478, blue: 1.00, alpha: 0.22).cgColor,
                UIColor(red: 0.12, green: 0.42, blue: 0.96, alpha: 0.08).cgColor,
                UIColor.clear.cgColor
            ]
            minorGridLayer.strokeColor = UIColor(red: 0.36, green: 0.66, blue: 1.0, alpha: 0.075).cgColor
            majorGridLayer.strokeColor = UIColor(red: 0.44, green: 0.74, blue: 1.0, alpha: 0.145).cgColor
            traceLayer.strokeColor = UIColor(red: 0.38, green: 0.74, blue: 1.0, alpha: 0.28).cgColor
            padFillLayer.fillColor = UIColor(red: 0.045, green: 0.075, blue: 0.135, alpha: 1.0).cgColor
            padRingLayer.strokeColor = UIColor(red: 0.48, green: 0.80, blue: 1.0, alpha: 0.46).cgColor
            nodeGlowLayer.fillColor = UIColor(red: 0.00, green: 0.56, blue: 1.0, alpha: 0.34).cgColor
            nodeCoreLayer.fillColor = UIColor(red: 0.52, green: 0.88, blue: 1.0, alpha: 0.92).cgColor
            vignetteLayer.colors = [
                UIColor.clear.cgColor,
                UIColor(red: 0.02, green: 0.035, blue: 0.07, alpha: 0.58).cgColor
            ]
        } else {
            baseGradientLayer.colors = [
                UIColor(red: 0.945, green: 0.968, blue: 1.000, alpha: 1).cgColor,
                UIColor(red: 0.972, green: 0.984, blue: 0.998, alpha: 1).cgColor,
                UIColor(red: 0.918, green: 0.948, blue: 0.988, alpha: 1).cgColor
            ]
            heroSpotlightLayer.colors = [
                UIColor(red: 0.00, green: 0.478, blue: 1.00, alpha: 0.10).cgColor,
                UIColor(red: 0.20, green: 0.56, blue: 1.00, alpha: 0.035).cgColor,
                UIColor.clear.cgColor
            ]
            minorGridLayer.strokeColor = UIColor(red: 0.12, green: 0.38, blue: 0.78, alpha: 0.06).cgColor
            majorGridLayer.strokeColor = UIColor(red: 0.10, green: 0.36, blue: 0.76, alpha: 0.12).cgColor
            traceLayer.strokeColor = UIColor(red: 0.06, green: 0.42, blue: 0.86, alpha: 0.20).cgColor
            padFillLayer.fillColor = UIColor(red: 0.96, green: 0.98, blue: 1.0, alpha: 1.0).cgColor
            padRingLayer.strokeColor = UIColor(red: 0.04, green: 0.44, blue: 0.92, alpha: 0.38).cgColor
            nodeGlowLayer.fillColor = UIColor(red: 0.00, green: 0.478, blue: 1.0, alpha: 0.22).cgColor
            nodeCoreLayer.fillColor = UIColor(red: 0.00, green: 0.478, blue: 1.0, alpha: 0.82).cgColor
            vignetteLayer.colors = [
                UIColor.clear.cgColor,
                UIColor(red: 0.88, green: 0.93, blue: 0.99, alpha: 0.46).cgColor
            ]
        }

        baseGradientLayer.startPoint = CGPoint(x: 0.0, y: 0.0)
        baseGradientLayer.endPoint = CGPoint(x: 1.0, y: 1.0)

        heroSpotlightLayer.type = .radial
        heroSpotlightLayer.startPoint = CGPoint(x: 0.5, y: 0.26)
        heroSpotlightLayer.endPoint = CGPoint(x: 1.15, y: 0.78)
        heroSpotlightLayer.locations = [0.0, 0.45, 1.0]

        blueprintMaskLayer.type = .radial
        blueprintMaskLayer.colors = [
            UIColor.white.withAlphaComponent(0.95).cgColor,
            UIColor.white.withAlphaComponent(0.75).cgColor,
            UIColor.white.withAlphaComponent(0.08).cgColor
        ]
        blueprintMaskLayer.locations = [0.0, 0.62, 1.0]
        blueprintMaskLayer.startPoint = CGPoint(x: 0.5, y: 0.34)
        blueprintMaskLayer.endPoint = CGPoint(x: 1.18, y: 1.08)

        vignetteLayer.type = .radial
        vignetteLayer.startPoint = CGPoint(x: 0.5, y: 0.38)
        vignetteLayer.endPoint = CGPoint(x: 1.2, y: 1.18)

        minorGridLayer.fillColor = nil
        minorGridLayer.lineWidth = 0.5
        majorGridLayer.fillColor = nil
        majorGridLayer.lineWidth = 0.85

        traceLayer.fillColor = nil
        traceLayer.lineWidth = 1.25
        traceLayer.lineCap = .round
        traceLayer.lineJoin = .round

        padRingLayer.fillColor = nil
        padRingLayer.lineWidth = 1.4
    }

    private func configureAmbientNodePulse() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.55
        pulse.toValue = 1.0
        pulse.duration = 2.8
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        nodeGlowLayer.add(pulse, forKey: "signalPulse")
    }

    private func rebuildGridAndTraces() {
        let width = bounds.width
        let height = bounds.height
        guard width > 0, height > 0 else { return }

        let minorSpacing: CGFloat = 24
        let majorInterval = 4

        let minorPath = UIBezierPath()
        let majorPath = UIBezierPath()

        var xIndex = 0
        var x: CGFloat = 0
        while x <= width {
            let target = (xIndex % majorInterval == 0) ? majorPath : minorPath
            target.move(to: CGPoint(x: x, y: 0))
            target.addLine(to: CGPoint(x: x, y: height))
            x += minorSpacing
            xIndex += 1
        }

        var yIndex = 0
        var y: CGFloat = 0
        while y <= height {
            let target = (yIndex % majorInterval == 0) ? majorPath : minorPath
            target.move(to: CGPoint(x: 0, y: y))
            target.addLine(to: CGPoint(x: width, y: y))
            y += minorSpacing
            yIndex += 1
        }

        minorGridLayer.path = minorPath.cgPath
        majorGridLayer.path = majorPath.cgPath

        // Build clean grid-snapped PCB/schematic traces framing the hero area without crossing behind center text.
        func snap(_ value: CGFloat) -> CGFloat {
            (value / minorSpacing).rounded() * minorSpacing
        }

        let tracePath = UIBezierPath()
        let padFillPath = UIBezierPath()
        let padRingPath = UIBezierPath()
        let glowPath = UIBezierPath()
        let corePath = UIBezierPath()

        func addRoute(_ points: [CGPoint]) {
            guard let first = points.first, points.count >= 2 else { return }
            tracePath.move(to: first)
            for pt in points.dropFirst() {
                tracePath.addLine(to: pt)
            }
        }

        func addPad(at point: CGPoint, radius: CGFloat = 4.0) {
            let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
            padFillPath.append(UIBezierPath(ovalIn: rect))
            padRingPath.append(UIBezierPath(ovalIn: rect))
        }

        func addSignalNode(at point: CGPoint) {
            let glowR: CGFloat = 9.5
            let coreR: CGFloat = 3.2
            glowPath.append(UIBezierPath(ovalIn: CGRect(x: point.x - glowR, y: point.y - glowR, width: glowR * 2, height: glowR * 2)))
            corePath.append(UIBezierPath(ovalIn: CGRect(x: point.x - coreR, y: point.y - coreR, width: coreR * 2, height: coreR * 2)))
        }

        // Top-left bus routing
        let tlY = snap(height * 0.10)
        let tlX1 = snap(width * 0.12)
        let tlX2 = snap(width * 0.24)
        addRoute([
            CGPoint(x: 0, y: tlY),
            CGPoint(x: tlX1, y: tlY),
            CGPoint(x: tlX1 + minorSpacing, y: tlY + minorSpacing),
            CGPoint(x: tlX2, y: tlY + minorSpacing)
        ])
        addSignalNode(at: CGPoint(x: tlX2, y: tlY + minorSpacing))

        addRoute([
            CGPoint(x: 0, y: tlY + minorSpacing),
            CGPoint(x: max(minorSpacing, tlX1 - minorSpacing), y: tlY + minorSpacing),
            CGPoint(x: tlX1, y: tlY + minorSpacing * 2),
            CGPoint(x: tlX1, y: tlY + minorSpacing * 4)
        ])
        addPad(at: CGPoint(x: tlX1, y: tlY + minorSpacing * 4))

        // Top-right bus routing
        let trY = snap(height * 0.12)
        let trX1 = snap(width * 0.88)
        let trX2 = snap(width * 0.76)
        addRoute([
            CGPoint(x: width, y: trY),
            CGPoint(x: trX1, y: trY),
            CGPoint(x: trX1 - minorSpacing, y: trY + minorSpacing),
            CGPoint(x: trX2, y: trY + minorSpacing)
        ])
        addPad(at: CGPoint(x: trX2, y: trY + minorSpacing))

        addRoute([
            CGPoint(x: width, y: trY + minorSpacing * 2),
            CGPoint(x: trX1, y: trY + minorSpacing * 2),
            CGPoint(x: trX1 - minorSpacing, y: trY + minorSpacing * 3),
            CGPoint(x: trX1 - minorSpacing, y: trY + minorSpacing * 5)
        ])
        addSignalNode(at: CGPoint(x: trX1 - minorSpacing, y: trY + minorSpacing * 5))

        // Mid-left schematic branch
        let mlY = snap(height * 0.34)
        let mlX = snap(width * 0.10)
        addRoute([
            CGPoint(x: 0, y: mlY),
            CGPoint(x: mlX, y: mlY),
            CGPoint(x: mlX + minorSpacing, y: mlY + minorSpacing),
            CGPoint(x: mlX + minorSpacing, y: mlY + minorSpacing * 3)
        ])
        addPad(at: CGPoint(x: mlX + minorSpacing, y: mlY + minorSpacing * 3))

        // Mid-right schematic branch
        let mrY = snap(height * 0.38)
        let mrX = snap(width * 0.90)
        addRoute([
            CGPoint(x: width, y: mrY),
            CGPoint(x: mrX, y: mrY),
            CGPoint(x: mrX - minorSpacing, y: mrY - minorSpacing),
            CGPoint(x: mrX - minorSpacing * 2, y: mrY - minorSpacing)
        ])
        addPad(at: CGPoint(x: mrX - minorSpacing * 2, y: mrY - minorSpacing))

        // Lower-flank accent traces (visible on tall iPhones & iPad)
        let blY = snap(height * 0.56)
        let blX = snap(width * 0.14)
        addRoute([
            CGPoint(x: 0, y: blY),
            CGPoint(x: blX, y: blY),
            CGPoint(x: blX + minorSpacing, y: blY - minorSpacing)
        ])
        addSignalNode(at: CGPoint(x: blX + minorSpacing, y: blY - minorSpacing))

        let brY = snap(height * 0.58)
        let brX = snap(width * 0.86)
        addRoute([
            CGPoint(x: width, y: brY),
            CGPoint(x: brX, y: brY),
            CGPoint(x: brX - minorSpacing, y: brY + minorSpacing)
        ])
        addPad(at: CGPoint(x: brX - minorSpacing, y: brY + minorSpacing))

        traceLayer.path = tracePath.cgPath
        padFillLayer.path = padFillPath.cgPath
        padRingLayer.path = padRingPath.cgPath
        nodeGlowLayer.path = glowPath.cgPath
        nodeCoreLayer.path = corePath.cgPath
    }
}

// MARK: - Hero Lockup (App Icon + Custom Typography + Studio Badge + Tagline)

/// Custom-crafted hardware-engineering hero lockup for `UIDocumentViewController.LaunchOptions.foregroundAccessoryView`.
/// Replaces the bland default plain-text system title with the real Breadboard Studio app icon,
/// gradient-finished bold typography, an `SF Mono` `#007AFF` `STUDIO` badge, and a tracked discipline tagline.
final class LaunchHeroLockupView: UIView {
    private let contentStack = UIStackView()
    private let appIconView = LaunchAppIconView()
    private let titleRow = UIStackView()
    private let brandTitleLabel = GradientTitleLabel(text: "Breadboard")
    private let studioBadge = StudioBadgeView()
    private let taglineLabel = UILabel()
    private let accentTraceRule = SchematicRuleView()
    private let joinButton = UIButton(type: .system)

    var onJoin: (() -> Void)?

    /// A wide screen centres a column; a phone has room for one row beside the Join button.
    private var columnConstraints: [NSLayoutConstraint] = []
    private var rowConstraints: [NSLayoutConstraint] = []
    private var iconWidthConstraint: NSLayoutConstraint?
    private var iconHeightConstraint: NSLayoutConstraint?

    /// The system puts the launch buttons a fixed share of the way down the window, so the
    /// window's height decides how much fits above them.
    private enum Arrangement {
        case fullColumn
        case shortColumn
        case row
    }

    private var arrangement: Arrangement {
        guard traitCollection.horizontalSizeClass == .regular else { return .row }
        guard let height = window?.bounds.height else { return .fullColumn }
        return height >= 1120 ? .fullColumn : height >= 700 ? .shortColumn : .row
    }
    private var appliedArrangement: Arrangement?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false

        contentStack.axis = .vertical
        contentStack.alignment = .center
        contentStack.spacing = 0
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        titleRow.axis = .horizontal
        titleRow.alignment = .center
        titleRow.spacing = 10
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        titleRow.addArrangedSubview(brandTitleLabel)
        titleRow.addArrangedSubview(studioBadge)

        taglineLabel.translatesAutoresizingMaskIntoConstraints = false
        taglineLabel.textAlignment = .center
        taglineLabel.numberOfLines = 1
        taglineLabel.adjustsFontSizeToFitWidth = true
        taglineLabel.minimumScaleFactor = 0.85

        accentTraceRule.translatesAutoresizingMaskIntoConstraints = false

        contentStack.addArrangedSubview(appIconView)
        contentStack.setCustomSpacing(10, after: appIconView)
        contentStack.addArrangedSubview(titleRow)
        contentStack.setCustomSpacing(6, after: titleRow)
        contentStack.addArrangedSubview(taglineLabel)
        contentStack.setCustomSpacing(10, after: taglineLabel)
        contentStack.addArrangedSubview(accentTraceRule)

        joinButton.translatesAutoresizingMaskIntoConstraints = false
        joinButton.accessibilityLabel = "Join a Circuit"
        joinButton.addAction(UIAction { [weak self] _ in self?.onJoin?() }, for: .primaryActionTriggered)
        addSubview(joinButton)

        let iconW = appIconView.widthAnchor.constraint(equalToConstant: 56)
        let iconH = appIconView.heightAnchor.constraint(equalToConstant: 56)
        iconWidthConstraint = iconW
        iconHeightConstraint = iconH

        NSLayoutConstraint.activate([
            iconW,
            iconH,

            accentTraceRule.widthAnchor.constraint(equalToConstant: 148),
            accentTraceRule.heightAnchor.constraint(equalToConstant: 10),

            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),

            joinButton.topAnchor.constraint(equalTo: topAnchor),
            joinButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            joinButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            joinButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])

        columnConstraints = [
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
        ]
        rowConstraints = [
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            contentStack.centerYAnchor.constraint(equalTo: joinButton.centerYAnchor),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: joinButton.leadingAnchor, constant: -8),
        ]

        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitHorizontalSizeClass.self]) { (self: LaunchHeroLockupView, _) in
            self.applyAppearanceAndMetrics()
        }
        applyAppearanceAndMetrics()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The launch screen leaves this view at its top-left corner, so it places itself.
    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        guard let superview else { return }
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: superview.safeAreaLayoutGuide.leadingAnchor),
            trailingAnchor.constraint(equalTo: superview.safeAreaLayoutGuide.trailingAnchor),
            topAnchor.constraint(equalTo: superview.safeAreaLayoutGuide.topAnchor, constant: 4)
        ])
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if arrangement != appliedArrangement { applyAppearanceAndMetrics() }
    }

    /// Turning an iPad changes this view's width, but no trait.
    override func layoutSubviews() {
        super.layoutSubviews()
        if arrangement != appliedArrangement { applyAppearanceAndMetrics() }
    }

    /// Only the button takes touches, so the rest of the screen stays reachable.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        joinButton.frame.contains(point)
    }

    private func styleJoinButton(isRegular: Bool) {
        var configuration: UIButton.Configuration
        if #available(iOS 26.0, *) {
            configuration = .glass()
        } else {
            configuration = .gray()
        }
        configuration.image = UIImage(systemName: "person.2.wave.2")
        configuration.title = isRegular ? "Join a Circuit" : nil
        configuration.imagePadding = 8
        configuration.baseForegroundColor = .label
        joinButton.configuration = configuration
    }

    private func applyAppearanceAndMetrics() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let isRegular = traitCollection.horizontalSizeClass == .regular

        let arrangement = arrangement
        appliedArrangement = arrangement
        let isColumn = arrangement != .row

        let iconSize: CGFloat = switch arrangement {
        case .fullColumn: 100
        case .shortColumn: 52
        case .row: 36
        }
        NSLayoutConstraint.deactivate(isColumn ? rowConstraints : columnConstraints)
        NSLayoutConstraint.activate(isColumn ? columnConstraints : rowConstraints)
        contentStack.axis = isColumn ? .vertical : .horizontal
        contentStack.setCustomSpacing(arrangement == .shortColumn ? 4 : 10, after: appIconView)
        // Only a tall window has room for these above the launch buttons.
        accentTraceRule.isHidden = arrangement != .fullColumn
        taglineLabel.isHidden = arrangement != .fullColumn
        iconWidthConstraint?.constant = iconSize
        iconHeightConstraint?.constant = iconSize

        brandTitleLabel.updateStyle(isRegular: isColumn, isDark: isDark)
        styleJoinButton(isRegular: isRegular)

        let taglineFont = UIFont.monospacedSystemFont(ofSize: isRegular ? 12 : 10.5, weight: .semibold)
        let taglineColor = isDark
            ? UIColor(red: 0.74, green: 0.86, blue: 1.00, alpha: 1)
            : UIColor(red: 0.08, green: 0.20, blue: 0.40, alpha: 1)

        taglineLabel.attributedText = NSAttributedString(
            string: "CIRCUIT LAB · SPICE · PCB",
            attributes: [
                .font: taglineFont,
                .foregroundColor: taglineColor,
                .kern: isRegular ? 2.6 : 2.1
            ]
        )
    }
}

// MARK: - App Icon with Adaptive Luminous Glow

/// Displays the Breadboard Studio app icon in a continuous squircle with a soft adaptive `#007AFF` halo.
/// Renders the pixel-faithful retina vector icon matching `AppIcon.icon` directly, avoiding
/// `UIImage(named: "AppIcon")` which throws `NSInternalInconsistencyException ('Need an imageRef')`
/// on iOS 26+/27+ when `AppIcon.icon` is compiled as an Icon Composer layered asset.
private final class LaunchAppIconView: UIView {
    private let haloLayer = CAGradientLayer()
    private let shadowContainer = UIView()
    private let squircleContainer = UIView()
    private let vectorIconView = BreadboardVectorIconView()
    private let innerRimLayer = CAShapeLayer()
    private let topSheenLayer = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = false

        // Soft adaptive ambient halo extending beyond the squircle bounds
        haloLayer.type = .radial
        haloLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        haloLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer.addSublayer(haloLayer)

        shadowContainer.translatesAutoresizingMaskIntoConstraints = false
        shadowContainer.backgroundColor = .clear
        shadowContainer.layer.shadowOffset = CGSize(width: 0, height: 10)
        shadowContainer.layer.shadowRadius = 22
        addSubview(shadowContainer)

        squircleContainer.translatesAutoresizingMaskIntoConstraints = false
        squircleContainer.layer.cornerCurve = .continuous
        squircleContainer.clipsToBounds = true
        shadowContainer.addSubview(squircleContainer)

        vectorIconView.translatesAutoresizingMaskIntoConstraints = false
        squircleContainer.addSubview(vectorIconView)
        NSLayoutConstraint.activate([
            vectorIconView.topAnchor.constraint(equalTo: squircleContainer.topAnchor),
            vectorIconView.bottomAnchor.constraint(equalTo: squircleContainer.bottomAnchor),
            vectorIconView.leadingAnchor.constraint(equalTo: squircleContainer.leadingAnchor),
            vectorIconView.trailingAnchor.constraint(equalTo: squircleContainer.trailingAnchor)
        ])

        // Subtle glass specular top sheen & crisp hairline rim
        topSheenLayer.colors = [
            UIColor.white.withAlphaComponent(0.24).cgColor,
            UIColor.white.withAlphaComponent(0.04).cgColor,
            UIColor.clear.cgColor
        ]
        topSheenLayer.locations = [0.0, 0.35, 0.65]
        topSheenLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        topSheenLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        squircleContainer.layer.addSublayer(topSheenLayer)

        innerRimLayer.fillColor = nil
        innerRimLayer.lineWidth = 1.0
        squircleContainer.layer.addSublayer(innerRimLayer)

        NSLayoutConstraint.activate([
            shadowContainer.topAnchor.constraint(equalTo: topAnchor),
            shadowContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            shadowContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            shadowContainer.trailingAnchor.constraint(equalTo: trailingAnchor),

            squircleContainer.topAnchor.constraint(equalTo: shadowContainer.topAnchor),
            squircleContainer.bottomAnchor.constraint(equalTo: shadowContainer.bottomAnchor),
            squircleContainer.leadingAnchor.constraint(equalTo: shadowContainer.leadingAnchor),
            squircleContainer.trailingAnchor.constraint(equalTo: shadowContainer.trailingAnchor)
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: LaunchAppIconView, _) in
            self.applyAppearance()
        }
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Before the first real layout the insets below would give negative sizes, which CoreGraphics rejects.
        guard bounds.width > 1, bounds.height > 1 else { return }
        let cornerRadius = bounds.width * 0.225
        squircleContainer.layer.cornerRadius = cornerRadius
        shadowContainer.layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).cgPath

        let haloOutset: CGFloat = bounds.width * 0.44
        haloLayer.frame = bounds.insetBy(dx: -haloOutset, dy: -haloOutset)
        topSheenLayer.frame = squircleContainer.bounds
        innerRimLayer.frame = squircleContainer.bounds
        innerRimLayer.path = UIBezierPath(
            roundedRect: squircleContainer.bounds.insetBy(dx: 0.5, dy: 0.5),
            cornerRadius: max(0, cornerRadius - 0.5)
        ).cgPath
    }

    private func applyAppearance() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        if isDark {
            haloLayer.colors = [
                UIColor(red: 0.00, green: 0.52, blue: 1.00, alpha: 0.48).cgColor,
                UIColor(red: 0.00, green: 0.478, blue: 1.00, alpha: 0.16).cgColor,
                UIColor.clear.cgColor
            ]
            shadowContainer.layer.shadowColor = UIColor(red: 0.00, green: 0.34, blue: 0.85, alpha: 1).cgColor
            shadowContainer.layer.shadowOpacity = 0.52
            innerRimLayer.strokeColor = UIColor.white.withAlphaComponent(0.32).cgColor
        } else {
            haloLayer.colors = [
                UIColor(red: 0.00, green: 0.478, blue: 1.00, alpha: 0.24).cgColor,
                UIColor(red: 0.00, green: 0.478, blue: 1.00, alpha: 0.06).cgColor,
                UIColor.clear.cgColor
            ]
            shadowContainer.layer.shadowColor = UIColor(red: 0.06, green: 0.24, blue: 0.58, alpha: 1).cgColor
            shadowContainer.layer.shadowOpacity = 0.26
            innerRimLayer.strokeColor = UIColor.white.withAlphaComponent(0.45).cgColor
        }
        haloLayer.locations = [0.0, 0.48, 1.0]
    }
}

/// High-resolution vector renderer faithful to `AppIcon.icon` (`#007AFF` → `#1D4397` gradient,
/// subtle blueprint grid, and the signature `circuit-glyph.svg` waveform + terminal pads).
private final class BreadboardVectorIconView: UIView {
    private let bgGradient = CAGradientLayer()
    private let gridLayer = CAShapeLayer()
    private let glyphShadowLayer = CAShapeLayer()
    private let glyphLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false

        bgGradient.colors = [
            UIColor(red: 0.00, green: 0.478, blue: 1.00, alpha: 1).cgColor,
            UIColor(red: 0.08, green: 0.34, blue: 0.80, alpha: 1).cgColor,
            UIColor(red: 0.115, green: 0.262, blue: 0.592, alpha: 1).cgColor
        ]
        bgGradient.startPoint = CGPoint(x: 0.5, y: 0.0)
        bgGradient.endPoint = CGPoint(x: 0.5, y: 1.0)
        layer.addSublayer(bgGradient)

        gridLayer.fillColor = nil
        gridLayer.strokeColor = UIColor.white.withAlphaComponent(0.16).cgColor
        gridLayer.lineWidth = 0.75
        layer.addSublayer(gridLayer)

        glyphShadowLayer.fillColor = nil
        glyphShadowLayer.strokeColor = UIColor(red: 0.02, green: 0.12, blue: 0.34, alpha: 0.38).cgColor
        glyphShadowLayer.lineCap = .round
        glyphShadowLayer.lineJoin = .round
        layer.addSublayer(glyphShadowLayer)

        glyphLayer.fillColor = nil
        glyphLayer.strokeColor = UIColor.white.withAlphaComponent(0.96).cgColor
        glyphLayer.lineCap = .round
        glyphLayer.lineJoin = .round
        layer.addSublayer(glyphLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }

        bgGradient.frame = bounds
        gridLayer.frame = bounds
        glyphShadowLayer.frame = bounds.offsetBy(dx: 0, dy: bounds.height * 0.022)
        glyphLayer.frame = bounds

        // Subtle 4×4 blueprint grid matching AppIcon.icon
        let gridPath = UIBezierPath()
        let step = bounds.width / 4.0
        for i in 1..<4 {
            let pos = CGFloat(i) * step
            gridPath.move(to: CGPoint(x: pos, y: 0))
            gridPath.addLine(to: CGPoint(x: pos, y: bounds.height))
            gridPath.move(to: CGPoint(x: 0, y: pos))
            gridPath.addLine(to: CGPoint(x: bounds.width, y: pos))
        }
        gridLayer.path = gridPath.cgPath

        // Exact `circuit-glyph.svg` path (1024×1024 space scaled 1.24× around center)
        let s = bounds.width / 1024.0
        let zoom: CGFloat = 1.24
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(
                x: ((x - 512) * zoom + 512) * s,
                y: ((y - 512) * zoom + 512) * s
            )
        }
        let r = 48.0 * zoom * s

        let path = UIBezierPath()
        path.move(to: pt(272, 512))
        path.addLine(to: pt(320, 512))
        path.addArc(withCenter: pt(320, 560), radius: r, startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        path.addLine(to: pt(368, 608))
        path.addArc(withCenter: pt(416, 608), radius: r, startAngle: .pi, endAngle: 0, clockwise: false)
        path.addLine(to: pt(464, 416))
        path.addArc(withCenter: pt(512, 416), radius: r, startAngle: .pi, endAngle: 0, clockwise: true)
        path.addLine(to: pt(560, 608))
        path.addArc(withCenter: pt(608, 608), radius: r, startAngle: .pi, endAngle: 0, clockwise: false)
        path.addLine(to: pt(656, 560))
        path.addArc(withCenter: pt(704, 560), radius: r, startAngle: .pi, endAngle: 1.5 * .pi, clockwise: true)
        path.addLine(to: pt(752, 512))

        let leftCenter = pt(224, 512)
        path.append(UIBezierPath(ovalIn: CGRect(x: leftCenter.x - r, y: leftCenter.y - r, width: r * 2, height: r * 2)))
        let rightCenter = pt(800, 512)
        path.append(UIBezierPath(ovalIn: CGRect(x: rightCenter.x - r, y: rightCenter.y - r, width: r * 2, height: r * 2)))

        let strokeWidth = max(2.2, 36.0 * zoom * s)
        glyphLayer.lineWidth = strokeWidth
        glyphShadowLayer.lineWidth = strokeWidth
        glyphLayer.path = path.cgPath
        glyphShadowLayer.path = path.cgPath
    }
}

// MARK: - Gradient Brand Title Label

/// Renders tight-tracked rounded display typography with a subtle metallic/ice-blue vertical gradient.
private final class GradientTitleLabel: UIView {
    private let text: String
    private let gradientLayer = CAGradientLayer()
    private let maskLabel = UILabel()

    init(text: String) {
        self.text = text
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        translatesAutoresizingMaskIntoConstraints = false

        gradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        layer.addSublayer(gradientLayer)

        maskLabel.textAlignment = .center
        maskLabel.numberOfLines = 1
        gradientLayer.mask = maskLabel.layer

        isAccessibilityElement = true
        accessibilityLabel = text
        accessibilityTraits = .header

        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateStyle(isRegular: Bool, isDark: Bool) {
        let pointSize: CGFloat = isRegular ? 40 : 28
        let baseFont = UIFont.systemFont(ofSize: pointSize, weight: .bold)
        let font: UIFont
        if let rounded = baseFont.fontDescriptor.withDesign(.rounded) {
            font = UIFont(descriptor: rounded, size: pointSize)
        } else {
            font = baseFont
        }

        maskLabel.attributedText = NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: UIColor.white,
                .kern: -0.9
            ]
        )

        if isDark {
            gradientLayer.colors = [
                UIColor.white.cgColor,
                UIColor(red: 0.88, green: 0.94, blue: 1.00, alpha: 1).cgColor,
                UIColor(red: 0.72, green: 0.86, blue: 1.00, alpha: 1).cgColor
            ]
            gradientLayer.locations = [0.0, 0.58, 1.0]
        } else {
            gradientLayer.colors = [
                UIColor(red: 0.04, green: 0.11, blue: 0.24, alpha: 1).cgColor,
                UIColor(red: 0.08, green: 0.21, blue: 0.42, alpha: 1).cgColor,
                UIColor(red: 0.04, green: 0.30, blue: 0.62, alpha: 1).cgColor
            ]
            gradientLayer.locations = [0.0, 0.65, 1.0]
        }

        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override var intrinsicContentSize: CGSize {
        let size = maskLabel.intrinsicContentSize
        return CGSize(width: ceil(size.width) + 2, height: ceil(size.height) + 2)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradientLayer.frame = bounds
        maskLabel.frame = bounds
    }
}

// MARK: - SF Mono "STUDIO" Pill Badge

/// Crisp translucent `#007AFF` glass capsule badge with an active signal LED dot and tracked `SF Mono` label.
private final class StudioBadgeView: UIView {
    private let dotView = UIView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        translatesAutoresizingMaskIntoConstraints = false

        layer.cornerCurve = .continuous
        layer.borderWidth = 1.0

        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.layer.cornerRadius = 2.75
        addSubview(dotView)

        label.translatesAutoresizingMaskIntoConstraints = false
        // The badge has no size of its own, so the word has to refuse to shrink.
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        addSubview(label)

        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 5.5),
            dotView.heightAnchor.constraint(equalToConstant: 5.5),
            dotView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            dotView.centerYAnchor.constraint(equalTo: centerYAnchor),

            label.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5)
        ])

        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .vertical)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: StudioBadgeView, _) in
            self.applyAppearance()
        }
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2.0
    }

    private func applyAppearance() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        // Small text on a tinted pill needs a deeper blue than the accent to stay readable.
        let accent: UIColor = isDark
            ? UIColor(red: 0.64, green: 0.88, blue: 1.00, alpha: 1)
            : UIColor(red: 0.00, green: 0.24, blue: 0.56, alpha: 1)

        backgroundColor = isDark
            ? UIColor(red: 0.00, green: 0.478, blue: 1.00, alpha: 0.18)
            : UIColor(red: 0.00, green: 0.478, blue: 1.00, alpha: 0.10)

        layer.borderColor = accent.withAlphaComponent(isDark ? 0.46 : 0.32).cgColor
        dotView.backgroundColor = accent

        let font = UIFont.monospacedSystemFont(ofSize: 11.5, weight: .bold)
        label.attributedText = NSAttributedString(
            string: "STUDIO",
            attributes: [
                .font: font,
                .foregroundColor: accent,
                .kern: 2.0
            ]
        )
    }
}

// MARK: - Delicate Schematic Accent Rule

/// Minimalist PCB trace divider with terminal solder pads anchoring the hero lockup above action buttons.
private final class SchematicRuleView: UIView {
    private let lineLayer = CAShapeLayer()
    private let nodeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        translatesAutoresizingMaskIntoConstraints = false

        lineLayer.fillColor = nil
        lineLayer.lineWidth = 1.0
        lineLayer.lineCap = .round
        layer.addSublayer(lineLayer)
        layer.addSublayer(nodeLayer)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: SchematicRuleView, _) in
            self.applyAppearance()
        }
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 24 else { return }

        let midY = bounds.midY
        let padR: CGFloat = 2.5

        let linePath = UIBezierPath()
        linePath.move(to: CGPoint(x: padR * 2 + 2, y: midY))
        linePath.addLine(to: CGPoint(x: bounds.midX - 10, y: midY))
        linePath.move(to: CGPoint(x: bounds.midX + 10, y: midY))
        linePath.addLine(to: CGPoint(x: bounds.width - padR * 2 - 2, y: midY))
        lineLayer.path = linePath.cgPath

        let nodes = UIBezierPath()
        // Left & right end pads
        nodes.append(UIBezierPath(ovalIn: CGRect(x: 0, y: midY - padR, width: padR * 2, height: padR * 2)))
        nodes.append(UIBezierPath(ovalIn: CGRect(x: bounds.width - padR * 2, y: midY - padR, width: padR * 2, height: padR * 2)))
        // Center diamond node
        let d: CGFloat = 3.2
        let diamond = UIBezierPath()
        diamond.move(to: CGPoint(x: bounds.midX, y: midY - d))
        diamond.addLine(to: CGPoint(x: bounds.midX + d, y: midY))
        diamond.addLine(to: CGPoint(x: bounds.midX, y: midY + d))
        diamond.addLine(to: CGPoint(x: bounds.midX - d, y: midY))
        diamond.close()
        nodes.append(diamond)
        nodeLayer.path = nodes.cgPath
    }

    private func applyAppearance() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let accent = isDark
            ? UIColor(red: 0.36, green: 0.74, blue: 1.00, alpha: 0.42)
            : UIColor(red: 0.00, green: 0.44, blue: 0.90, alpha: 0.30)
        lineLayer.strokeColor = accent.cgColor
        nodeLayer.fillColor = accent.withAlphaComponent(isDark ? 0.75 : 0.58).cgColor
    }
}
