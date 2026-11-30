import Foundation
import Darwin
import Testing
@testable import SchleuseVMCore

private func responder() throws -> VMLANResponder {
    VMLANResponder(configuration: try VMLANConfiguration(), identifier: UUID(uuidString: "12345678-1234-1234-1234-123456789abc")!)
}
private func u16(_ bytes: [UInt8], _ n: Int) -> UInt16 { UInt16(bytes[n]) << 8 | UInt16(bytes[n + 1]) }
private func fixtureUDP(_ r: VMLANResponder, payload: [UInt8], source: [UInt8]? = nil, target: [UInt8]? = nil,
                        sourcePort: UInt16 = 68, destinationPort: UInt16 = 67) -> [UInt8] {
    var f = r.gatewayMAC + r.guestMAC + [8, 0] + [UInt8](repeating: 0, count: 28)
    f[14] = 0x45; f[22] = 64; f[23] = 17
    let count = UInt16(28 + payload.count); f[16] = UInt8(count >> 8); f[17] = UInt8(count & 255)
    f.replaceSubrange(26..<30, with: source ?? [0, 0, 0, 0])
    f.replaceSubrange(30..<34, with: target ?? [255, 255, 255, 255])
    for (n, value) in [(34, sourcePort), (36, destinationPort), (38, UInt16(8 + payload.count))] {
        f[n] = UInt8(value >> 8); f[n + 1] = UInt8(value & 255)
    }
    return f + payload
}
private func fixtureDHCP(_ r: VMLANResponder, type: UInt8) -> [UInt8] {
    var p = [UInt8](repeating: 0, count: 240)
    p[0] = 1; p[1] = 1; p[2] = 6; p[4] = 12; p[5] = 34; p[6] = 56; p[7] = 78
    p.replaceSubrange(28..<34, with: r.guestMAC)
    p.replaceSubrange(236..<240, with: [99, 130, 83, 99])
    p += [53, 1, type, 50, 4] + r.configuration.guest + [255]
    return fixtureUDP(r, payload: p)
}
private func fixtureARP(_ r: VMLANResponder) -> [UInt8] {
    var f = [UInt8](repeating: 255, count: 6) + r.guestMAC + [8, 6, 0, 1, 8, 0, 6, 4, 0, 1]
    f += r.guestMAC + r.configuration.guest + [UInt8](repeating: 0, count: 6) + r.configuration.gateway
    return f
}
@Test func isolatedLANUsesOnlyValidPrivateSubnets() throws {
    let c = try VMLANConfiguration(subnet: " 172.27.42.0/24 ")
    #expect(c.gatewayAddress == "172.27.42.1" && c.guestAddress == "172.27.42.2")
    for text in ["8.8.8.0/24", "192.168.2.1/24", "192.168.0.0/16", "172.32.1.0/24", "127.0.0.0/24", "10.0.999.0/24", "10.0.0.0/24\npass out", "::1/24"] {
        #expect(throws: VMStorageError.self) { try VMLANConfiguration(subnet: text) }
    }
}
@Test func legacyNATIsRetiredWithoutGivingOldWorkspacesInternet() throws {
    let data = Data(#"{"cpuCount":4,"memoryGiB":6,"diskGiB":80,"network":"nat","guestLanguage":"en"}"#.utf8)
    let plan = try JSONDecoder().decode(VMPlan.self, from: data)
    #expect(plan.network == .disconnected && plan.lanSubnet == VMLANConfiguration.defaultSubnet)
    var selected = plan; selected.network = .isolatedLAN
    #expect(try JSONDecoder().decode(VMPlan.self, from: JSONEncoder().encode(selected)) == selected)
}
@Test func isolatedLANDHCPAssignsOnlyItsOwnGuestAndVirtualGateway() throws {
    let r = try responder()
    for (request, answer) in [(UInt8(1), UInt8(2)), (UInt8(3), UInt8(5))] {
        let response = try #require(r.response(to: Data(fixtureDHCP(r, type: request))))
        let f = Array(response)
        #expect(Array(f[26..<30]) == r.configuration.gateway)
        #expect(Array(f[42 + 16..<42 + 20]) == r.configuration.guest)
        #expect(Array(f[42 + 4..<42 + 8]) == [12, 34, 56, 78])
        #expect(Array(f[42 + 240..<42 + 243]) == [53, 1, answer])
        #expect(u16(f, 16) == UInt16(f.count - 14))
        #expect(u16(f, 38) == UInt16(f.count - 34))
        var sum: UInt32 = 0
        for n in stride(from: 14, to: 34, by: 2) { sum += UInt32(u16(f, n)) }
        while sum > 65535 { sum = (sum & 65535) + (sum >> 16) }
        #expect(sum == 65535)
    }
}
@Test func isolatedLANARPExposesOnlyTheSimulatedRouter() throws {
    let r = try responder(); let request = fixtureARP(r)
    let answer = Array(try #require(r.response(to: Data(request))))
    #expect(u16(answer, 20) == 2)
    #expect(Array(answer[22..<28]) == r.gatewayMAC)
    #expect(Array(answer[28..<32]) == r.configuration.gateway)
    var other = request; other.replaceSubrange(38..<42, with: [10, 1, 1, 1])
    #expect(r.response(to: Data(other)) == nil)
    #expect(r.guestMAC != r.gatewayMAC && r.gatewayMAC[0] == 2)
}
@Test func isolatedLANDHCPCanRecoverAfterChangingTheSubnet() throws {
    let r = try responder()
    for type in [UInt8(1), UInt8(3)] {
        var frame = fixtureDHCP(r, type: type)
        frame.replaceSubrange((42 + 245)..<(42 + 249), with: [10, 30, 20, 2])
        let reply = Array(try #require(r.response(to: Data(frame))))
        #expect(reply[42 + 242] == (type == 1 ? 2 : 6))
        #expect(Array(reply[(42 + 16)..<(42 + 20)]) == (type == 1 ? r.configuration.guest : [0, 0, 0, 0]))
    }
}
@Test func isolatedLANRefusesDNSLocallyInsteadOfUsingHostResolvers() throws {
    let r = try responder()
    let query: [UInt8] = [1, 2, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 6] + Array("google".utf8) + [3] + Array("com".utf8) + [0, 0, 1, 0, 1]
    let frame = fixtureUDP(r, payload: query, source: r.configuration.guest, target: r.configuration.gateway, sourcePort: 40000, destinationPort: 53)
    let answer = Array(try #require(r.response(to: Data(frame))))
    #expect(answer[42] == 1 && answer[43] == 2 && answer[45] == 5)
    #expect(u16(answer, 34) == 53 && u16(answer, 36) == 40000)
    let external = fixtureUDP(r, payload: query, source: r.configuration.guest, target: [8, 8, 8, 8], sourcePort: 40000, destinationPort: 53)
    #expect(r.response(to: Data(external)) == nil)
}
@Test func isolatedLANGatewayAnswersPingWithoutReachingTheHost() throws {
    let r = try responder()
    var request = fixtureUDP(r, payload: [11, 22, 33], source: r.configuration.guest, target: r.configuration.gateway)
    request[23] = 1
    request.replaceSubrange(34..<42, with: [8, 0, 0, 0, 1, 2, 3, 4])
    let reply = Array(try #require(r.response(to: Data(request))))
    #expect(reply[23] == 1 && reply[34] == 0)
    #expect(Array(reply[26..<30]) == r.configuration.gateway)
    #expect(Array(reply[30..<34]) == r.configuration.guest)
    #expect(Array(reply[38...]) == [1, 2, 3, 4, 11, 22, 33])
}
@Test func isolatedLANDropsInternetHostLANIPv6AndSpoofedFrames() throws {
    let r = try responder()
    for target: [UInt8] in [[1, 1, 1, 1], [10, 1, 1, 124], [127, 0, 0, 1], [192, 168, 231, 1], [224, 0, 0, 251]] {
        let frame = fixtureUDP(r, payload: [1, 2, 3, 4], source: r.configuration.guest, target: target, sourcePort: 50000, destinationPort: 443)
        #expect(r.response(to: Data(frame)) == nil)
    }
    var f = fixtureDHCP(r, type: 1); f[12] = 0x86; f[13] = 0xdd
    #expect(r.response(to: Data(f)) == nil)
    f = fixtureDHCP(r, type: 1); f[6] ^= 2
    #expect(r.response(to: Data(f)) == nil)
    f = fixtureDHCP(r, type: 1); f[20] = 0x20
    #expect(r.response(to: Data(f)) == nil)
    f = fixtureDHCP(r, type: 1); f[14] = 0x46
    #expect(r.response(to: Data(f)) == nil)
}
@Test func isolatedLANRejectsTruncatedEthernetAndDHCPData() throws {
    let r = try responder(); let frame = fixtureDHCP(r, type: 1)
    for n in 0..<frame.count { #expect(r.response(to: Data(frame.prefix(n))) == nil) }
    var malformed = frame; malformed[42 + 241] = 255
    #expect(r.response(to: Data(malformed)) == nil)
}
@Test func isolatedLANTransportUsesUnixSocketsAndAnswersWithoutHostNetworking() throws {
    let transport = try VMIsolatedLAN(configuration: VMLANConfiguration(), identifier: UUID())
    defer { transport.stop() }
    let fd = transport.guestHandle.fileDescriptor
    var address = sockaddr_un(); var length = socklen_t(MemoryLayout<sockaddr_un>.size)
    let result = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
    }
    #expect(result == 0 && address.sun_family == sa_family_t(AF_UNIX))
    #expect(fcntl(fd, F_GETFD) & FD_CLOEXEC != 0)
    let request = fixtureDHCP(transport.responder, type: 1)
    let written = request.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
    #expect(written == request.count)
    var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    #expect(poll(&event, 1, 1000) > 0)
    var buffer = [UInt8](repeating: 0, count: 2048)
    let received = recv(fd, &buffer, buffer.count, MSG_DONTWAIT)
    #expect(received > 42 && buffer[42] == 2)
}
