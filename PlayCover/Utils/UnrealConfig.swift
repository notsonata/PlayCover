//
//  UnrealConfig.swift
//  PlayCover
//
//  Writes Unreal Engine config overrides into a game's data before it launches, so it renders
//  at a chosen height and frame rate. Each override is a marked block that PlayCover removes
//  again when the setting goes back to the game default. Files PlayCover didn't write the
//  same way, symlinks and edits inside the markers are left alone.
//

// Adapted from Mulg (https://github.com/k-war-meltdown/Mulg), GPL-3.0

// swiftlint:disable file_length
import Foundation

enum UnrealConfig {
    static let silverPalace = "com.elementagames.silverpalace.apple"

    struct RenderSize: Equatable {
        let width: Int
        let height: Int
    }

    /// Render width for a height and window aspect ratio, rounded to an even number
    static func renderSize(height: Int, aspectWidth: Int, aspectHeight: Int) -> RenderSize? {
        guard (1...16384).contains(height) else { return nil }
        let ratio: Double = aspectWidth > 0 && aspectHeight > 0
            ? Double(aspectWidth) / Double(aspectHeight) : 16.0 / 9.0
        // Clamp before converting: a very wide custom window would overflow Int
        let halfWidth: Double = min(max((Double(height) * ratio / 2).rounded(), 1), 8192)
        let width = Int(halfWidth) * 2
        return RenderSize(width: width, height: height)
    }

    /// Applies or removes the overrides for an Unreal game. Never throws: launching matters more.
    static func applyBeforeLaunch(bundle: URL, identifier: String, container: URL,
                                  renderSize: RenderSize?, frameRate: Int) {
        do {
            try prepare(data: container.appendingPathComponent("Data"), bundle: bundle,
                        identifier: identifier, size: renderSize, frameRate: frameRate > 0 ? frameRate : nil)
        } catch {
            Log.shared.log("Couldn't update Unreal config for \(identifier): \(error)", isError: true)
        }
    }

    /// Writes or removes the blocks in Data/Library/<Project>/Saved/Config/IOS.
    static func prepare(data: URL, bundle: URL, identifier: String, size: RenderSize?, frameRate: Int?) throws {
        guard let project = projectName(bundle: bundle, identifier: identifier) else { return }
        let wanted = size != nil || frameRate != nil
        let files = FileManager.default
        var directory = data
        for (index, part) in ["Library", project, "Saved", "Config", "IOS"].enumerated() {
            directory.appendPathComponent(part, isDirectory: true)
            if !files.fileExists(atPath: directory.path) {
                // Only create folders inside an existing Library, and only when there is something to write
                guard wanted, index >= 1 else { return }
                try files.createDirectory(at: directory, withIntermediateDirectories: false)
            }
            let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink == false else { return }
        }
        // Each file is restored on its own, even if the other one fails
        do {
            try prepareEngine(directory: directory, silver: identifier == silverPalace,
                              size: size, frameRate: frameRate)
        } catch {
            try? UnrealFrameLimit.prepare(directory: directory, target: frameRate)
            throw error
        }
        try UnrealFrameLimit.prepare(directory: directory, target: frameRate)
    }

    private static func projectName(bundle: URL, identifier: String) -> String? {
        if identifier == silverPalace { return "SilverPalace" }
        for name in ["uecommandline.txt", "ue4commandline.txt"] {
            let url = bundle.appendingPathComponent(name)
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let count = values.fileSize, count <= 65536,
                  let line = try? String(contentsOf: url, encoding: .utf8) else { continue }
            // Only accept the project's base name, never a path from the bundle
            let pattern = #"(?i)(?:^|(?<=[/\\="\s]))[a-z0-9_-]+\.uproject(?=["\s]|$)"#
            if let match = line.range(of: pattern, options: .regularExpression) {
                return String(line[match].dropLast(".uproject".count))
            }
        }
        return nil
    }

    /// Decodes UTF-8 text without NUL bytes. Decoding drops a byte order mark, so it is put back
    /// to write the file out unchanged.
    static func decodeUTF8(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else { return nil }
        let bom = data.starts(with: [0xEF, 0xBB, 0xBF]) && !text.hasPrefix("\u{feff}")
        return bom ? "\u{feff}" + text : text
    }

    // MARK: Engine.ini

    private static let start = "\n; PlayCover Unreal resolution begin\n"
    private static let end = "; PlayCover Unreal resolution end\n"
    private static let rateStart = "\n; PlayCover Unreal frame rate begin\n"
    private static let rateEnd = "; PlayCover Unreal frame rate end\n"
    private static let emptyMarker = "; PlayCover restore empty Engine.ini\n"

    /// Pins the render size and screen percentages, and turns off half-resolution effects.
    /// The game keeps its own rendering and anti-aliasing methods.
    static func block(width: Int, height: Int, silver: Bool) -> String {
        // Silver Palace has its own height overrides that win over the stock screen percentages
        let game = silver ? """
        r.CustomScreenPercentage=\(height)
        r.BaseHeightScreenPercentage=100 \(height)
        r.RayTracing.BaseHeightScreenPercentage=100 \(height)
        r.PostProcessAAQuality=4
        r.ShadowQuality=5
        r.LightFunctionQuality=1

        """ : ""
        let effects = effectsBlock(width: width, height: height)
        // Silver Palace's character shadow mask and fog are scaled separately
        let lighting = silver ? """
        r.Cartoon.Mobile.SpecialMaskShadow.HalfRes=0
        r.Mobile.UseDeferredShadowShading=1
        r.Mobile.UseDeferredProbeGIShading=1
        r.Mobile.UseDeferredSkyReflection=1
        r.Mobile.DistantShadow.Enabled=1
        r.SPFogVRS=0
        r.SPFogVRCS=0

        """ : ""
        // Unreal derives the other mobile axis from the viewport
        return start + """
        [SystemSettings]
        r.SetRes=\(width)x\(height)
        r.Mobile.DesiredResX=0
        r.Mobile.DesiredResY=\(height)
        r.ScreenPercentage=100
        r.SecondaryScreenPercentage.GameViewport=100
        r.DynamicRes.OperationMode=0
        r.DynamicRes.MinScreenPercentage=100
        r.DynamicRes.MaxScreenPercentage=100
        r.ScreenPercentage.Default.Mobile.Mode=0
        r.ScreenPercentage.Default=100

        """ + game + effects + lighting + end
    }

    /// Full-resolution effects and larger shadow maps. Shadow maps are square, so only their limits rise.
    private static func effectsBlock(width: Int, height: Int) -> String {
        let shadowLimit = height > 1440 ? 4096 : 2048
        let pixels: Double = Double(width) * Double(height)
        let minHeight = Int((pixels * 9 / 16).squareRoot().rounded(.down))
        return """
        r.ScreenPercentage.MinResolution=\(minHeight)
        r.ScreenPercentage.MaxResolution=0
        r.DynamicRes.ThrottlingMaxScreenPercentage=100
        r.Mobile.SeparateTranslucencyScreenPercentage=100
        r.SeparateTranslucencyScreenPercentage=100
        r.Translucency.DynamicRes.MinScreenPercentage=100
        r.Translucency.DynamicRes.MaxScreenPercentage=100
        r.Mobile.SSAOHalfResolution=0
        r.Mobile.AmbientOcclusionQuality=3
        r.Mobile.DOF.DownsampleFactor=1
        r.Mobile.PixelFogQuality=1
        r.Mobile.PixelProjectedReflectionQuality=3
        r.SSR.HalfResSceneColor=0
        r.SSR.Quality=4
        r.Shadow.MaxResolution=\(shadowLimit)
        r.Shadow.MaxCSMResolution=\(shadowLimit)
        r.Shadow.TexelsPerPixel=2
        r.Bloom.ScreenPercentage=100
        r.Mobile.BloomQuality=2
        r.Mobile.Bloom.FilterQuality=2
        r.MaxAnisotropy=16
        r.LocalFogVolume.HalfResolution=0
        r.DiffuseIndirect.HalfRes=0
        r.SSS.HalfRes=0
        r.LightShaftDownSampleFactor=1
        r.MotionBlur.HalfResInput=0
        r.MotionBlur.HalfResGather=0
        r.Water.SingleLayer.RefractionDownsampleFactor=1
        r.VRS.Enable=0

        """
    }

    /// The iOS frame pacer and the engine's tick limit are separate, so lift both.
    /// Fixed time steps stay off, since they would change the game's speed on slow frames.
    static func rateBlock(_ target: Int) -> String {
        rateStart + """
        [/Script/Engine.Engine]
        bSmoothFrameRate=False
        bUseFixedFrameRate=False
        [/Script/IOSRuntimeSettings.IOSRuntimeSettings]
        FrameRateLock=PUFRL_None
        bEnableDynamicMaxFPS=True
        [SystemSettings]
        t.MaxFPS=\(target)
        rhi.Metal.PresentFramePacing=0

        """ + rateEnd
    }

    /// Removes the frame rate block if it is exactly ours. False means leave the file alone.
    private static func removeRateBlock(_ content: inout String, restoreEmpty: inout Bool) -> Bool {
        guard let begin = content.range(of: rateStart) else { return true }
        guard let finish = content.range(of: rateEnd, range: begin.upperBound..<content.endIndex) else { return false }
        let body = content[begin.upperBound..<finish.lowerBound]
        restoreEmpty = body.hasPrefix(emptyMarker)
        let prefix = "t.MaxFPS="
        guard let line = body.split(separator: "\n").first(where: { $0.hasPrefix(prefix) }),
              let fps = Int(line.dropFirst(prefix.count)), (1...1000).contains(fps) else { return false }
        let existing = rateStart + String(body.dropFirst(restoreEmpty ? emptyMarker.count : 0)) + rateEnd
        guard existing == rateBlock(fps) else { return false }
        content.removeSubrange(begin.lowerBound..<finish.upperBound)
        return true
    }

    /// Removes the resolution block if it is exactly ours.
    private static func removeBlock(_ content: inout String, silver: Bool, restoreEmpty: inout Bool) -> Bool {
        guard let begin = content.range(of: start) else { return true }
        guard let finish = content.range(of: end, range: begin.upperBound..<content.endIndex) else { return false }
        let body = content[begin.upperBound..<finish.lowerBound]
        restoreEmpty = body.hasPrefix(emptyMarker)
        // A game rewrite or user edit inside the markers is no longer ours to remove
        let prefix = "r.SetRes="
        guard let resolution = body.split(separator: "\n").first(where: { $0.hasPrefix(prefix) }) else { return false }
        let dimensions = resolution.dropFirst(prefix.count).split(separator: "x")
        guard dimensions.count == 2, let width = Int(dimensions[0]), let height = Int(dimensions[1]),
              (1...16384).contains(width), (1...16384).contains(height) else { return false }
        let existing = start + String(body.dropFirst(restoreEmpty ? emptyMarker.count : 0)) + end
        guard existing == block(width: width, height: height, silver: silver) else { return false }
        content.removeSubrange(begin.lowerBound..<finish.upperBound)
        return true
    }

    private static func prepareEngine(directory: URL, silver: Bool, size: RenderSize?, frameRate: Int?) throws {
        let files = FileManager.default
        let file = directory.appendingPathComponent("Engine.ini")
        let sizeBlock = size.map { block(width: $0.width, height: $0.height, silver: silver) } ?? ""
        let requested = sizeBlock + (frameRate.map(rateBlock) ?? "")
        guard files.fileExists(atPath: file.path) else {
            if !requested.isEmpty { try Data(requested.utf8).write(to: file, options: .withoutOverwriting) }
            return
        }
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        let values = try file.resourceValues(forKeys: keys)
        guard values.isSymbolicLink == false, values.isRegularFile == true,
              let count = values.fileSize, count <= 4 * 1024 * 1024 else { return }
        let original = try Data(contentsOf: file)
        guard var content = decodeUTF8(original) else { return }
        var restoreEmpty = original.isEmpty
        guard removeRateBlock(&content, restoreEmpty: &restoreEmpty),
              !content.contains("; PlayCover Unreal frame rate "),
              removeBlock(&content, silver: silver, restoreEmpty: &restoreEmpty),
              !content.contains("; PlayCover Unreal resolution ") else { return }
        let first = size == nil ? rateStart : start
        let managed = restoreEmpty ? requested.replacingOccurrences(of: first, with: first + emptyMarker) : requested
        let updated = Data((content + managed).utf8)
        guard updated != original else { return }
        if updated.isEmpty && !restoreEmpty {
            try files.removeItem(at: file)
        } else {
            try updated.write(to: file, options: .atomic)
        }
    }
}

/// Raises FrameRateLimit in GameUserSettings.ini and keeps a record to put the old value back.
enum UnrealFrameLimit {
    /// `replacing` is the target the file held when a new target was recorded. It is set only until
    /// the file is written, so a launch interrupted in between still recognises the old value as ours.
    private struct Override: Codable {
        let original: String
        let target: Int
        var replacing: Int?
    }

    static let recordName = ".playcover-frame-limit.json"

    private enum Record {
        case unreadable, absent, saved(Override)
    }

    /// The caller has checked the path down to the IOS folder.
    static func prepare(directory: URL, target: Int?) throws {
        let file = directory.appendingPathComponent("GameUserSettings.ini")
        let record = directory.appendingPathComponent(recordName)
        let requested = target.flatMap { $0 > 0 ? $0 : nil }
        var previous: Override?
        switch try readRecord(record) {
        case .unreadable:
            return
        case .absent:
            guard requested != nil else { return }
        case .saved(let saved):
            previous = saved
        }

        guard FileManager.default.fileExists(atPath: file.path) else {
            if previous != nil { try FileManager.default.removeItem(at: record) }
            return
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let info = try file.resourceValues(forKeys: keys)
        guard info.isRegularFile == true, info.isSymbolicLink == false,
              let count = info.fileSize, count <= 4 * 1024 * 1024,
              let text = UnrealConfig.decodeUTF8(try Data(contentsOf: file)) else { return }
        try update(text, file: file, record: record, previous: previous, requested: requested)
    }

    /// Reads the restore record. Look at the entry itself, so a dangling link counts as present.
    private static func readRecord(_ record: URL) throws -> Record {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: record.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber, size.intValue <= 1024,
                  let saved = try? JSONDecoder().decode(Override.self, from: Data(contentsOf: record)),
                  saved.target > 0, let value = positiveLimit(saved.original),
                  value < Double(saved.target), (saved.replacing ?? 1) > 0 else { return .unreadable }
            return .saved(saved)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return .absent
        }
    }

    private static func update(_ text: String, file: URL, record: URL,
                               previous: Override?, requested: Int?) throws {
        let files = FileManager.default
        // The game may reformat the number or reset it when it quits. Reapply a reset on launch,
        // but keep a value the player chose in the game since.
        guard let range = limitRange(in: text), let current = positiveLimit(String(text[range])) else {
            if previous != nil && requested == nil { try files.removeItem(at: record) }
            return
        }
        let original = previous?.original ?? String(text[range])
        guard let value = positiveLimit(original) else { return }
        let replacing = previous?.replacing.map(Double.init)
        if let previous = previous, current != Double(previous.target) && current != value && current != replacing {
            if requested == nil { try files.removeItem(at: record) }
            return
        }
        let next = requested.flatMap { value < Double($0) ? $0 : nil }
        if next == nil && current == value {
            if previous != nil { try files.removeItem(at: record) }
            return
        }
        if let next = next, current == Double(next), previous?.target == next, replacing == nil { return }

        if let next = next {
            // Until the file is written, it still holds the target it had, which stays ours
            let held = current == value ? nil : Int(exactly: current)
            let override = Override(original: original, target: next, replacing: held == next ? nil : held)
            let options: Data.WritingOptions = previous == nil ? .withoutOverwriting : .atomic
            try JSONEncoder().encode(override).write(to: record, options: options)
        }
        var updated = text
        updated.replaceSubrange(range, with: next.map { "\($0).000000" } ?? original)
        try write(updated, to: file, record: record, previous: previous, next: next)
    }

    private static func write(_ updated: String, to file: URL, record: URL,
                              previous: Override?, next: Int?) throws {
        let files = FileManager.default
        do {
            try Data(updated.utf8).write(to: file, options: .atomic)
        } catch {
            // Put the record back the way it was, so the next launch can still restore
            if let previous = previous, next != nil {
                try JSONEncoder().encode(previous).write(to: record, options: .atomic)
            } else if previous == nil {
                try files.removeItem(at: record)
            }
            throw error
        }
        if let next = next, let previous = previous {
            // The file holds the new target now: forget the old one
            let done = Override(original: previous.original, target: next, replacing: nil)
            try JSONEncoder().encode(done).write(to: record, options: .atomic)
        } else if next == nil {
            try files.removeItem(at: record)
        }
    }

    private static func positiveLimit(_ token: String) -> Double? {
        guard token.utf8.count <= 64, token.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
              let value = Double(token), value > 0 else { return nil }
        return value
    }

    /// The FrameRateLimit value in [/Script/Engine.GameUserSettings], if there is exactly one
    private static func limitRange(in text: String) -> Range<String.Index>? {
        var inSettings = false
        var result: Range<String.Index>?
        for line in text.split(whereSeparator: { $0.isNewline }) {
            let content = line.prefix { $0 != ";" }.drop { $0.isWhitespace || $0 == "\u{feff}" }
            if content.first == "[" {
                let section = content.trimmingCharacters(in: .whitespaces).lowercased()
                inSettings = section == "[/script/engine.gameusersettings]"
            } else if inSettings, let equal = content.firstIndex(of: "="),
                      content[..<equal].trimmingCharacters(in: .whitespaces).lowercased() == "frameratelimit" {
                guard result == nil else { return nil }
                let value = content[content.index(after: equal)...].drop(while: { $0.isWhitespace })
                guard let last = value.lastIndex(where: { !$0.isWhitespace }) else { return nil }
                result = value.startIndex..<value.index(after: last)
            }
        }
        return result
    }
}
