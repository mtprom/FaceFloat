import AppKit
import SwiftUI

/// Right side of the control window: status, her face, tracking, appearance and general
/// settings, as a grouped form.
struct ControlSidebar: View {
    @ObservedObject var model: ControlViewModel

    var body: some View {
        Form {
            statusSection
            identitySection
            trackingSection
            appearanceSection
            generalSection
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    // MARK: Status

    private var statusSection: some View {
        Section("Status") {
            HStack(spacing: 8) {
                Circle()
                    .fill(model.statusColor)
                    .frame(width: 9, height: 9)
                Text(model.statusTitle)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .help(model.statusTitle)
                Spacer(minLength: 0)
            }

            HStack {
                Button {
                    model.toggleRunning()
                } label: {
                    Label(model.isRunning ? "Pause" : "Start",
                          systemImage: model.isRunning ? "pause.fill" : "play.fill")
                }
                .controlSize(.regular)
                Spacer()
                Button(role: .destructive) {
                    NSApp.terminate(nil)
                } label: {
                    Label("Quit", systemImage: "power")
                }
                .controlSize(.regular)
                .help("Quit FaceFloat (⌘Q)")
            }

            Toggle("Floating head", isOn: Binding(
                get: { model.isHeadVisible },
                set: { model.setHeadVisible($0) }
            ))
            .help("⌃⌥F also shows or hides the head")
        }
    }

    // MARK: Her face

    private var identitySection: some View {
        Section("Her face") {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: enrolled ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.questionmark")
                    .foregroundColor(enrolled ? .green : .secondary)
                    .font(.system(size: 15))
                Text(enrollmentText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }

            if let ignored = model.ignoredSamples {
                LabeledContent("Ignored faces") {
                    Text(Self.samplesText(ignored))
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Button(role: .destructive) {
                    model.forgetHerFace()
                } label: {
                    Label("Forget her face", systemImage: "trash")
                }
                .controlSize(.regular)
                .help("Forgets her face and the ignored faces. It re-learns automatically.")
                Spacer()
            }
        }
    }

    private var enrolled: Bool {
        (model.identitySamples ?? 0) > 0
    }

    private var enrollmentText: String {
        guard let samples = model.identitySamples else {
            return "Shows up once a FaceTime call is being captured."
        }
        if samples == 0 {
            return "Not enrolled yet — it learns automatically after a few seconds, or click her face."
        }
        return "Enrolled: \(Self.samplesText(samples))"
    }

    private static func samplesText(_ count: Int) -> String {
        switch count {
        case 0: return "None"
        case 1: return "1 sample"
        default: return "\(count) samples"
        }
    }

    // MARK: Tracking

    private var trackingSection: some View {
        Section("Tracking") {
            SliderRow(title: "Strictness",
                      value: $model.strictness,
                      range: 0...1,
                      minLabel: "Relaxed",
                      maxLabel: "Strict",
                      valueText: "\(Int((model.strictness * 100).rounded()))%")
                .help("Higher rejects blankets, posters and patterns, but may drop her briefly in bad light.")

            Picker("Self-view", selection: $model.selfViewZone) {
                ForEach(SelfViewZone.allCases, id: \.self) { zone in
                    Text(zone.label).tag(zone)
                }
            }
            .help("Where your own small video tile sits in the FaceTime window. Faces there are ignored.")

            SliderRow(title: "Smoothing",
                      value: $model.smoothing,
                      range: 0.05...1,
                      minLabel: "Steady",
                      maxLabel: "Responsive")

            SliderRow(title: "Framing",
                      value: $model.headPadding,
                      range: 1.4...3.2,
                      minLabel: "Face",
                      maxLabel: "Shoulders",
                      valueText: String(format: "%.1f×", model.headPadding))
        }
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        Section("Appearance") {
            SliderRow(title: "Size",
                      value: $model.overlayDiameter,
                      range: 120...480,
                      minLabel: "Small",
                      maxLabel: "Large",
                      valueText: "\(Int(model.overlayDiameter.rounded())) pt")

            Toggle("Cut out background (PNG mode)", isOn: $model.cutoutEnabled)

            Toggle("Sticker outline", isOn: $model.cutoutOutline)
                .disabled(!model.cutoutEnabled)

            Picker("Shape", selection: $model.shape) {
                Text("Circle").tag(OverlayShape.circle)
                Text("Rounded").tag(OverlayShape.roundedSquare)
            }
            .pickerStyle(.segmented)
            .disabled(model.cutoutEnabled)
            .help(Text(model.cutoutEnabled ? "Turn off PNG mode to use a shape" as String : ""))

            SliderRow(title: "Hover fade",
                      value: $model.hoverOpacity,
                      range: 0.1...1,
                      minLabel: "Faint",
                      maxLabel: "Solid",
                      valueText: "\(Int((model.hoverOpacity * 100).rounded()))%")
                .help("Opacity of the head while the pointer is over it")

            Toggle("Click-through", isOn: $model.clickThrough)
                .help("Clicks pass through the head to the movie")
        }
    }

    // MARK: General

    private var generalSection: some View {
        Section {
            HStack {
                Button {
                    model.openScreenRecordingSettings()
                } label: {
                    Label("Open Screen Recording Settings", systemImage: "lock.shield")
                }
                .controlSize(.regular)
                Spacer()
            }

            Toggle("Show window at launch", isOn: $model.showWindowAtLaunch)

            HStack(spacing: 6) {
                Image(systemName: "keyboard")
                Text("⌃⌥F shows/hides the head")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Components

/// Title + current value, a slider, and captions for both ends.
private struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let minLabel: String
    let maxLabel: String
    var valueText: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                Spacer()
                if let valueText {
                    Text(valueText)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            Slider(value: $value, in: range)
                .labelsHidden()
            HStack {
                Text(minLabel)
                Spacer()
                Text(maxLabel)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
