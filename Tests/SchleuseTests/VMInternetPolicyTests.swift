import Foundation
import Testing
@testable import SchleuseVMCore

private func policy() throws -> VMInternetPacketPolicy { try .init(configuration: VMLANConfiguration(), identifier: UUID(uuidString: "12345678-1234-1234-1234-123456789abc")!) }
private func packet(_ p: VMInternetPacketPolicy, incoming: Bool = false, source: [UInt8]? = nil, target: [UInt8]? = nil, payload: [UInt8] = [], sport: UInt16 = 49001, dport: UInt16 = 443) -> [UInt8] {
    let gateway: [UInt8] = [2,9,8,7,6,5]
    var f = (incoming ? p.guestMAC + gateway : gateway + p.guestMAC) + [8,0] + [UInt8](repeating:0,count:28)
    f[14]=0x45;f[22]=64;f[23]=17
    for (n,v) in [(16,UInt16(28+payload.count)),(34,sport),(36,dport),(38,UInt16(8+payload.count))] { f[n]=UInt8(v>>8);f[n+1]=UInt8(v&255) }
    f.replaceSubrange(26..<30,with:source ?? (incoming ? [1,1,1,1] : p.configuration.guest))
    f.replaceSubrange(30..<34,with:target ?? (incoming ? p.configuration.guest : [1,1,1,1]))
    return f+payload
}
private func dhcp(_ p:VMInternetPacketPolicy,incoming:Bool=true,options:[UInt8]=[53,1,2,255])->[UInt8]{
    var b=[UInt8](repeating:0,count:240);b[0]=incoming ? 2 : 1;b[1]=1;b[2]=6
    b.replaceSubrange(28..<34,with:p.guestMAC);b.replaceSubrange(236..<240,with:[99,130,83,99])
    b.replaceSubrange(44..<236,with:Array(repeating:65,count:192))
    return packet(p,incoming:incoming,source:incoming ? p.configuration.gateway : [0,0,0,0],target:incoming ? p.configuration.guest : [255,255,255,255],payload:b+options,sport:incoming ? 67 : 68,dport:incoming ? 68 : 67)
}
@Test func hostVPNPinsOnlyActualSystemTunnelNames() {
    for name in ["utun4","tun0","ppp123","ipsec2"] { #expect(VMVPNPin.allowsName(name)) }
    for name in ["en0","bridge100","utun","utun4\n","utun4;ls","utun１２","UTUN4","tun-1"] { #expect(!VMVPNPin.allowsName(name)) }
    #expect(throws: VMHostVPNError.self) { try VMVPNPin.capture("en0") }
}
@Test func workspaceInternetDropsPrivateReservedIPv6AndSpoofedPackets() throws {
    let p=try policy()
    let denied:[[UInt8]]=[[0,0,0,0],[10,0,0,1],[100,64,1,1],[100,127,255,254],[127,0,0,1],[169,254,1,1],[172,16,1,1],[172,31,1,1],[192,168,1,1],[192,0,0,1],[192,0,2,1],[198,18,1,1],[198,19,1,1],[198,51,100,1],[203,0,113,1],[224,0,0,251],[255,255,255,255]]
    for ip in denied {
        #expect(p.outbound(Data(packet(p,target:ip))) == nil)
        #expect(p.inbound(Data(packet(p,incoming:true,source:ip))) == nil)
    }
    for ip:[UInt8] in [[1,1,1,1],[9,9,9,9],[8,8,8,8],[31,76,39,207]] {
        #expect(p.outbound(Data(packet(p,target:ip))) != nil)
        #expect(p.inbound(Data(packet(p,incoming:true,source:ip))) != nil)
    }
    var frame=packet(p);frame[6]^=2;#expect(p.outbound(Data(frame)) == nil)
    frame=packet(p);frame[12]=0x86;frame[13]=0xdd;#expect(p.outbound(Data(frame)) == nil)
    frame=packet(p);frame[14]=0x46;#expect(p.outbound(Data(frame)) == nil)
    frame=packet(p);frame[20]=0x80;#expect(p.outbound(Data(frame)) == nil)
    #expect(p.outbound(Data(packet(p,source:[10,0,0,2]))) == nil)
    #expect(p.inbound(Data(packet(p,incoming:true,target:[10,0,0,2]))) == nil)
}
@Test func workspaceDHCPReplacesHostDNSAndRemovesHostNames() throws {
    let p=try policy()
    let options:[UInt8]=[53,1,2,6,4,192,168,1,1,12,4,104,111,115,116,15,3,108,97,110,119,3,1,97,0,1,4,255,0,0,0,3,4,10,0,0,1,255]
    let f=Array(try #require(p.inbound(Data(dhcp(p,options:options)))))
    #expect(f[86..<278].allSatisfy{$0==0})
    var i=282,found:[UInt8:[UInt8]]=[:]
    while i<f.count && f[i] != 255 { let key=f[i],n=Int(f[i+1]);found[key]=Array(f[(i+2)..<(i+2+n)]);i+=2+n }
    #expect(found[6]==[1,1,1,1,9,9,9,9])
    #expect(found[1]==[255,255,255,0] && found[3]==p.configuration.gateway)
    #expect(found[12]==nil && found[15]==nil && found[119]==nil)
    #expect(f[40]==0 && f[41]==0)
    var sum:UInt32=0
    for i in stride(from:14,to:34,by:2){sum+=UInt32(f[i])<<8|UInt32(f[i+1])}
    while sum>>16 != 0{sum=(sum&65535)+(sum>>16)}
    #expect(sum==65535)
    #expect(p.outbound(Data(dhcp(p,incoming:false))) != nil)
}
@Test func workspacePacketParserRejectsTruncatedAndMalformedFrames() throws {
    let p=try policy();let f=dhcp(p)
    for n in 0..<f.count { #expect(p.inbound(Data(f.prefix(n))) == nil) }
    #expect(p.inbound(Data(dhcp(p,options:[53,255,2,255]))) == nil)
    #expect(p.inbound(Data(dhcp(p,options:[53,1,2]))) == nil)
    var altered=f;altered[42+28]^=2;#expect(p.inbound(Data(altered)) == nil)
    altered=f;altered[20]=0x20;#expect(p.inbound(Data(altered)) == nil)
    #expect(throws: VMHostVPNError.self) { try VMInternetPacketPolicy(configuration:VMLANConfiguration(),identifier:UUID(),dnsServers:["192.168.1.1"]) }
    #expect(throws: VMHostVPNError.self) { try VMInternetPacketPolicy(configuration:VMLANConfiguration(),identifier:UUID(),dnsServers:[]) }
}

@Test func workspaceDNSRequestsTCPWithoutHostResolution() throws {
    let p=try policy()
    let query:[UInt8]=[1,2,1,0,0,1,0,0,0,0,0,0,7]+Array("example".utf8)+[3]+Array("com".utf8)+[0,0,1,0,1]
    let f=packet(p,payload:query,dport:53)
    let reply=Array(try #require(p.dnsTCPFallback(to:Data(f))))
    #expect(reply[44]&0x82==0x82 && reply[42]==1 && reply[43]==2)
    #expect(Array(reply[26..<30])==[1,1,1,1] && Array(reply[30..<34])==p.configuration.guest)
    #expect(Array(reply[54...])==Array(query[12...]))
    for n in 0..<f.count { #expect(p.dnsTCPFallback(to:Data(f.prefix(n)))==nil) }
    #expect(p.dnsTCPFallback(to:Data(packet(p,target:[8,8,8,8],payload:query,dport:53)))==nil)
    #expect(p.dnsTCPFallback(to:Data(packet(p,payload:query,dport:443)))==nil)
}
@Test func hostVPNPlanPersistsWithoutEnablingInternetForOldPlans() throws {
    let old=try JSONDecoder().decode(VMPlan.self,from:Data(#"{"network":"isolatedLAN"}"#.utf8))
    #expect(old.network == .isolatedLAN && old.vpnInterface.isEmpty && old.dnsOverTCP)
    var selected=old;selected.network = .hostVPN;selected.vpnInterface="utun4"
    #expect(try JSONDecoder().decode(VMPlan.self,from:JSONEncoder().encode(selected))==selected)
    try selected.validateNetwork()
    selected.vpnInterface="en0"
    #expect(throws: VMHostVPNError.self) { try selected.validateNetwork() }
}
