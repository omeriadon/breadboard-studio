import UIKit

// MARK: - Background

/// The app icon's blue gradient and grid, filling the launch screen.
final class LaunchBackgroundView: UIView {
    private let gradient = CAGradientLayer()
    private let minorGrid = CAShapeLayer()
    private let majorGrid = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        gradient.startPoint = CGPoint(x: 0.5, y: 0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
        layer.addSublayer(gradient)
        for (grid, width, alpha) in [(minorGrid, 0.5, 0.09), (majorGrid, 1.0, 0.16)] {
            grid.fillColor = nil
            grid.lineWidth = width
            grid.strokeColor = UIColor(white: 1, alpha: alpha).cgColor
            layer.addSublayer(grid)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: LaunchBackgroundView, _) in
            self.applyAppearance()
        }
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func applyAppearance() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let top = isDark ? UIColor(red: 0.10, green: 0.24, blue: 0.56, alpha: 1)
            : UIColor(red: 0.20, green: 0.47, blue: 0.96, alpha: 1)
        let bottom = isDark ? UIColor(red: 0.03, green: 0.08, blue: 0.22, alpha: 1)
            : UIColor(red: 0.11, green: 0.26, blue: 0.59, alpha: 1)
        gradient.colors = [top.cgColor, bottom.cgColor]
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        let minor = UIBezierPath(), major = UIBezierPath()
        let step: CGFloat = 24
        // Counted from the middle, so the icon and title sit on a heavy line.
        let columns = Int(bounds.width / 2 / step) + 1
        for index in -columns...columns {
            let path = index.isMultiple(of: 4) ? major : minor
            let x = bounds.midX + CGFloat(index) * step
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: bounds.height))
        }
        for index in 0...(Int(bounds.height / step) + 1) {
            let path = index.isMultiple(of: 4) ? major : minor
            let y = CGFloat(index) * step
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: bounds.width, y: y))
        }
        minorGrid.path = minor.cgPath
        majorGrid.path = major.cgPath
        CATransaction.commit()
    }
}

// MARK: - Icon and Title

/// The app icon and name above the launch buttons, with the Join button in the corner.
final class LaunchHeroView: UIView {
    /// `AppIcon.icon` can't be loaded as an image, so this is the same icon exported from it.
    private let icon = UIImageView(image: UIImage(named: "LaunchIcon"))
    private let title = UILabel()
    private let stack = UIStackView()
    private let joinButton = UIButton(type: .system)

    var onJoin: (() -> Void)?

    private var columnConstraints: [NSLayoutConstraint] = []
    private var rowConstraints: [NSLayoutConstraint] = []
    private lazy var iconSize = icon.widthAnchor.constraint(equalToConstant: 96)

    /// The system puts the launch buttons a fixed share of the way down the window, so the
    /// window's height decides how much fits above them.
    private enum Arrangement {
        case large
        case medium
        case row
    }

    private var arrangement: Arrangement {
        guard let height = window?.bounds.height else { return .medium }
        return height >= 1120 ? .large : height >= 700 ? .medium : .row
    }
    private var appliedArrangement: Arrangement?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        // The background is blue in both appearances, so everything on it stays white.
        overrideUserInterfaceStyle = .dark

        title.text = "Breadboard Studio"
        title.textColor = .white
        title.accessibilityTraits = .header
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.7

        icon.contentMode = .scaleAspectFit
        icon.layer.shadowColor = UIColor.black.cgColor
        icon.layer.shadowOpacity = 0.25
        icon.layer.shadowRadius = 12
        icon.layer.shadowOffset = CGSize(width: 0, height: 6)

        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(title)
        addSubview(stack)

        joinButton.translatesAutoresizingMaskIntoConstraints = false
        joinButton.accessibilityLabel = "Join a Circuit"
        joinButton.addAction(UIAction { [weak self] _ in self?.onJoin?() }, for: .primaryActionTriggered)
        addSubview(joinButton)

        NSLayoutConstraint.activate([
            iconSize,
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            joinButton.topAnchor.constraint(equalTo: topAnchor),
            joinButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            joinButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            joinButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        columnConstraints = [
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
        ]
        rowConstraints = [
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.centerYAnchor.constraint(equalTo: joinButton.centerYAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: joinButton.leadingAnchor, constant: -8),
        ]

        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: LaunchHeroView, _) in
            self.arrange()
        }
        arrange()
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
            topAnchor.constraint(equalTo: superview.safeAreaLayoutGuide.topAnchor, constant: 4),
        ])
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if arrangement != appliedArrangement { arrange() }
    }

    /// Turning a device changes this view's size, but not always a trait.
    override func layoutSubviews() {
        super.layoutSubviews()
        if arrangement != appliedArrangement { arrange() }
    }

    /// Only the button takes touches, so the rest of the screen stays reachable.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        joinButton.frame.contains(point)
    }

    private func arrange() {
        let arrangement = arrangement
        appliedArrangement = arrangement
        let isColumn = arrangement != .row
        NSLayoutConstraint.deactivate(isColumn ? rowConstraints : columnConstraints)
        NSLayoutConstraint.activate(isColumn ? columnConstraints : rowConstraints)
        stack.axis = isColumn ? .vertical : .horizontal
        stack.spacing = arrangement == .medium ? 6 : 10
        (iconSize.constant, title.font) = switch arrangement {
        case .large: (120, .systemFont(ofSize: 36, weight: .bold))
        case .medium: (64, .systemFont(ofSize: 24, weight: .bold))
        case .row: (36, .systemFont(ofSize: 22, weight: .bold))
        }

        var configuration: UIButton.Configuration
        if #available(iOS 26.0, *) {
            configuration = .glass()
        } else {
            configuration = .gray()
        }
        configuration.image = UIImage(systemName: "person.2.wave.2")
        configuration.title = traitCollection.horizontalSizeClass == .regular ? "Join a Circuit" : nil
        configuration.imagePadding = 8
        configuration.baseForegroundColor = .white
        joinButton.configuration = configuration
    }
}
