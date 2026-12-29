import AppKit
import CircuitCanvas
import CircuitCore
import CircuitEngine
import SwiftUI

public struct StudioContentView: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var canvasController: CanvasController
    @ObservedObject var simulationStore: SimulationStore
    @ObservedObject var settings: StudioSettings

    /// Gap between floating panels and the window edge.
    private let inset: CGFloat = 10

    public init(viewModel: StudioViewModel) {
        self.viewModel = viewModel
        self.canvasController = viewModel.canvasController
        self.simulationStore = viewModel.simulationStore
        self.settings = viewModel.settings
    }

    public var body: some View {
        GeometryReader { proxy in
            ZStack {
                CircuitCanvasRepresentable(
                    document: viewModel.document,
                    snapshot: simulationStore.snapshot,
                    tool: viewModel.tool,
                    selection: viewModel.selection,
                    displayOptions: viewModel.displayOptions,
                    callbacks: viewModel.makeCanvasCallbacks(),
                    controller: canvasController,
                    isSimulating: viewModel.isSimulating
                )

                panels
                    .padding(inset)
            }
            .onAppear {
                reportViewport(proxy.size)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { viewModel.zoomToFit() }
            }
            .onChange(of: proxy.size) { _, size in reportViewport(size) }
            .onChange(of: viewportKey) { _, _ in reportViewport(proxy.size) }
        }
        .ignoresSafeArea()
        .navigationTitle(viewModel.document.title.isEmpty ? "Breadboard Studio" : viewModel.document.title)
        .onAppear { applyAppearance() }
        .onChange(of: settings.theme) { _, _ in applyAppearance() }
        .sheet(isPresented: $viewModel.showTemplatesSheet) {
            TemplatesSheetView(viewModel: viewModel)
                .tint(settings.accentColor)
        }
        .sheet(isPresented: $viewModel.showCreateICSheet) {
            CreateSubcircuitSheet(viewModel: viewModel)
                .tint(settings.accentColor)
        }
    }

    // MARK: - Floating Panels

    private var panels: some View {
        HStack(alignment: .top, spacing: inset) {
            if viewModel.showLeftSidebar {
                VStack(spacing: 0) {
                    // Room for the window's traffic lights.
                    Color.clear.frame(height: 24)
                    ComponentSidebarView(viewModel: viewModel)
                        .id(settings.accent)
                }
                .frame(width: settings.leftSidebarWidth)
                .glassPanel()
                .overlay(alignment: .trailing) {
                    SidebarResizeHandle(
                        width: $settings.leftSidebarWidth,
                        range: StudioSettings.leftWidthRange,
                        direction: 1
                    )
                    .offset(x: inset / 2 + 4)
                }
                .zIndex(1)
            }

            VStack(spacing: 8) {
                StudioControlBar(viewModel: viewModel, canvasController: canvasController, settings: settings)
                    // Clear the traffic lights when the library is collapsed.
                    .padding(.leading, viewModel.showLeftSidebar ? 0 : 74)

                if let toast = viewModel.statusToast {
                    HStack(spacing: 7) {
                        Image(systemName: "bolt.circle.fill")
                            .foregroundStyle(settings.accentColor)
                        Text(toast)
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: StudioTheme.cardRadius, style: .continuous))
                    .allowsHitTesting(false)
                }

                Spacer(minLength: 0)

                if viewModel.showOscilloscopeDrawer {
                    OscilloscopeDrawerView(viewModel: viewModel)
                        .glassPanel()
                }

                StudioStatusBar(viewModel: viewModel, simulationStore: simulationStore)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if viewModel.showRightSidebar {
                InspectorSidebarView(viewModel: viewModel)
                    .id(settings.accent)
                    .frame(width: settings.rightSidebarWidth)
                    .glassPanel()
                    .overlay(alignment: .leading) {
                        SidebarResizeHandle(
                            width: $settings.rightSidebarWidth,
                            range: StudioSettings.rightWidthRange,
                            direction: -1
                        )
                        .offset(x: -(inset / 2 + 4))
                    }
                    .zIndex(1)
            }
        }
    }

    // MARK: - Helpers

    private var viewportKey: [Double] {
        [
            viewModel.showLeftSidebar ? settings.leftSidebarWidth : 0,
            viewModel.showRightSidebar ? settings.rightSidebarWidth : 0,
            viewModel.showOscilloscopeDrawer ? 213 : 0,
        ]
    }

    private func reportViewport(_ size: CGSize) {
        let key = viewportKey
        viewModel.canvasSize = size
        viewModel.unobstructedCanvasSize = CGSize(
            width: size.width - key[0] - key[1] - inset * 4,
            height: size.height - key[2] - 110
        )
    }

    private func applyAppearance() {
        switch settings.theme {
        case .system: NSApp.appearance = nil
        case .dark:   NSApp.appearance = NSAppearance(named: .darkAqua)
        case .light:  NSApp.appearance = NSAppearance(named: .aqua)
        }
    }
}

// MARK: - Sidebar Resize Handle

private struct SidebarResizeHandle: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    /// `1` when dragging right widens the panel, `-1` when dragging left does.
    let direction: Double

    @State private var startWidth: Double?
    @State private var isHovered = false

    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Color.primary.opacity(isHovered || startWidth != nil ? 0.35 : 0))
            .frame(width: 3, height: 44)
            .frame(width: 10)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .onHover { isHovered = $0 }
            .gesture(
                // Global space: the handle moves with the edge being dragged.
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = startWidth ?? width
                        startWidth = start
                        let proposed = start + value.translation.width * direction
                        width = min(range.upperBound, max(range.lowerBound, proposed))
                    }
                    .onEnded { _ in startWidth = nil }
            )
            .accessibilityLabel("Resize sidebar")
            .accessibilityValue("\(Int(width)) points")
            .accessibilityAdjustableAction { adjustment in
                let delta: Double = adjustment == .increment ? 10 : -10
                width = min(range.upperBound, max(range.lowerBound, width + delta))
            }
    }
}
