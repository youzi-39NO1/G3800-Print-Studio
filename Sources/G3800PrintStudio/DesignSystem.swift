import SwiftUI
import AppKit
import G3800Core

enum Metrics {
    static let inspectorWidth: CGFloat = 320
}

// MARK: - Workspace: canvas on the left, inspector on the right, pinned actions at the bottom

struct Workspace<Canvas: View, Inspector: View, Footer: View>: View {
    private let canvas: Canvas
    private let inspector: Inspector
    private let footer: Footer

    init(
        @ViewBuilder canvas: () -> Canvas,
        @ViewBuilder inspector: () -> Inspector,
        @ViewBuilder footer: () -> Footer
    ) {
        self.canvas = canvas()
        self.inspector = inspector()
        self.footer = footer()
    }

    var body: some View {
        HStack(spacing: 0) {
            canvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .underPageBackgroundColor))

            Divider()

            VStack(spacing: 0) {
                inspector
                    .frame(maxHeight: .infinity)
                Divider()
                footer
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
            }
            .frame(width: Metrics.inspectorWidth)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }
}

struct InspectorForm<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
    }
}

// MARK: - Empty canvas

struct EmptyCanvas: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var isTargeted: Bool = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 44, weight: .ultraLight))
                .foregroundStyle(.tertiary)

            VStack(spacing: 6) {
                Text(title)
                    .font(.title3.weight(.medium))
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .controlSize(.large)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(20)
            }
        }
    }
}

// MARK: - Small building blocks

struct PageNavigator: View {
    @Binding var index: Int
    let count: Int

    var body: some View {
        HStack(spacing: 12) {
            Button {
                index = max(0, index - 1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(index == 0)

            Text("\(index + 1) / \(count)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)

            Button {
                index = min(count - 1, index + 1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(index >= count - 1)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: Capsule())
        .padding(.bottom, 18)
    }
}

struct FooterStatus: View {
    let text: String
    var busy: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            if busy {
                ProgressView()
                    .controlSize(.small)
            }
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    let format: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if let step {
                Slider(value: $value, in: range, step: step)
            } else {
                Slider(value: $value, in: range)
            }
        }
    }
}

struct ToastView: View {
    let message: String
    let isError: Bool

    var body: some View {
        HStack(spacing: 8) {
            if isError {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(.red)
            }
            Text(message)
                .font(.callout)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }
}

struct StatusDot: View {
    let state: PrinterConnectionState

    var body: some View {
        Circle()
            .fill(state.tint)
            .frame(width: 7, height: 7)
    }
}

extension PrinterConnectionState {
    var tint: Color {
        switch self {
        case .idle: return .green
        case .printing: return .blue
        case .paused: return .orange
        case .unknown: return .secondary
        }
    }
}

extension PrinterInfo {
    var shortName: String {
        queueName.replacingOccurrences(of: "_", with: " ")
    }

    var connectionLabel: String {
        if isUSB { return "USB" }
        let u = uri.lowercased()
        if u.contains("canonijnetwork") || u.contains("dnssd") || u.hasPrefix("ipp") || u.hasPrefix("socket") || u.hasPrefix("lpd") {
            return "网络"
        }
        return "本地"
    }
}

extension View {
    func paperShadow() -> some View {
        shadow(color: .black.opacity(0.10), radius: 1, y: 0.5)
            .shadow(color: .black.opacity(0.16), radius: 16, y: 6)
    }
}
