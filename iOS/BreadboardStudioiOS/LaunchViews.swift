import UIKit

/// Subtle engineering blueprint-grid and ambient gradient backdrop for the iOS 18+ launch view.
/// Adapts cleanly to Light and Dark mode without competing with the system title or action buttons.
final class LaunchBlueprintBackgroundView: UIView {
    private let gradientLayer = CAGradientLayer()
    private let gridLayer = CAShapeLayer()
    private let majorGridLayer = CAShapeLayer()
    private let vignetteLayer = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.addSublayer(gradientLayer)
        layer.addSublayer(gridLayer)
        layer.addSublayer(majorGridLayer)
        layer.addSublayer(vignetteLayer)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: LaunchBlueprintBackgroundView, _) in
            self.applyAppearance()
        }
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradientLayer.frame = bounds
        gridLayer.frame = bounds
        majorGridLayer.frame = bounds
        vignetteLayer.frame = bounds
        rebuildGridPaths()
    }

    private func applyAppearance() {
        let isDark = traitCollection.userInterfaceStyle == .dark

        if isDark {
            gradientLayer.colors = [
                UIColor(red: 0.06, green: 0.09, blue: 0.14, alpha: 1).cgColor,
                UIColor(red: 0.08, green: 0.11, blue: 0.17, alpha: 1).cgColor,
                UIColor(red: 0.05, green: 0.07, blue: 0.11, alpha: 1).cgColor
            ]
            gridLayer.strokeColor = UIColor(red: 0.36, green: 0.62, blue: 0.96, alpha: 0.07).cgColor
            majorGridLayer.strokeColor = UIColor(red: 0.42, green: 0.72, blue: 1.0, alpha: 0.13).cgColor
            vignetteLayer.colors = [
                UIColor(red: 0.05, green: 0.07, blue: 0.11, alpha: 0.0).cgColor,
                UIColor(red: 0.04, green: 0.06, blue: 0.09, alpha: 0.55).cgColor
            ]
        } else {
            gradientLayer.colors = [
                UIColor(red: 0.95, green: 0.97, blue: 1.0, alpha: 1).cgColor,
                UIColor(red: 0.97, green: 0.98, blue: 0.995, alpha: 1).cgColor,
                UIColor(red: 0.93, green: 0.95, blue: 0.985, alpha: 1).cgColor
            ]
            gridLayer.strokeColor = UIColor(red: 0.14, green: 0.38, blue: 0.74, alpha: 0.055).cgColor
            majorGridLayer.strokeColor = UIColor(red: 0.12, green: 0.36, blue: 0.72, alpha: 0.105).cgColor
            vignetteLayer.colors = [
                UIColor.white.withAlphaComponent(0.0).cgColor,
                UIColor(red: 0.92, green: 0.95, blue: 0.99, alpha: 0.48).cgColor
            ]
        }

        gradientLayer.startPoint = CGPoint(x: 0.0, y: 0.0)
        gradientLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        vignetteLayer.type = .radial
        vignetteLayer.startPoint = CGPoint(x: 0.5, y: 0.42)
        vignetteLayer.endPoint = CGPoint(x: 1.15, y: 1.15)

        gridLayer.fillColor = nil
        gridLayer.lineWidth = 0.5
        majorGridLayer.fillColor = nil
        majorGridLayer.lineWidth = 0.85
    }

    private func rebuildGridPaths() {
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

        gridLayer.path = minorPath.cgPath
        majorGridLayer.path = majorPath.cgPath
    }
}

/// Clean hero circuit emblem for `UIDocumentViewController.LaunchOptions.foregroundAccessoryView`,
/// styled to echo Apple's Pages / Keynote / Freeform launch screen identity.
final class LaunchHeroEmblemView: UIView {
    private let cardView = UIVisualEffectView()
    private let traceLayer = CAShapeLayer()
    private let accentLayer = CAShapeLayer()
    private let symbolView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        translatesAutoresizingMaskIntoConstraints = false

        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.layer.cornerRadius = 26
        cardView.layer.cornerCurve = .continuous
        cardView.clipsToBounds = true
        cardView.layer.borderWidth = 1
        addSubview(cardView)

        cardView.contentView.layer.addSublayer(traceLayer)
        cardView.contentView.layer.addSublayer(accentLayer)

        let config = UIImage.SymbolConfiguration(pointSize: 38, weight: .semibold)
        symbolView.image = UIImage(systemName: "cpu.fill", withConfiguration: config)
        symbolView.contentMode = .scaleAspectFit
        symbolView.translatesAutoresizingMaskIntoConstraints = false
        cardView.contentView.addSubview(symbolView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 112),
            heightAnchor.constraint(equalToConstant: 112),
            cardView.centerXAnchor.constraint(equalTo: centerXAnchor),
            cardView.centerYAnchor.constraint(equalTo: centerYAnchor),
            cardView.widthAnchor.constraint(equalToConstant: 96),
            cardView.heightAnchor.constraint(equalToConstant: 96),
            symbolView.centerXAnchor.constraint(equalTo: cardView.contentView.centerXAnchor),
            symbolView.centerYAnchor.constraint(equalTo: cardView.contentView.centerYAnchor)
        ])

        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 10)
        layer.shadowRadius = 22

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: LaunchHeroEmblemView, _) in
            self.applyAppearance()
        }
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        rebuildCircuitTraces()
    }

    private func applyAppearance() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        cardView.effect = UIBlurEffect(style: isDark ? .systemThinMaterialDark : .systemThinMaterialLight)
        cardView.layer.borderColor = (isDark
            ? UIColor.white.withAlphaComponent(0.16)
            : UIColor(red: 0.14, green: 0.42, blue: 0.85, alpha: 0.18)).cgColor

        let accent = isDark
            ? UIColor(red: 0.35, green: 0.78, blue: 1.0, alpha: 1.0)
            : UIColor(red: 0.08, green: 0.46, blue: 0.88, alpha: 1.0)

        symbolView.tintColor = accent
        traceLayer.strokeColor = accent.withAlphaComponent(isDark ? 0.35 : 0.25).cgColor
        traceLayer.fillColor = nil
        traceLayer.lineWidth = 1.5
        traceLayer.lineCap = .round

        accentLayer.fillColor = UIColor.systemGreen.withAlphaComponent(isDark ? 0.92 : 0.85).cgColor
        layer.shadowOpacity = isDark ? 0.42 : 0.14
    }

    private func rebuildCircuitTraces() {
        let size = cardView.bounds.size
        guard size.width > 0, size.height > 0 else { return }

        let path = UIBezierPath()
        // Subtle corner PCB traces
        path.move(to: CGPoint(x: 12, y: 24))
        path.addLine(to: CGPoint(x: 24, y: 24))
        path.addLine(to: CGPoint(x: 30, y: 18))

        path.move(to: CGPoint(x: size.width - 12, y: size.height - 24))
        path.addLine(to: CGPoint(x: size.width - 24, y: size.height - 24))
        path.addLine(to: CGPoint(x: size.width - 30, y: size.height - 18))

        traceLayer.path = path.cgPath

        // Tiny glowing LED indicator pad in top-right corner
        let dotRect = CGRect(x: size.width - 22, y: 15, width: 7, height: 7)
        accentLayer.path = UIBezierPath(ovalIn: dotRect).cgPath
    }
}
