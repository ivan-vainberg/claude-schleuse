import Foundation

struct UTMRelayReport: Decodable {
    let package: String
    let time: TimeInterval
    let status: String

    static func read() -> Self? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude Schleuse/UTM Network/status.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func isFresh(at date: Date) -> Bool {
        (0...15).contains(date.timeIntervalSince1970 - time)
    }

    var blockedByForwarding: Bool { status == "forwarding" && isFresh(at: .now) }
}
