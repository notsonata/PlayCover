//
//  Keymapping.swift
//  PlayCover
//
//  Created by Isaac Marovitz on 23/08/2022.
//

import Foundation

struct KeyModelTransform: Codable {
    var size: CGFloat
    var xCoord: CGFloat
    var yCoord: CGFloat
    /// Edge the element keeps its distance to when the window's shape differs from the keymap's
    /// layoutAspect: "left", "center" or "right". Missing means worked out from the position.
    var horizontalAnchor: String?
    /// "top", "center" or "bottom"; missing means worked out from the position
    var verticalAnchor: String?
}

/// A button's behavior (tap, toggle, turbo, swipe...). PlayTools acts on it; PlayCover only keeps it
/// when importing and exporting keymaps, so the kind stays a plain string.
struct ButtonBehaviorModel: Codable {
    var kind: String
    var direction: Int?
}

/// How PlayTools shows an element: as a label in the editor, and while playing
struct ElementDisplayModel: Codable {
    var label: Bool?
    var inGame: Bool?
}

struct ButtonModel: Codable {
    var keyCode: Int
    var keyName: String
    var transform: KeyModelTransform
    var behavior: ButtonBehaviorModel?
    var display: ElementDisplayModel?
    /// Screen detector (set in the keymap editor) that must be on screen for this to work
    var activeWhen: String?

    init(keyCode: Int, keyName: String, transform: KeyModelTransform, behavior: ButtonBehaviorModel? = nil,
         display: ElementDisplayModel? = nil, activeWhen: String? = nil) {
        self.keyCode = keyCode
        self.keyName = keyName.isEmpty ? KeyCodeNames.keyCodes[keyCode] ?? "Btn" : keyName
        self.transform = transform
        self.behavior = behavior
        self.display = display
        self.activeWhen = activeWhen
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(keyCode: try container.decode(Int.self, forKey: .keyCode),
                  keyName: try container.decodeIfPresent(String.self, forKey: .keyName) ?? "",
                  transform: try container.decode(KeyModelTransform.self, forKey: .transform),
                  behavior: try container.decodeIfPresent(ButtonBehaviorModel.self, forKey: .behavior),
                  display: try container.decodeIfPresent(ElementDisplayModel.self, forKey: .display),
                  activeWhen: try container.decodeIfPresent(String.self, forKey: .activeWhen))
    }
}

enum JoystickMode: Int, Codable {
    case FIXED
    case FLOATING
}

struct JoystickModel: Codable {
    var upKeyCode: Int
    var rightKeyCode: Int
    var downKeyCode: Int
    var leftKeyCode: Int
    var keyName: String
    var transform: KeyModelTransform
    var mode: JoystickMode
    var display: ElementDisplayModel?
    var activeWhen: String?

    init(upKeyCode: Int,
         rightKeyCode: Int,
         downKeyCode: Int,
         leftKeyCode: Int,
         keyName: String,
         transform: KeyModelTransform,
         mode: JoystickMode,
         display: ElementDisplayModel? = nil,
         activeWhen: String? = nil) {
        self.display = display
        self.activeWhen = activeWhen
        self.upKeyCode = upKeyCode
        self.rightKeyCode = rightKeyCode
        self.downKeyCode = downKeyCode
        self.leftKeyCode = leftKeyCode
        self.keyName = keyName
        self.transform = transform
        self.mode = mode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(upKeyCode: try container.decode(Int.self, forKey: .upKeyCode),
                  rightKeyCode: try container.decode(Int.self, forKey: .rightKeyCode),
                  downKeyCode: try container.decode(Int.self, forKey: .downKeyCode),
                  leftKeyCode: try container.decode(Int.self, forKey: .leftKeyCode),
                  keyName: try container.decodeIfPresent(String.self, forKey: .keyName) ?? "Keyboard",
                  transform: try container.decode(KeyModelTransform.self, forKey: .transform),
                  mode: try container.decodeIfPresent(JoystickMode.self, forKey: .mode) ?? .FIXED,
                  display: try container.decodeIfPresent(ElementDisplayModel.self, forKey: .display),
                  activeWhen: try container.decodeIfPresent(String.self, forKey: .activeWhen))
    }
}

struct MouseAreaModel: Codable {
    var keyName: String
    var transform: KeyModelTransform
    /// Camera's own mouse sensitivity (1 to 100), set in the keymap editor. Missing uses the game setting.
    var sensitivity: CGFloat?
    var display: ElementDisplayModel?
    var activeWhen: String?

    init(keyName: String, transform: KeyModelTransform, sensitivity: CGFloat? = nil,
         display: ElementDisplayModel? = nil, activeWhen: String? = nil) {
        self.keyName = keyName
        self.transform = transform
        self.sensitivity = sensitivity
        self.display = display
        self.activeWhen = activeWhen
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(keyName: try container.decodeIfPresent(String.self, forKey: .keyName) ?? "Mouse",
                  transform: try container.decode(KeyModelTransform.self, forKey: .transform),
                  sensitivity: try container.decodeIfPresent(CGFloat.self, forKey: .sensitivity),
                  display: try container.decodeIfPresent(ElementDisplayModel.self, forKey: .display),
                  activeWhen: try container.decodeIfPresent(String.self, forKey: .activeWhen))
    }
}

/// Text shown on screen by PlayTools, made in the keymap editor
struct TextLabelModel: Codable {
    var keyName: String?
    var text: String
    var transform: KeyModelTransform
    var display: ElementDisplayModel?
    var activeWhen: String?
}

struct Keymap: Codable {
    var buttonModels: [ButtonModel] = []
    var draggableButtonModels: [ButtonModel] = []
    var joystickModel: [JoystickModel] = []
    var mouseAreaModel: [MouseAreaModel] = []
    var labelModels: [TextLabelModel]?
    /// Game window width / height when the keymap was saved; missing means positions just stretch
    var layoutAspect: Double?
    var bundleIdentifier: String
    var version = "2.0.0"
}

struct KeymapConfig: Codable {
    var defaultKm: URL
    var keymapOrder: [URL]

    init(defaultKm: URL, keymapOrder: [URL]) {
        self.defaultKm = defaultKm
        self.keymapOrder = keymapOrder
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(defaultKm: try container.decode(URL.self, forKey: .defaultKm),
                  keymapOrder: try container.decodeIfPresent([URL].self, forKey: .keymapOrder) ?? [])
    }
}
