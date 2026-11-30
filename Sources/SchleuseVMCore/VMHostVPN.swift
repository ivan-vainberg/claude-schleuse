import Foundation
import Darwin
import CVMNet

private final class VMVPNPacketBox: @unchecked Sendable {
    weak var owner: VMHostVPN?
    let generation: UUID
    init(_ owner: VMHostVPN, generation: UUID) { self.owner=owner;self.generation=generation }
}
private func vmVPNReceive(_ context: UnsafeMutableRawPointer?, _ bytes: UnsafePointer<UInt8>?, _ size: Int) {
    guard let context, let bytes, (14...1514).contains(size) else { return }
    let box=Unmanaged<VMVPNPacketBox>.fromOpaque(context).takeUnretainedValue()
    box.owner?.enqueue(Data(bytes:bytes,count:size), generation:box.generation)
}
private func vmVPNDispose(_ context: UnsafeMutableRawPointer?) {
    if let context { Unmanaged<VMVPNPacketBox>.fromOpaque(context).release() }
}
private final class VMVPNFrameBudget: @unchecked Sendable {
    private let lock=NSLock()
    private var count=0
    func claim()->Bool{lock.lock();defer{lock.unlock()};guard count<128 else{return false};count+=1;return true}
    func release(){lock.lock();count-=1;lock.unlock()}
}
private final class VMVPNResources: @unchecked Sendable {
    // All mutations are serialized by VMHostVPN.queue.
    var native: OpaquePointer?
    var blocked=false
    var stopped=false
    let guest:FileHandle
    let peer:FileHandle
    init(native:OpaquePointer,guest:FileHandle,peer:FileHandle){self.native=native;self.guest=guest;self.peer=peer}
    @discardableResult func closeNative()->Int32{guard let native else{return 1000};self.native=nil;if #available(macOS 26,*){return SCVMNetCloseAndWait(native)};return 1001}
    func close(){guard !stopped else{return};stopped=true;blocked=true;closeNative();try? guest.close()}
}

/// Ethernet gateway whose vmnet uplink is bound to one exact host VPN interface.
/// The guest never receives vmnet's unrestricted host/LAN access or host DNS.
/// A lost/replaced VPN blocks forwarding until an explicit reconnect succeeds.
public final class VMHostVPN: @unchecked Sendable {
    public let guestHandle:FileHandle
    public let configuration:VMLANConfiguration
    public let guestMAC:[UInt8]
    private let policy:VMInternetPacketPolicy
    private let dnsOverTCP:Bool
    private let queue=DispatchQueue(label:"schleuse.vm.vpn")
    private let budget=VMVPNFrameBudget()
    private let resources:VMVPNResources
    private let readSource:DispatchSourceRead
    private let timer:DispatchSourceTimer
    private var pin:VMVPNPin
    private var generation=UUID()
    private let onBlocked:@Sendable(String)->Void

    /// Construct on a background task; native network reservation may take 10 s.
    public init(configuration:VMLANConfiguration,identifier:UUID,pin:VMVPNPin,
                dnsServers:[String]=["1.1.1.1","9.9.9.9"],dnsOverTCP:Bool=true,onBlocked:@escaping @Sendable(String)->Void) throws {
        guard #available(macOS 26,*) else{throw VMHostVPNError.unavailable}
        let policy=try VMInternetPacketPolicy(configuration:configuration,identifier:identifier,dnsServers:dnsServers)
        guard pin.isCurrent else{throw VMHostVPNError.invalidTunnel}
        let native=try Self.createNative(configuration:configuration,mac:policy.guestMAC,pin:pin)
        var pair:[Int32]=[-1,-1]
        guard socketpair(AF_UNIX,SOCK_DGRAM,0,&pair)==0 else{SCVMNetClose(native);throw VMHostVPNError.transport}
        let guest=FileHandle(fileDescriptor:pair[0],closeOnDealloc:true),peer=FileHandle(fileDescriptor:pair[1],closeOnDealloc:true)
        guard fcntl(pair[0],F_SETFD,FD_CLOEXEC)==0,fcntl(pair[1],F_SETFD,FD_CLOEXEC)==0,
              fcntl(pair[1],F_SETFL,O_NONBLOCK)==0 else{SCVMNetClose(native);try? guest.close();try? peer.close();throw VMHostVPNError.transport}
        var sendSize:Int32=65_536,receiveSize:Int32=262_144
        _=setsockopt(pair[1],SOL_SOCKET,SO_SNDBUF,&sendSize,socklen_t(MemoryLayout.size(ofValue:sendSize)))
        _=setsockopt(pair[1],SOL_SOCKET,SO_RCVBUF,&receiveSize,socklen_t(MemoryLayout.size(ofValue:receiveSize)))
        self.configuration=configuration;self.guestMAC=policy.guestMAC;self.policy=policy;self.pin=pin
        self.onBlocked=onBlocked;self.dnsOverTCP=dnsOverTCP;guestHandle=guest
        resources=VMVPNResources(native:native,guest:guest,peer:peer)
        readSource=DispatchSource.makeReadSource(fileDescriptor:pair[1],queue:queue)
        timer=DispatchSource.makeTimerSource(queue:queue)
        readSource.setCancelHandler{try? peer.close()}
        readSource.setEventHandler{[weak self] in self?.readGuest()}
        timer.schedule(deadline:.now()+0.2,repeating:0.2)
        timer.setEventHandler{[weak self] in
            guard let self,!self.resources.stopped,!self.resources.blocked else{return}
            // Read the current property, not the initial constructor argument:
            // reconnect may have deliberately selected another system tunnel.
            if !self.pin.isCurrent{self.block(VMHostVPNError.tunnelChanged)}
        }
        readSource.resume();timer.resume()
        do{try setReceiver(native)}catch{stop();throw error}
    }
    private static func createNative(configuration:VMLANConfiguration,mac:[UInt8],pin:VMVPNPin)throws->OpaquePointer{
        guard #available(macOS 26,*),pin.isCurrent else{throw VMHostVPNError.invalidTunnel}
        var result:Int32=1001
        let native=pin.name.withCString{name in configuration.gatewayAddress.withCString{gateway in
            mac.withUnsafeBufferPointer{bytes in SCVMNetCreate(name,pin.index,gateway,bytes.baseAddress,&result)}
        }}
        guard let native else{throw VMHostVPNError.system(Int(result))}
        guard pin.isCurrent else{SCVMNetClose(native);throw VMHostVPNError.tunnelChanged}
        return native
    }
    private func setReceiver(_ native:OpaquePointer)throws{
        guard #available(macOS 26,*) else{throw VMHostVPNError.unavailable}
        let pointer=Unmanaged.passRetained(VMVPNPacketBox(self,generation:generation)).toOpaque()
        let result=SCVMNetSetReceiver(native,pointer,vmVPNReceive,vmVPNDispose)
        if result != 1000{Unmanaged<VMVPNPacketBox>.fromOpaque(pointer).release();throw VMHostVPNError.system(Int(result))}
    }
    fileprivate func enqueue(_ data:Data,generation:UUID){
        guard budget.claim() else{return}
        let budget=budget
        queue.async{[weak self] in
            defer{budget.release()}
            guard let self,!resources.stopped,!resources.blocked,self.generation==generation else{return}
            guard pin.isCurrent else{block(VMHostVPNError.tunnelChanged);return}
            guard let frame=policy.inbound(data) else{return}
            _=frame.withUnsafeBytes{send(self.resources.peer.fileDescriptor,$0.baseAddress,$0.count,MSG_DONTWAIT)}
        }
    }
    private func readGuest(){
        var bytes=[UInt8](repeating:0,count:65_536)
        for _ in 0..<64{
            let count=recv(resources.peer.fileDescriptor,&bytes,bytes.count,MSG_DONTWAIT)
            if count<0 && (errno==EAGAIN || errno==EWOULDBLOCK){break}
            if count<0 && errno==EINTR{continue}
            guard count>0 else{readSource.cancel();block(VMHostVPNError.transport);break}
            guard !resources.stopped,!resources.blocked,count<=1514 else{continue}
            guard pin.isCurrent else{block(VMHostVPNError.tunnelChanged);continue}
            guard let native=resources.native,let frame=policy.outbound(Data(bytes.prefix(count))) else{continue}
            if dnsOverTCP,let response=policy.dnsTCPFallback(to:frame){
                _=response.withUnsafeBytes{send(resources.peer.fileDescriptor,$0.baseAddress,$0.count,MSG_DONTWAIT)}
                continue
            }
            if #available(macOS 26,*){
                let result=frame.withUnsafeBytes{SCVMNetSend(native,$0.bindMemory(to:UInt8.self).baseAddress,$0.count)}
                if result != 1000 && result != 1007{block(VMHostVPNError.transport)}
            }
        }
    }
    private func block(_ error:VMHostVPNError){
        guard !resources.stopped,!resources.blocked else{return}
        // Close the packet gate immediately, but do not tear vmnet down while
        // the VPN provider may still be removing its interface. Kernel pinning
        // prevents fallback. Native teardown waits for explicit reconnect/stop.
        resources.blocked=true;onBlocked(error.localizedDescription)
    }
    /// Call on a background task. The Unix NIC stays attached to the running
    /// guest, while old NAT state is discarded and a new pinned uplink is made.
    public func reconnect(pin newPin:VMVPNPin)throws{
        try queue.sync{
            guard !resources.stopped else{throw VMHostVPNError.transport}
            resources.blocked=true
            let closed=resources.closeNative()
            guard closed==1000 else{throw VMHostVPNError.system(Int(closed))}
            generation=UUID()
            let native=try Self.createNative(configuration:configuration,mac:guestMAC,pin:newPin)
            resources.native=native
            do{try setReceiver(native)}catch{resources.closeNative();throw error}
            pin=newPin;resources.blocked=false
        }
    }
    public func stop(){
        readSource.cancel();timer.cancel()
        let resources=resources
        queue.async{resources.close()}
    }
    deinit{
        readSource.cancel();timer.cancel()
        let resources=resources
        queue.async{resources.close()}
    }
}
