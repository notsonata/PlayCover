//
//  MetalHUDSettingsView.swift
//  PlayCover
//
//  Per-game Metal Performance HUD layout: metrics, position, size and opacity.
//

import SwiftUI

struct MetalHUDSettingsView: View {
    @Binding var config: MetalHUDConfig
    @Binding var isPresented: Bool

    private var usesDefaultMetrics: Binding<Bool> {
        Binding(get: { config.elements.isEmpty },
                set: { config.elements = $0 ? [] : MetalHUDConfig.fpsOnly })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text("metalHUD.title", "Metal HUD for This Game"))
                .font(.headline)

            layoutSection
            Divider()
            metricsSection
            Divider()

            Toggle(text("metalHUD.range", "Show value ranges (last 1200 frames)"),
                   isOn: $config.showMetricsRange)
            Toggle(text("metalHUD.hideMenu", "Hide the Metal HUD menu in the menu bar"),
                   isOn: $config.hideMenuBar)

            Text(text("metalHUD.note",
                      "Applies when the game is opened from PlayCover. Relaunch the game to see changes."))
                .font(.caption)
                .foregroundColor(.secondary)

            HStack {
                Button(text("metalHUD.reset", "Reset")) {
                    config = MetalHUDConfig()
                }
                Spacer()
                Button(NSLocalizedString("button.OK", comment: "")) {
                    isPresented = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 420)
    }

    private var layoutSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(text("metalHUD.position", "Position"), selection: $config.alignment) {
                ForEach(MetalHUDConfig.alignments, id: \.value) { option in
                    Text(text("metalHUD.alignment.\(option.value)", option.name)).tag(option.value)
                }
            }
            HStack {
                Text(text("metalHUD.size", "Size"))
                Slider(value: $config.scale, in: 0.1...0.6)
                Text("\(Int(config.scale * 100))%")
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }
            HStack {
                Text(text("metalHUD.opacity", "Opacity"))
                Slider(value: $config.opacity, in: 0.1...1.0)
                Text("\(Int(config.opacity * 100))%")
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }
        }
    }

    private var metricsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(text("metalHUD.metrics", "Metrics"))
                Spacer()
                Button(text("metalHUD.preset.fps", "FPS Only")) {
                    config.elements = MetalHUDConfig.fpsOnly
                }
                Button(text("metalHUD.preset.performance", "Performance")) {
                    config.elements = MetalHUDConfig.performance
                }
            }
            Toggle(text("metalHUD.defaultMetrics", "Use the HUD's default metrics"), isOn: usesDefaultMetrics)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                                GridItem(.flexible(), alignment: .leading)],
                      alignment: .leading, spacing: 4) {
                ForEach(MetalHUDConfig.metrics, id: \.value) { metric in
                    Toggle(text("metalHUD.metric.\(metric.value)", metric.name), isOn: binding(for: metric.value))
                }
            }
            .disabled(config.elements.isEmpty)
        }
    }

    /// Adds or removes a metric, keeping the order of the metrics list
    private func binding(for metric: String) -> Binding<Bool> {
        Binding(
            get: { config.elements.contains(metric) },
            set: { isOn in
                var selected = Set(config.elements)
                if isOn { selected.insert(metric) } else { selected.remove(metric) }
                let ordered = MetalHUDConfig.metrics.map(\.value).filter(selected.contains)
                // Keep at least one metric, or the list would mean "default metrics"
                config.elements = ordered.isEmpty ? [metric] : ordered
            })
    }

    private func text(_ key: String, _ value: String) -> String {
        NSLocalizedString(key, value: value, comment: "")
    }
}
