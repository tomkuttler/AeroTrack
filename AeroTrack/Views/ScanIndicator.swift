import SwiftUI

enum ScanIndicatorStyle: String {
    case compact, expanded

    static let settingsKey = "scanIndicatorStyle"
    static let defaultStyle: Self = .compact
}

struct ScanIndicator: View {
    struct Details {
        let aircraftCount: Int
        let coverage: ScanArea.Coverage?

        var radiusLabel: Text {
            if let coverage { return Text("\(coverage.radius) NM radius") }
            return Text("Scan radius unavailable")
        }
    }

    let activity: ScanActivity
    let errorMessage: String?
    let details: Details?
    var onShowError: ((String) -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visibleError: String? { activity.isFetching ? nil : errorMessage }

    var body: some View {
        indicator
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Flight data")
            .accessibilityValue(accessibilityStatus)
            .accessibilityHidden(visibleError != nil && onShowError != nil)
            .allowsHitTesting(false)
            .frame(minWidth: 44, minHeight: 44, alignment: .topLeading)
            .overlay {
                if let visibleError, let onShowError {
                    Button {
                        onShowError(visibleError)
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show scan error")
                    .accessibilityValue(accessibilityStatus)
                }
            }
    }

    @ViewBuilder private var indicator: some View {
        if let details {
            HStack(spacing: 8) {
                animatedDot.frame(width: 20, height: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(details.aircraftCount) aircraft")
                        .font(.subheadline.weight(.semibold))
                    details.radiusLabel
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .monospacedDigit()
            }
            .padding(.leading, 10)
            .padding(.trailing, 16)
            .padding(.vertical, 6)
            .glassEffect(.regular, in: .capsule)
        } else {
            animatedDot
                .frame(width: 24, height: 24)
                .glassEffect(.regular, in: .circle)
        }
    }

    private var animatedDot: some View {
        Group {
            if reduceMotion {
                dot(progress: 1)
            } else {
                KeyframeAnimator(initialValue: 1.0, trigger: activity.pulseStartedAt) { progress in
                    dot(progress: progress)
                } keyframes: { progress in
                    let start = progress < 1 ? progress : 0
                    MoveKeyframe(start)
                    LinearKeyframe(1.0, duration: (1 - start) * ScanActivity.pulseDuration)
                }
            }
        }
    }

    private func dot(progress: Double) -> some View {
        let color: Color = if visibleError != nil {
            .red
        } else if activity.isFetching || progress < 1 {
            .green
        } else {
            .secondary
        }
        let remaining = 1 - progress
        return ZStack {
            Circle()
                .fill(color)
                .scaleEffect(1 + 1.5 * (1 - remaining * remaining))
                .opacity(0.5 * remaining)
            Circle().fill(color)
        }
        .frame(width: 8, height: 8)
    }

    private var accessibilityStatus: Text {
        let status: Text = if visibleError != nil {
            Text("Scan failed")
        } else if activity.isFetching {
            Text("Fetching aircraft")
        } else {
            Text("Waiting for the next scan")
        }
        guard let details else { return status }
        return Text("\(status), \(details.aircraftCount) aircraft, \(details.radiusLabel)")
    }
}

extension View {
    func scanErrorAlert(message: Binding<String?>) -> some View {
        let isPresented = Binding(
            get: { message.wrappedValue != nil },
            set: { if !$0 { message.wrappedValue = nil } }
        )
        return alert("Unable to refresh flights", isPresented: isPresented, presenting: message.wrappedValue) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
    }
}

#Preview("Compact", traits: .sizeThatFitsLayout) {
    ScanIndicatorStatePreviews(details: nil)
}

#Preview("Expanded", traits: .sizeThatFitsLayout) {
    ScanIndicatorStatePreviews(details: .init(
        aircraftCount: 42,
        coverage: .init(radius: 60, isPartial: false)
    ))
}

#Preview("Expanded without scan coverage", traits: .sizeThatFitsLayout) {
    ScanIndicator(activity: ScanActivity(), errorMessage: nil, details: .init(aircraftCount: 0, coverage: nil))
        .padding()
}

private struct ScanIndicatorStatePreviews: View {
    let details: ScanIndicator.Details?
    @State private var alertMessage: String?

    private static let activeScan: ScanActivity = {
        var activity = ScanActivity()
        activity.start(UUID(), at: .now)
        return activity
    }()

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
            GridRow {
                Text("Idle")
                ScanIndicator(activity: ScanActivity(), errorMessage: nil, details: details)
            }
            GridRow {
                Text("Fetching")
                ScanIndicator(activity: Self.activeScan, errorMessage: nil, details: details)
            }
            GridRow {
                Text("Error")
                ScanIndicator(activity: ScanActivity(), errorMessage: "The request timed out.", details: details) {
                    alertMessage = $0
                }
            }
        }
        .padding()
        .scanErrorAlert(message: $alertMessage)
    }
}
