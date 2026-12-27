import SwiftUI
import OpenWinderKit

/// Adds features to the app without changing this package.
@MainActor
public protocol WinderExtension {
    var tabs: [ExtensionTab] { get }
    /// Sent after the job settings and before `start`. A rejected one means no start.
    func startCommands() -> [StartCommand]
    /// Used when the port is the simulator.
    var simulator: (any SimulatorExtension)? { get }
}

extension WinderExtension {
    public var tabs: [ExtensionTab] { [] }
    public func startCommands() -> [StartCommand] { [] }
    public var simulator: (any SimulatorExtension)? { nil }
}

/// A screen next to Monitor.
public struct ExtensionTab: Identifiable {
    public let id: String
    public let title: String
    /// Whether to keep the status header above the screen. A fault is shown either way.
    public let showsStatus: Bool
    public let content: @MainActor (WinderViewModel) -> AnyView

    public init(id: String, title: String, showsStatus: Bool = true,
                content: @escaping @MainActor (WinderViewModel) -> AnyView) {
        self.id = id
        self.title = title
        self.showsStatus = showsStatus
        self.content = content
    }
}

public struct StartCommand: Equatable, Sendable {
    public let text: String
    /// Carry on if the firmware does not know the command.
    public let skipIfUnknown: Bool

    public init(_ text: String, skipIfUnknown: Bool = false) {
        self.text = text
        self.skipIfUnknown = skipIfUnknown
    }
}
