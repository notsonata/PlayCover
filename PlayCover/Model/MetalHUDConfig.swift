//
//  MetalHUDConfig.swift
//  PlayCover
//
//  Per-game layout of the Metal Performance HUD, passed to the game at launch as the
//  MTL_HUD_* environment variables Apple documents in "Customizing the Metal Performance HUD".
//

import Foundation

struct MetalHUDConfig: Codable, Equatable {
    /// Metrics to show, in order. Empty means the HUD's own default set.
    var elements: [String] = []
    var alignment = "topright"
    /// Width of the HUD as a fraction of the game's drawable width
    var scale = 0.2
    var opacity = 1.0
    var showMetricsRange = false
    var hideMenuBar = false

    static let alignments: [(value: String, name: String)] = [
        ("topleft", "Top Left"), ("topcenter", "Top Center"), ("topright", "Top Right"),
        ("centerleft", "Center Left"), ("centered", "Center"), ("centerright", "Center Right"),
        ("bottomleft", "Bottom Left"), ("bottomcenter", "Bottom Center"), ("bottomright", "Bottom Right")
    ]

    static let metrics: [(value: String, name: String)] = [
        ("fps", "FPS"),
        ("fpsgraph", "FPS Graph"),
        ("frameinterval", "Frame Interval"),
        ("frameintervalgraph", "Frame Interval Graph"),
        ("frameintervalhistogram", "Frame Interval Histogram"),
        ("presentdelay", "Present Delay"),
        ("gputime", "GPU Time"),
        ("gputimeline", "GPU Timeline"),
        ("metalcpu", "Metal CPU Time"),
        ("memory", "Memory"),
        ("thermal", "Thermal State"),
        ("device", "Device"),
        ("layersize", "Layer Size"),
        ("layerscale", "Layer Scale"),
        ("framenumber", "Frame Number"),
        ("shaders", "Shader Compilation"),
        ("disk", "Disk"),
        ("rosetta", "Rosetta"),
        ("toplabeledcommandbuffers", "Top Command Buffers"),
        ("toplabeledencoders", "Top Encoders")
    ]

    static let fpsOnly = ["fps", "frameinterval"]
    static let performance = ["fps", "fpsgraph", "frameinterval", "gputime", "memory", "thermal"]

    /// The environment variables that apply this layout
    var environment: [String: String] {
        var env = [
            "MTL_HUD_ENABLED": "1",
            "MTL_HUD_ALIGNMENT": alignment,
            "MTL_HUD_SCALE": String(format: "%.2f", min(max(scale, 0.05), 1.0)),
            "MTL_HUD_OPACITY": String(format: "%.2f", min(max(opacity, 0.1), 1.0))
        ]
        if !elements.isEmpty {
            env["MTL_HUD_ELEMENTS"] = elements.joined(separator: ",")
        }
        if showMetricsRange {
            env["MTL_HUD_SHOW_METRICS_RANGE"] = "1"
        }
        if hideMenuBar {
            env["MTL_HUD_DISABLE_MENU_BAR"] = "1"
        }
        return env
    }
}
