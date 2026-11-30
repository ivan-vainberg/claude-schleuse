#if arch(arm64)
import Foundation
import Virtualization

@MainActor
public enum VMConfiguration {
    public static func prepareIdentity(in bundle: URL, image: VZMacOSRestoreImage) throws {
        guard let requirements = image.mostFeaturefulSupportedConfiguration else { throw VMStorageError.invalidResources }
        try requirements.hardwareModel.dataRepresentation.write(to: bundle.appendingPathComponent(VMStorage.hardwareName), options: .withoutOverwriting)
        try VZMacMachineIdentifier().dataRepresentation.write(to: bundle.appendingPathComponent(VMStorage.machineName), options: .withoutOverwriting)
        _ = try VZMacAuxiliaryStorage(creatingStorageAt: bundle.appendingPathComponent(VMStorage.auxiliaryName), hardwareModel: requirements.hardwareModel)
    }
    public static func make(bundle: URL, manifest: VMManifest, isolatedLAN: VMIsolatedLAN? = nil, hostVPN: VMHostVPN? = nil) throws -> VZVirtualMachineConfiguration {
        try VMStorage.validateFiles(in: bundle, manifest: manifest)
        let config = VZVirtualMachineConfiguration()
        config.cpuCount = manifest.plan.cpuCount
        config.memorySize = manifest.plan.memoryBytes
        config.bootLoader = VZMacOSBootLoader()
        let platform = VZMacPlatformConfiguration()
        try VMStorage.requireFile(bundle.appendingPathComponent(VMStorage.hardwareName), maximumBytes: 16_777_216)
        try VMStorage.requireFile(bundle.appendingPathComponent(VMStorage.machineName), maximumBytes: 65_536)
        guard let hardware = VZMacHardwareModel(dataRepresentation: try Data(contentsOf: bundle.appendingPathComponent(VMStorage.hardwareName))), hardware.isSupported,
              let identity = VZMacMachineIdentifier(dataRepresentation: try Data(contentsOf: bundle.appendingPathComponent(VMStorage.machineName))) else { throw VMStorageError.invalidWorkspace }
        platform.hardwareModel = hardware
        platform.machineIdentifier = identity
        platform.auxiliaryStorage = VZMacAuxiliaryStorage(url: bundle.appendingPathComponent(VMStorage.auxiliaryName))
        config.platform = platform
        let disk = try VZDiskImageStorageDeviceAttachment(url: bundle.appendingPathComponent(VMStorage.diskName), readOnly: false, cachingMode: .automatic, synchronizationMode: .fsync)
        config.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: disk)]
        config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        let graphics = VZMacGraphicsDeviceConfiguration()
        graphics.displays = [VZMacGraphicsDisplayConfiguration(widthInPixels: 1920, heightInPixels: 1200, pixelsPerInch: 144)]
        config.graphicsDevices = [graphics]
        if #available(macOS 14, *) { config.keyboards = [VZMacKeyboardConfiguration()] }
        else { config.keyboards = [VZUSBKeyboardConfiguration()] }
        config.pointingDevices = [VZMacTrackpadConfiguration()]
        if manifest.plan.network == .isolatedLAN {
            guard let isolatedLAN,
                  isolatedLAN.responder.configuration == (try VMLANConfiguration(subnet: manifest.plan.lanSubnet)) else { throw VMStorageError.invalidNetwork }
            let network = VZVirtioNetworkDeviceConfiguration()
            network.attachment = VZFileHandleNetworkDeviceAttachment(fileHandle: isolatedLAN.guestHandle)
            // Stable within this workspace; no physical NIC or host Wi-Fi is passed through.
            network.macAddress = try VMMACAddress.from(identifier: manifest.identifier)
            config.networkDevices = [network]
        } else if manifest.plan.network == .hostVPN {
            guard #available(macOS 26, *), let hostVPN,
                  hostVPN.configuration == (try VMLANConfiguration(subnet: manifest.plan.lanSubnet)) else { throw VMHostVPNError.unavailable }
            let network = VZVirtioNetworkDeviceConfiguration()
            network.attachment = VZFileHandleNetworkDeviceAttachment(fileHandle: hostVPN.guestHandle)
            network.macAddress = try VMMACAddress.from(identifier: manifest.identifier)
            config.networkDevices = [network]
        }
        // Intentionally no directory sharing, clipboard agent, USB storage,
        // host disks, audio input, camera, sockets, or bridged interfaces.
        try config.validate()
        return config
    }
}
@MainActor
enum VMMACAddress {
    static func from(identifier: UUID) throws -> VZMACAddress {
        let raw = withUnsafeBytes(of: identifier.uuid) { Array($0) }
        let text = ([UInt8(0x02)] + Array(raw.prefix(5))).map { String(format: "%02x", $0) }.joined(separator: ":")
        guard let mac = VZMACAddress(string: text) else { throw VMStorageError.invalidWorkspace }
        return mac
    }
}
#endif
