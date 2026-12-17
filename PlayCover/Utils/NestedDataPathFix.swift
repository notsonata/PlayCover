//
//  NestedDataPathFix.swift
//  PlayCover
//
//  Some Unreal Engine 5 games (Silver Palace, Wuthering Waves, Duet Night Abyss) append the
//  container's full path to their Library folder, so they use
//  Data/Library/Users/<user>/Library/Containers/<bundle id>/Data instead of Data. Their resource
//  checks then fail, e.g. Silver Palace's "resource verification failed" (-20001).
//  Replacing that nested folder with a link back to Data fixes it.
//  https://github.com/PlayCover/PlayCover/issues/2314
//

import Foundation

enum NestedDataPathFix {
    /// Links the nested data folder back to Data, if the game created one.
    /// Files only in the nested folder are moved to Data first, so nothing downloaded is lost.
    static func apply(container: URL) {
        let data = container.appendingPathComponent("Data")
        guard let nested = nestedDataFolder(in: data) else { return }

        do {
            try merge(nested, into: data, keepingOut: nested)
            try FileManager.default.removeItem(at: nested)
            try FileManager.default.createSymbolicLink(at: nested, withDestinationURL: data)
            Log.shared.log("Linked nested data folder \(nested.path) to \(data.path)")
        } catch {
            Log.shared.log("Couldn't link nested data folder \(nested.path): \(error)", isError: true)
        }
    }

    /// The nested folder, if it exists as a real folder rather than a link
    private static func nestedDataFolder(in data: URL) -> URL? {
        let library = data.appendingPathComponent("Library")
        // The game may build the path from the container path as written, or with links resolved
        let candidates = Set([data.standardizedFileURL.path, data.resolvingSymlinksInPath().path])
            .map { library.appendingPathComponent(String($0.drop { $0 == "/" })) }

        return candidates.first { url in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values?.isDirectory == true && values?.isSymbolicLink != true
        }
    }

    /// Moves everything in `source` that `destination` doesn't have yet. Folders that both have
    /// are merged. Never moves anything into the folder that holds `excluded`.
    private static func merge(_ source: URL, into destination: URL, keepingOut excluded: URL) throws {
        let fileManager = FileManager.default
        for name in try fileManager.contentsOfDirectory(atPath: source.path) {
            let from = source.appendingPathComponent(name)
            let target = destination.appendingPathComponent(name)

            if target.path == excluded.path {
                continue
            }
            if excluded.path.hasPrefix(target.path + "/") {
                try merge(from, into: target, keepingOut: excluded)
                continue
            }

            var isDirectory: ObjCBool = false
            if !fileManager.fileExists(atPath: target.path, isDirectory: &isDirectory) {
                try fileManager.moveItem(at: from, to: target)
            } else if isDirectory.boolValue {
                var sourceIsDirectory: ObjCBool = false
                if fileManager.fileExists(atPath: from.path, isDirectory: &sourceIsDirectory),
                   sourceIsDirectory.boolValue {
                    try merge(from, into: target, keepingOut: excluded)
                }
            }
        }
    }
}
