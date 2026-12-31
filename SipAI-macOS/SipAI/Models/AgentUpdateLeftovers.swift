// AgentUpdateLeftovers.swift
// What a CLI's own updater leaves beside the program it replaced.
//
// The Antigravity CLI's `agy update` renames the program it is replacing to
// `agy.<a number>.old` in the same folder and writes the new one in its
// place; the old copy (a few hundred MB) stays until agy's next update
// removes it. Deleting the program in Settings → Agent Initialization takes
// those copies with it — and nothing else in that folder, which it shares
// with other tools' programs.

import Foundation

enum AgentUpdateLeftovers {
    /// Whether `name` is a copy `binaryName`'s updater left behind: the
    /// program's own name, a dot, a number, `.old` — exactly.
    nonisolated static func isLeftover(_ name: String, of binaryName: String) -> Bool {
        let prefix = binaryName + "."
        let suffix = ".old"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix),
              name.count > prefix.count + suffix.count else { return false }
        let number = name.dropFirst(prefix.count).dropLast(suffix.count)
        return number.allSatisfy(\.isASCII) && number.allSatisfy(\.isNumber)
    }

    /// The leftovers in `directory`, as paths: regular files whose names
    /// match, never a folder and never a link (a link could name anything).
    nonisolated static func paths(in directory: String, binaryName: String) -> [String] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory) else { return [] }
        return names.filter { isLeftover($0, of: binaryName) }.sorted().compactMap { name in
            let path = (directory as NSString).appendingPathComponent(name)
            guard let type = (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType,
                  type == .typeRegular else { return nil }
            return path
        }
    }
}
