import SwiftUI
import MapKit
import UIKit

struct BottomSheet: View {
    @Binding var sheetDetent: PresentationDetent
    @FocusState var isFocused: Bool
    
    @State private var searchText = ""
    
    var body: some View {
        ScrollView {
            
        }
        .safeAreaInset(edge: .top) {
            HStack(spacing: 10) {
                TextField("Search...", text: $searchText)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .glassEffect(.regular, in: .capsule)
                    .focused($isFocused)
                
                Button {
                    if isFocused {
                        isFocused = false
                    } else {
                        // Profile action
                    }
                } label: {
                    ZStack {
                        if isFocused {
                            Image(systemName: "xmark")
                                .font(.title2)
                                .fontWeight(.semibold)
                                .foregroundStyle(.primary)
                                .frame(width: 48, height: 48)
                                .glassEffect(in: .circle)
                                .transition(.blurReplace)
                        } else {
                            Text("XX")
                                .font(.title2.bold())
                                .foregroundStyle(.black)
                                .frame(width: 48, height: 48)
                                .glassEffect(in: .circle)
                                .transition(.blurReplace)
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .frame(height: 64)
            .padding(.top, 7)
        }
        .animation(
            .interpolatingSpring(duration: 0.3, bounce: 0, initialVelocity: 0),
            value: isFocused
        )
        .onChange(of: isFocused) { oldValue, newValue in
            sheetDetent = newValue ? .large : .height(350)
        }
    }
}

private struct SheetToolbarPosition: Equatable {
    let bottom: CGFloat
    let opacity: Double
    let compactTrailingInset: CGFloat
}

private struct SheetToolbarPositionReader: UIViewRepresentable {
    let trackedHeight: CGFloat
    let onChange: (SheetToolbarPosition) -> Void

    func makeUIView(context: Context) -> PositionView {
        let view = PositionView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: PositionView, context: Context) {
        view.trackedHeight = trackedHeight
        view.onChange = onChange
    }

    final class PositionView: UIView {
        var trackedHeight: CGFloat = 0
        var onChange: ((SheetToolbarPosition) -> Void)?

        private var displayLink: CADisplayLink?
        private weak var presentedSheet: UIView?
        private var previousSample: (time: CFTimeInterval, top: CGFloat)?
        private var previousPosition: SheetToolbarPosition?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            displayLink?.invalidate()
            displayLink = nil
            presentedSheet = nil
            previousSample = nil
            previousPosition = nil
            guard window != nil else { return }

            let displayLink = CADisplayLink(target: self, selector: #selector(updatePosition(_:)))
            displayLink.add(to: .main, forMode: .common)
            self.displayLink = displayLink
        }

        @objc private func updatePosition(_ displayLink: CADisplayLink) {
            guard let window, let windowLayer = window.layer.presentation(), bounds.height > 0 else { return }
            if presentedSheet == nil {
                presentedSheet = enclosingSheet()
            }
            guard let presentedSheet, let presentation = presentedSheet.layer.presentation() else { return }
            let modelSheetFrame = presentedSheet.convert(presentedSheet.bounds, to: window)
            guard !modelSheetFrame.isEmpty else { return }

            // At the compact detent, the content can extend above the native sheet edge.
            let sheetTop = presentation.convert(presentation.bounds, to: windowLayer).minY
            let nextTop = projectedTop(from: sheetTop, displayLink: displayLink)
            let contentScale = convert(bounds, to: window).height / bounds.height
            let trackingLimit = modelSheetFrame.minY + (bounds.height - trackedHeight) * contentScale
            let distancePastLimit = max(trackingLimit - nextTop, 0)

            // The sheet starts at its compact detent. Keep that inset as it widens.
            let compactTrailingInset = previousPosition?.compactTrailingInset
                ?? max(window.bounds.maxX - modelSheetFrame.maxX, 0)
            let position = SheetToolbarPosition(
                bottom: max(nextTop, trackingLimit),
                opacity: Double(1 - min(distancePastLimit / 50, 1)),
                compactTrailingInset: compactTrailingInset
            )

            guard position != previousPosition else { return }
            previousPosition = position
            onChange?(position)
        }

        private func enclosingSheet() -> UIView? {
            var responder = next
            while let current = responder {
                if let controller = current as? UIViewController,
                   let sheet = controller.sheetPresentationController?.presentedView,
                   isDescendant(of: sheet) {
                    return sheet
                }
                responder = current.next
            }
            return nil
        }

        private func projectedTop(from sheetTop: CGFloat, displayLink: CADisplayLink) -> CGFloat {
            let sampleTime = displayLink.timestamp
            defer { previousSample = (sampleTime, sheetTop) }
            guard let previousSample, sampleTime > previousSample.time else { return sheetTop }

            // SwiftUI applies the toolbar offset on the next display refresh.
            let sampleInterval = sampleTime - previousSample.time
            let nextInterval = displayLink.targetTimestamp - sampleTime
            let progress = min(nextInterval / sampleInterval, 1)
            return sheetTop + (sheetTop - previousSample.top) * progress
        }
    }
}

#Preview {
    BottomSheetPreview()
}

struct BottomSheetPreview: View {
    @State private var showBottomSheet = true
    @State private var sheetDetent: PresentationDetent = .height(80)
    @State private var toolbarPosition: SheetToolbarPosition?
    @State private var safeAreaBottomInset: CGFloat = 0
    private let toolbarTrackingLimit: CGFloat = 350
    private let toolbarGap: CGFloat = 15
    
    @ViewBuilder
    func BottomFloatingToolBar() -> some View {
        VStack(spacing: 35) {
            Button {
                
            } label: {
                Image(systemName: "car.fill")
            }
            
            Button {
                
            } label: {
                Image(systemName: "location")
            }
        }
        .font(.title3)
        .foregroundStyle(.primary)
        .padding(.vertical, 20)
        .padding(.horizontal, 10)
        .glassEffect(.regular, in: .capsule)
    }
    
    var body: some View {
        Map()
            .safeAreaInset(edge: .bottom) {
                // Move Apple Maps Legal copyright symbol up
                Rectangle()
                    .foregroundStyle(.clear)
                    .frame(height: 55)
            }
            .sheet(isPresented: $showBottomSheet) {
                BottomSheet(sheetDetent: $sheetDetent)
                    .presentationDetents([.height(80), .height(toolbarTrackingLimit), .large], selection: $sheetDetent)
                    .presentationBackgroundInteraction(.enabled)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        SheetToolbarPositionReader(trackedHeight: toolbarTrackingLimit + safeAreaBottomInset) {
                            toolbarPosition = $0
                        }
                    }
                    .ignoresSafeArea(edges: .bottom)
                    .interactiveDismissDisabled()
            }
            .overlay {
                GeometryReader { geometry in
                    let mapBottom = geometry.frame(in: .global).maxY
                    let toolbarBottom = toolbarPosition?.bottom ?? mapBottom

                    BottomFloatingToolBar()
                        .opacity(toolbarPosition?.opacity ?? 0)
                        .padding(.trailing, toolbarPosition?.compactTrailingInset ?? 0)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .offset(y: toolbarBottom - mapBottom - toolbarGap)
                }
            }
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.safeAreaInsets.bottom
            } action: { newValue in
                safeAreaBottomInset = newValue
            }
    }
}
