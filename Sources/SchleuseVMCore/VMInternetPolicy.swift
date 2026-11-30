import Foundation
import Darwin

public enum VMHostVPNError: Error, LocalizedError {
    case unavailable, invalidTunnel, invalidDNS, tunnelChanged, system(Int), transport
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "Host VPN networking requires macOS 26 or later."
        case .invalidTunnel: return "Connect a system VPN tunnel before enabling workspace Internet."
        case .invalidDNS: return "Enter one to four public IPv4 DNS addresses."
        case .tunnelChanged: return "The selected VPN tunnel changed. Workspace Internet has been blocked."
        case .system(let code): return "Could not create the VPN-bound virtual network (\(code))."
        case .transport: return "Workspace Internet transport stopped. Direct fallback is blocked."
        }
    }
}
public struct VMVPNPin: Sendable, Equatable {
    public let name: String
    public let index: UInt32
    public let address: String
    public static func availableNames() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(first) }
        var names = Set<String>(), entry: UnsafeMutablePointer<ifaddrs>? = first
        while let current = entry {
            let name = String(cString: current.pointee.ifa_name)
            if allowsName(name), (try? capture(name)) != nil { names.insert(name) }
            entry = current.pointee.ifa_next
        }
        return names.sorted()
    }
    public static func allowsName(_ name: String) -> Bool {
        guard name.utf8.count < IFNAMSIZ else { return false }
        for prefix in ["utun", "tun", "ppp", "ipsec"] where name.hasPrefix(prefix) {
            let tail = name.dropFirst(prefix.count)
            return !tail.isEmpty && tail.allSatisfy { $0.isASCII && $0.isNumber }
        }
        return false
    }
    public static func capture(_ name: String) throws -> Self {
        guard allowsName(name), let address = ipv4Address(name), if_nametoindex(name) != 0 else { throw VMHostVPNError.invalidTunnel }
        return .init(name: name, index: if_nametoindex(name), address: address)
    }
    public var isCurrent: Bool { if_nametoindex(name) == index && Self.ipv4Address(name) == address }
    private static func ipv4Address(_ name: String) -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(first) }
        var entry: UnsafeMutablePointer<ifaddrs>? = first
        while let current = entry {
            defer { entry = current.pointee.ifa_next }
            let value = current.pointee
            guard String(cString: value.ifa_name) == name,
                  value.ifa_flags & UInt32(IFF_UP) != 0, value.ifa_flags & UInt32(IFF_RUNNING) != 0,
                  let pointer = value.ifa_addr, pointer.pointee.sa_family == AF_INET else { continue }
            var result = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var address = UnsafeRawPointer(pointer).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
            if inet_ntop(AF_INET, &address, &result, socklen_t(result.count)) != nil {
                return String(decoding: result.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        }
        return nil
    }
}

/// Public IPv4 only, except DHCP and ARP for this link's own virtual gateway.
/// DHCP DNS is replaced with explicit public servers; host resolver settings,
/// host/search domain names and IPv6 are never handed to the guest.
public struct VMInternetPacketPolicy: Sendable {
    public let configuration: VMLANConfiguration
    public let guestMAC: [UInt8]
    public let dns: [[UInt8]]
    public init(configuration: VMLANConfiguration, identifier: UUID, dnsServers: [String] = ["1.1.1.1", "9.9.9.9"]) throws {
        self.configuration = configuration
        guestMAC = VMLANResponder(configuration: configuration, identifier: identifier).guestMAC
        let parsed = dnsServers.compactMap(Self.parseIPv4)
        guard (1...4).contains(parsed.count), parsed.count == dnsServers.count, parsed.allSatisfy(Self.isPublic) else { throw VMHostVPNError.invalidDNS }
        dns = parsed
    }
    public static func parseIPv4(_ value: String) -> [UInt8]? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let result = parts.compactMap { UInt8($0) }
        return result.count == 4 ? result : nil
    }
    public static func isPublic(_ ip: [UInt8]) -> Bool {
        guard ip.count == 4 else { return false }
        let a=ip[0], b=ip[1], c=ip[2]
        if a == 0 || a == 10 || a == 127 || a >= 224 { return false }
        if a == 100 && (64...127).contains(b) || a == 169 && b == 254 || a == 172 && (16...31).contains(b) { return false }
        if a == 192 && (b == 168 || b == 0 && (c == 0 || c == 2)) { return false }
        if a == 198 && (b == 18 || b == 19 || b == 51 && c == 100) || a == 203 && b == 0 && c == 113 { return false }
        return true
    }
    public func outbound(_ data: Data) -> Data? {
        let f = Array(data)
        guard validEthernet(f), Array(f[6..<12]) == guestMAC else { return nil }
        if word(f,12) == 0x0806 { return arp(f, outbound: true) ? data : nil }
        guard let length = ipv4Length(f) else { return nil }
        let source=Array(f[26..<30]), destination=Array(f[30..<34])
        if let bootp = dhcp(f, length: length, sourcePort: 68, destinationPort: 67),
           source == [0,0,0,0] || source == configuration.guest,
           destination == [255,255,255,255] || destination == configuration.gateway,
           bootp[0] == 1 { return data }
        guard source == configuration.guest, Self.isPublic(destination), f[0] & 1 == 0 else { return nil }
        return data
    }
    /// RFC 7766 fallback: ask the guest resolver to repeat UDP DNS over TCP.
    /// This reply is generated locally; neither host DNS nor host sockets are
    /// involved. Useful for VPN transports that cannot carry UDP.
    public func dnsTCPFallback(to data: Data) -> Data? {
        let f=Array(data)
        guard outbound(data) != nil, let length=ipv4Length(f), f[23]==17,
              word(f,20)&0x3fff==0, length>=40, word(f,36)==53,
              Int(word(f,38))==length-20, dns.contains(Array(f[30..<34])) else{return nil}
        let query=Array(f[42..<(14+length)])
        guard (12...1232).contains(query.count),query[2]&0xf8==0,word(query,4)==1 else{return nil}
        var i=12
        while i<query.count {
            let n=Int(query[i]);i+=1
            if n==0{break}
            guard n<=63,i+n<=query.count,i+n<=267 else{return nil};i+=n
        }
        guard i+4<=query.count else{return nil}
        var response=Array(f.prefix(42))+Array(query.prefix(i+4))
        response.replaceSubrange(0..<6,with:Array(f[6..<12]))
        response.replaceSubrange(6..<12,with:Array(f[0..<6]))
        response.replaceSubrange(26..<30,with:Array(f[30..<34]))
        response.replaceSubrange(30..<34,with:Array(f[26..<30]))
        put(53,into:&response,at:34);put(word(f,34),into:&response,at:36)
        response[44]=0x82|(query[2]&1);response[45]=0x80
        for n in 48..<54{response[n]=0}
        put(UInt16(response.count-14),into:&response,at:16)
        put(UInt16(response.count-34),into:&response,at:38)
        put(0,into:&response,at:40);put(0,into:&response,at:24)
        put(checksum(Array(response[14..<34])),into:&response,at:24)
        return Data(response)
    }
    public func inbound(_ data: Data) -> Data? {
        let f = Array(data)
        guard validEthernet(f), Array(f[0..<6]) == guestMAC || Array(f[0..<6]) == Array(repeating:255,count:6) else { return nil }
        if word(f,12) == 0x0806 { return arp(f, outbound: false) ? data : nil }
        guard let length = ipv4Length(f) else { return nil }
        let source=Array(f[26..<30]), destination=Array(f[30..<34])
        if let payload = dhcp(f,length:length,sourcePort:67,destinationPort:68),
           source == configuration.gateway, destination == configuration.guest || destination == [255,255,255,255], payload[0] == 2 {
            return rewriteDHCP(f, payload: payload)
        }
        guard Array(f[0..<6]) == guestMAC, destination == configuration.guest else { return nil }
        if Self.isPublic(source) { return data }
        // A virtual router's ICMP errors are safe; no TCP/UDP service on the
        // host or private LAN can use this exception.
        if source == configuration.gateway, f[23] == 1, length >= 28, [UInt8(3),11].contains(f[34]) { return data }
        return nil
    }
    private func validEthernet(_ f:[UInt8])->Bool { (14...1514).contains(f.count) }
    private func ipv4Length(_ f:[UInt8])->Int? {
        guard f.count >= 34, word(f,12)==0x0800, f[14]==0x45, f[22]>0, word(f,20)&0x8000==0 else { return nil }
        let length=Int(word(f,16))
        return length>=20 && length<=1500 && f.count>=14+length ? length : nil
    }
    private func arp(_ f:[UInt8],outbound:Bool)->Bool {
        guard f.count>=42, word(f,14)==1,word(f,16)==0x0800,f[18]==6,f[19]==4,[UInt16(1),2].contains(word(f,20)),Array(f[22..<28])==Array(f[6..<12]) else{return false}
        let source=Array(f[28..<32]),target=Array(f[38..<42])
        if outbound {return (source==configuration.guest || source==[0,0,0,0]) && target==configuration.gateway}
        return source==configuration.gateway && target==configuration.guest
    }
    private func dhcp(_ f:[UInt8],length:Int,sourcePort:UInt16,destinationPort:UInt16)->[UInt8]? {
        guard f[23]==17,length>=268,word(f,20)&0x3fff==0,word(f,34)==sourcePort,word(f,36)==destinationPort,Int(word(f,38))==length-20 else{return nil}
        let payload=Array(f[42..<(14+length)])
        guard payload.count>=240,payload[1]==1,payload[2]==6,Array(payload[28..<34])==guestMAC,Array(payload[236..<240])==[99,130,83,99] else{return nil}
        return payload
    }
    private func rewriteDHCP(_ frame:[UInt8],payload:[UInt8])->Data? {
        var options:[UInt8]=[],i=240,ended=false
        while i<payload.count {
            let key=payload[i];i+=1
            if key==255 {ended=true;break}
            if key==0 {continue}
            guard i<payload.count else{return nil};let count=Int(payload[i]);i+=1
            guard count<=payload.count-i else{return nil}
            // Only lease timing, message type and MTU survive. In particular,
            // never forward host routes, WPAD, NTP/WINS or search domains.
            if [UInt8(26),51,53,58,59].contains(key) {options += [key,UInt8(count)] + Array(payload[i..<(i+count)])}
            i+=count
        }
        guard ended else{return nil}
        options += [54,4] + configuration.gateway
        options += [1,4,255,255,255,0,3,4] + configuration.gateway
        options += [6,UInt8(dns.count*4)] + dns.flatMap{$0} + [255]
        var bootp=Array(payload.prefix(240))
        bootp.replaceSubrange(20..<24,with:configuration.gateway)
        bootp.replaceSubrange(24..<28,with:[0,0,0,0])
        bootp.replaceSubrange(44..<236,with:Array(repeating:0,count:192));bootp += options
        guard bootp.count+42<=1514 else{return nil}
        var result=Array(frame.prefix(42))+bootp
        put(UInt16(result.count-14),into:&result,at:16)
        put(UInt16(bootp.count+8),into:&result,at:38)
        put(0,into:&result,at:40);put(0,into:&result,at:24)
        put(checksum(Array(result[14..<34])),into:&result,at:24)
        return Data(result)
    }
    private func word(_ b:[UInt8],_ i:Int)->UInt16 {UInt16(b[i])<<8|UInt16(b[i+1])}
    private func put(_ value:UInt16,into b:inout[UInt8],at i:Int){b[i]=UInt8(value>>8);b[i+1]=UInt8(value&255)}
    private func checksum(_ b:[UInt8])->UInt16{var sum:UInt32=0;var i=0;while i+1<b.count{sum+=UInt32(b[i])<<8|UInt32(b[i+1]);i+=2};if i<b.count{sum+=UInt32(b[i])<<8};while sum>>16 != 0{sum=(sum&65535)+(sum>>16)};return ~UInt16(sum)}
}
