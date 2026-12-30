import Foundation

public struct PageHostConversation: Equatable, Sendable {
    public var id: String
    public var handle: String?
    public var sidebarTitle: String?
    public var folder: String
    public var activeAt: Int?
    public var workspace: String?
    public var prominence: AgentProminence

    public init(
        id: String, handle: String? = nil, sidebarTitle: String? = nil, folder: String, activeAt: Int? = nil,
        prominence: AgentProminence = [], workspace: String? = nil
    ) {
        self.workspace = workspace
        self.prominence = prominence
        self.id = id
        self.handle = handle
        self.sidebarTitle = sidebarTitle
        self.folder = folder
        self.activeAt = activeAt
    }
}

public struct PageHostServer: Equatable, Sendable {
    public var pid: Int
    public var port: Int

    public init(pid: Int, port: Int) {
        self.pid = pid
        self.port = port
    }
}

public struct PageHostProject: Equatable, Sendable {
    public var root: String
    public var name: String

    public init(root: String, name: String) {
        self.root = root
        self.name = name
    }
}
