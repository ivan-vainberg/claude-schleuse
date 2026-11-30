import Foundation
import Darwin

/// A private /24 used only inside an AF_UNIX Ethernet link. It is never
/// assigned to a host interface or installed in the host routing table.
public struct VMLANConfiguration: Sendable, Equatable {
    public static let defaultSubnet = "192.168.231.0/24"
    public let network: [UInt8]
    public var gateway: [UInt8] { Array(network.prefix(3)) + [1] }
    public var guest: [UInt8] { Array(network.prefix(3)) + [2] }
    public var subnet: String { Self.text(network) + "/24" }
    public var gatewayAddress: String { Self.text(gateway) }
    public var guestAddress: String { Self.text(guest) }
    public init(subnet: String = Self.defaultSubnet) throws {
        guard subnet.utf8.count <= 32 else { throw VMStorageError.invalidNetwork }
        let parts = subnet.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1] == "24" else { throw VMStorageError.invalidNetwork }
        let labels = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 4, labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { throw VMStorageError.invalidNetwork }
        let bytes = labels.compactMap { UInt8($0) }
        guard bytes.count == 4, bytes[3] == 0,
              bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) || (bytes[0] == 192 && bytes[1] == 168) else { throw VMStorageError.invalidNetwork }
        network = bytes
    }
    private static func text(_ bytes: [UInt8]) -> String { bytes.map(String.init).joined(separator: ".") }
}

/// Local router simulation: DHCP, ARP, gateway ping and explicit DNS refusal.
/// There is deliberately no forwarding operation and no host DNS resolver.
public struct VMLANResponder: Sendable {
    public let configuration: VMLANConfiguration
    public let guestMAC: [UInt8]
    public let gatewayMAC: [UInt8]
    public init(configuration: VMLANConfiguration, identifier: UUID) {
        self.configuration = configuration
        guestMAC = [0x02] + Array(withUnsafeBytes(of: identifier.uuid) { Array($0) }.prefix(5))
        var router = guestMAC; router[5] ^= 0x80; gatewayMAC = router
    }
    public func response(to data: Data) -> Data? {
        let frame = Array(data)
        guard (14...1514).contains(frame.count), Array(frame[6..<12]) == guestMAC else { return nil }
        let destination = Array(frame[0..<6])
        guard destination == gatewayMAC || destination == Array(repeating: 255, count: 6) else { return nil }
        if word(frame, 12) == 0x0806 { return arp(frame).map(Data.init) }
        guard word(frame, 12) == 0x0800, frame.count >= 34, frame[14] == 0x45 else { return nil }
        let length = Int(word(frame, 16))
        guard length >= 20, length <= 1500, frame.count >= 14 + length,
              word(frame, 20) & 0x3fff == 0 else { return nil }
        let source = Array(frame[26..<30]), target = Array(frame[30..<34])
        guard source == configuration.guest || source == [0, 0, 0, 0] else { return nil }
        if frame[23] == 1, source == configuration.guest, target == configuration.gateway {
            let body = Array(frame[34..<(14 + length)])
            guard body.count >= 8, body[0] == 8, body[1] == 0 else { return nil }
            var reply = body; reply[0] = 0; reply[2] = 0; reply[3] = 0
            put(checksum(reply), into: &reply, at: 2)
            return Data(ipv4(reply, protocolNumber: 1, destination: source, broadcast: false))
        }
        guard frame[23] == 17, length >= 28, frame.count >= 42 else { return nil }
        let udpLength = Int(word(frame, 38))
        guard udpLength >= 8, udpLength == length - 20 else { return nil }
        let payload = Array(frame[42..<(14 + length)])
        if word(frame, 34) == 68, word(frame, 36) == 67,
           target == configuration.gateway || target == [255, 255, 255, 255] {
            return dhcp(payload).map { Data(udp($0, sourcePort: 67, destinationPort: 68,
                                               destination: [255, 255, 255, 255], broadcast: true)) }
        }
        if word(frame, 36) == 53, source == configuration.guest, target == configuration.gateway {
            return dnsRefusal(payload).map { Data(udp($0, sourcePort: 53, destinationPort: word(frame, 34),
                                                     destination: source, broadcast: false)) }
        }
        return nil
    }
    private func arp(_ frame: [UInt8]) -> [UInt8]? {
        guard frame.count >= 42, word(frame, 14) == 1, word(frame, 16) == 0x0800,
              frame[18] == 6, frame[19] == 4, word(frame, 20) == 1,
              Array(frame[22..<28]) == guestMAC, Array(frame[38..<42]) == configuration.gateway else { return nil }
        let source = Array(frame[28..<32])
        guard source == configuration.guest || source == [0, 0, 0, 0] else { return nil }
        return guestMAC + gatewayMAC + [8, 6, 0, 1, 8, 0, 6, 4, 0, 2]
            + gatewayMAC + configuration.gateway + guestMAC + source
    }
    private func dhcp(_ request: [UInt8]) -> [UInt8]? {
        guard request.count >= 240, request[0] == 1, request[1] == 1, request[2] == 6,
              Array(request[28..<34]) == guestMAC, Array(request[236..<240]) == [99, 130, 83, 99] else { return nil }
        var options: [UInt8: [UInt8]] = [:]; var i = 240
        while i < request.count {
            let tag = request[i]; i += 1
            if tag == 255 { break }; if tag == 0 { continue }
            guard i < request.count else { return nil }
            let length = Int(request[i]); i += 1
            guard i + length <= request.count else { return nil }
            options[tag] = Array(request[i..<(i + length)]); i += length
        }
        guard options[53] == [1] || options[53] == [3] else { return nil }
        if let server = options[54], server != configuration.gateway { return nil }
        if let requested = options[50], requested.count != 4 { return nil }
        let clientAddress = Array(request[12..<16])
        let nak = options[53] == [3] && ((options[50].map { $0 != configuration.guest } ?? false)
            || (clientAddress != [0, 0, 0, 0] && clientAddress != configuration.guest))
        var reply = [UInt8](repeating: 0, count: 240)
        reply[0] = 2; reply[1] = 1; reply[2] = 6; reply[10] = 0x80
        reply.replaceSubrange(4..<8, with: request[4..<8])
        if !nak { reply.replaceSubrange(16..<20, with: configuration.guest) }
        reply.replaceSubrange(20..<24, with: configuration.gateway)
        reply.replaceSubrange(28..<34, with: guestMAC)
        reply.replaceSubrange(236..<240, with: [99, 130, 83, 99])
        reply += [53, 1, nak ? 6 : (options[53] == [1] ? 2 : 5), 54, 4] + configuration.gateway
        if !nak {
            reply += [51, 4, 0, 1, 81, 128, 1, 4, 255, 255, 255, 0, 3, 4] + configuration.gateway
            reply += [6, 4] + configuration.gateway + [26, 2, 5, 220]
        }
        reply += [255]
        if reply.count < 300 { reply += [UInt8](repeating: 0, count: 300 - reply.count) }
        return reply
    }
    private func dnsRefusal(_ query: [UInt8]) -> [UInt8]? {
        guard (12...1232).contains(query.count), query[2] & 0x80 == 0, word(query, 4) == 1 else { return nil }
        var i = 12
        while i < query.count {
            let size = Int(query[i]); i += 1
            if size == 0 { break }
            guard size <= 63, i + size <= query.count, i + size <= 267 else { return nil }
            i += size
        }
        guard i + 4 <= query.count else { return nil }
        var reply = Array(query[0..<(i + 4)])
        reply[2] = 0x80 | (query[2] & 1); reply[3] = 5
        for index in 6..<12 { reply[index] = 0 }
        return reply
    }
    private func udp(_ payload: [UInt8], sourcePort: UInt16, destinationPort: UInt16, destination: [UInt8], broadcast: Bool) -> [UInt8] {
        var segment = [UInt8](repeating: 0, count: 8)
        put(sourcePort, into: &segment, at: 0); put(destinationPort, into: &segment, at: 2)
        put(UInt16(8 + payload.count), into: &segment, at: 4)
        return ipv4(segment + payload, protocolNumber: 17, destination: destination, broadcast: broadcast)
    }
    private func ipv4(_ payload: [UInt8], protocolNumber: UInt8, destination: [UInt8], broadcast: Bool) -> [UInt8] {
        var header = [UInt8](repeating: 0, count: 20)
        header[0] = 0x45; header[8] = 64; header[9] = protocolNumber
        put(UInt16(20 + payload.count), into: &header, at: 2)
        header.replaceSubrange(12..<16, with: configuration.gateway); header.replaceSubrange(16..<20, with: destination)
        put(checksum(header), into: &header, at: 10)
        return (broadcast ? [UInt8](repeating: 255, count: 6) : guestMAC) + gatewayMAC + [8, 0] + header + payload
    }
    private func word(_ bytes: [UInt8], _ offset: Int) -> UInt16 { UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1]) }
    private func put(_ value: UInt16, into bytes: inout [UInt8], at offset: Int) { bytes[offset] = UInt8(value >> 8); bytes[offset + 1] = UInt8(value & 255) }
    private func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        for i in stride(from: 0, to: bytes.count, by: 2) { sum += UInt32(bytes[i]) << 8 | (i + 1 < bytes.count ? UInt32(bytes[i + 1]) : 0) }
        while sum > 65535 { sum = (sum & 65535) + (sum >> 16) }
        return ~UInt16(sum)
    }
}

/// The only sockets are a local Unix datagram pair. No IPv4/IPv6 socket,
/// vmnet NAT, physical bridge, host listener or forwarding route is created.
public final class VMIsolatedLAN: @unchecked Sendable {
    public let guestHandle: FileHandle
    public let responder: VMLANResponder
    private let readSource: DispatchSourceRead
    private let peer: FileHandle
    public init(configuration: VMLANConfiguration, identifier: UUID) throws {
        let responder = VMLANResponder(configuration: configuration, identifier: identifier)
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &fds) == 0 else { throw POSIXError(.EIO) }
        var transferred = false
        defer { if !transferred { close(fds[0]); close(fds[1]) } }
        for fd in fds {
            var sendSize: Int32 = 65_536; var receiveSize: Int32 = 262_144
            guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
                  setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sendSize, socklen_t(MemoryLayout<Int32>.size)) == 0,
                  setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &receiveSize, socklen_t(MemoryLayout<Int32>.size)) == 0 else { throw POSIXError(.EIO) }
        }
        guard fcntl(fds[1], F_SETFL, O_NONBLOCK) == 0 else { throw POSIXError(.EIO) }
        self.responder = responder
        guestHandle = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
        peer = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
        transferred = true
        let source = DispatchSource.makeReadSource(fileDescriptor: fds[1], queue: DispatchQueue(label: "com.vainberg.schleuse.isolated-lan"))
        readSource = source
        let peer = peer
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 65_536)
            for _ in 0..<64 {
                let count = recv(peer.fileDescriptor, &buffer, buffer.count, MSG_DONTWAIT)
                guard count > 0 else { break }
                if let reply = responder.response(to: Data(buffer.prefix(count))) {
                    _ = reply.withUnsafeBytes { send(peer.fileDescriptor, $0.baseAddress, $0.count, MSG_DONTWAIT) }
                }
            }
        }
        source.setCancelHandler { try? peer.close() }
        source.resume()
    }
    public func stop() { readSource.cancel(); try? guestHandle.close() }
    deinit { readSource.cancel() }
}
