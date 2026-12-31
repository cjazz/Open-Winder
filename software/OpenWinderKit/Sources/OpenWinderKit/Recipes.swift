import Foundation

/// A recipe as the firmware's `recipes` command lists it.
public struct RecipeSummary: Equatable, Sendable, Identifiable {
    public let name: String
    public let isBuiltin: Bool
    public var id: String { name }

    public init(name: String, isBuiltin: Bool) {
        self.name = name
        self.isBuiltin = isBuiltin
    }

    /// The firmware's rule for a saved recipe: 1 to 15 of a-z, 0-9, `-` and `_`.
    public static func isValidName(_ name: String) -> Bool {
        (1...15).contains(name.count) && name.allSatisfy { "abcdefghijklmnopqrstuvwxyz0123456789-_".contains($0) }
    }

    /// Reads the recipe rows out of the `recipes` report. Built-ins come first, saved ones follow the
    /// `Saved (…` heading. Every other line is skipped.
    public static func list(from lines: [String]) -> [RecipeSummary] {
        var result = [RecipeSummary]()
        var saved = false
        for line in lines {
            if line.hasPrefix("Saved (") { saved = true; continue }
            guard line.hasPrefix("  "),
                  let name = line.split(separator: " ").first.map(String.init), !name.contains("="),
                  WinderParser.keyValueFields(line)["turns"] != nil else { continue }
            result.append(RecipeSummary(name: name, isBuiltin: !saved))
        }
        return result
    }
}

/// The job settings the firmware prints after loading a recipe: `  dir=cw rpm=400 turns=10000 space=0.071 …`.
public struct JobSummary: Equatable, Sendable {
    public var clockwise: Bool
    public var rpm: Int
    public var turns: Int
    public var spaceMM: Double

    public init?(line: String) {
        let fields = WinderParser.keyValueFields(line)
        guard let dir = fields["dir"], dir == "cw" || dir == "ccw",
              let rpm = fields["rpm"].flatMap({ Int($0) }),
              let turns = fields["turns"].flatMap({ Int($0) }),
              let space = fields["space"].flatMap({ Double($0) }) else { return nil }
        clockwise = dir == "cw"
        self.rpm = rpm
        self.turns = turns
        spaceMM = space
    }
}
