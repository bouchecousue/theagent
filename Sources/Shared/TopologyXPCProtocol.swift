import Foundation

let topologyDaemonLabel = "fr.bouchecousue.theagent.topologyd"
let topologyDaemonPlistName = "fr.bouchecousue.theagent.topologyd.plist"
let topologyTeamIdentifier = "KG594VW54K"

@objc protocol TopologyCaptureServiceProtocol {
    func captureTopology(onInterface interfaceName: String, withReply reply: @escaping (NSData) -> Void)
}

enum TopologyXPCState: String, Codable, Sendable {
    case captured
    case noAnnouncement
    case rejected
    case failed
    case serviceUnavailable
}

struct TopologyXPCNeighbor: Codable, Sendable {
    let discoveryProtocol: String
    let sourceMAC: String?
    let systemName: String?
    let chassisID: String?
    let portID: String?
    let platform: String?
    let managementAddress: String?
}

struct TopologyXPCResponse: Codable, Sendable {
    let state: TopologyXPCState
    let neighbors: [TopologyXPCNeighbor]
    let detail: String?

    static func unavailable(_ detail: String) -> TopologyXPCResponse {
        TopologyXPCResponse(state: .serviceUnavailable, neighbors: [], detail: detail)
    }
}
