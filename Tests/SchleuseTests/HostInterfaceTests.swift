import Testing
@testable import SchleuseCore

@Test func vmnetLANIsNotAnAdditionalPhysicalInternetExit() {
    let configuration = """
    bridge100: flags=8a63<UP,BROADCAST,RUNNING> mtu 1500
        inet 192.168.231.1 netmask 0xffffff00
        member: vmenet0 flags=3<LEARNING,DISCOVER>
    """
    let route = """
       route to: 160.79.104.10
    destination: default
      interface: bridge100
          flags: <UP,DONE,CLONING,STATIC,IFSCOPE,GLOBAL>
    """
    #expect(NetworkGuard.isInternalVMBridge(interface: "bridge100", configuration: configuration, route: route))
    // A real uplink, including one routed through another VM, must still be tested.
    #expect(!NetworkGuard.isInternalVMBridge(interface: "bridge100", configuration: configuration, route: route + "\n gateway: 192.168.231.2"))
    #expect(!NetworkGuard.isInternalVMBridge(interface: "bridge100", configuration: configuration, route: route.replacingOccurrences(of: "<UP,", with: "<UP,GATEWAY,")))
    #expect(!NetworkGuard.isInternalVMBridge(interface: "bridge100", configuration: configuration + "\n member: en0 flags=3", route: route))
    #expect(!NetworkGuard.isInternalVMBridge(interface: "bridge100", configuration: configuration.replacingOccurrences(of: "vmenet0", with: "en4"), route: route))
    // Failed or ambiguous inspection cannot silently remove an interface from the test.
    #expect(!NetworkGuard.isInternalVMBridge(interface: "bridge100", configuration: "", route: route))
    #expect(!NetworkGuard.isInternalVMBridge(interface: "bridge100", configuration: configuration, route: ""))
    #expect(!NetworkGuard.isInternalVMBridge(interface: "bridge100", configuration: configuration, route: route.replacingOccurrences(of: "bridge100", with: "en0")))
    #expect(!NetworkGuard.isInternalVMBridge(interface: "en0", configuration: configuration, route: route))
}
