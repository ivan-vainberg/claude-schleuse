import Foundation
import SchleuseCore
import Darwin

/// Settings that survive daemon restarts and reboots.
struct DaemonConfig: Codable {
    var browserProtection = BrowserProtectionSettings()
    var googleFilteringMode = GoogleFilteringMode.strict
    var ipGuardSettings = IPGuardSettings()
    var serviceProfilesVersion = 2
    var guardEnabled = false
    var enableAtBoot = false
    var services = TargetDomains.defaultEnabledServices
    var autoFreeze = true
    var polzaDirect = false
    var directDomains: [String] = []
    var additionalVPNHosts: [String] = []
    var preventedLeakCount = 0
    /// Host of the user's VPN server. Only the host is kept: a full link carries credentials.
    var customVPNEndpoint: String? = nil
    /// Last addresses that host resolved to, used when DNS is unavailable (e.g. while the tunnel is down).
    var customVPNIPs: [String]? = nil

    init() {}

    /// A key missing from an older config file keeps its default instead of discarding the whole file.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        browserProtection = try c.decodeIfPresent(BrowserProtectionSettings.self, forKey: .browserProtection) ?? BrowserProtectionSettings()
        googleFilteringMode = (try? c.decodeIfPresent(GoogleFilteringMode.self, forKey: .googleFilteringMode)) ?? .strict
        ipGuardSettings = try c.decodeIfPresent(IPGuardSettings.self, forKey: .ipGuardSettings) ?? IPGuardSettings()
        guardEnabled = try c.decodeIfPresent(Bool.self, forKey: .guardEnabled) ?? false
        enableAtBoot = try c.decodeIfPresent(Bool.self, forKey: .enableAtBoot) ?? false
        services = try c.decodeIfPresent([String].self, forKey: .services) ?? TargetDomains.defaultEnabledServices
        let profilesVersion = try c.decodeIfPresent(Int.self, forKey: .serviceProfilesVersion) ?? 0
        if profilesVersion == 0, services.contains("Gemini"), !services.contains("Antigravity") { services.append("Antigravity") }
        if profilesVersion < 2 {
            if services.contains("ChatGPT"), !services.contains("Codex") { services.append("Codex") }
            if browserProtection.services.contains("ChatGPT"), !browserProtection.services.contains("Codex") { browserProtection.services.append("Codex") }
        }
        serviceProfilesVersion = 2
        autoFreeze = try c.decodeIfPresent(Bool.self, forKey: .autoFreeze) ?? true
        polzaDirect = try c.decodeIfPresent(Bool.self, forKey: .polzaDirect) ?? false
        directDomains = try c.decodeIfPresent([String].self, forKey: .directDomains) ?? (polzaDirect ? ["polza.ai"] : [])
        additionalVPNHosts = try c.decodeIfPresent([String].self, forKey: .additionalVPNHosts) ?? []
        preventedLeakCount = try c.decodeIfPresent(Int.self, forKey: .preventedLeakCount) ?? 0
        customVPNEndpoint = try c.decodeIfPresent(String.self, forKey: .customVPNEndpoint)
        customVPNIPs = try c.decodeIfPresent([String].self, forKey: .customVPNIPs)
    }

    static func load() -> DaemonConfig {
        guard let data = FileManager.default.contents(atPath: SchleuseSocketConfig.configPath),
              var cfg = try? JSONDecoder().decode(DaemonConfig.self, from: data) else { return DaemonConfig() }
        // Earlier builds stored the whole link; reduce it to the host.
        if let stored = cfg.customVPNEndpoint {
            let host = TargetDomains.parseEndpointHost(from: stored)
            let safe = host.flatMap { TargetDomains.isProtectedAIHost($0) ? nil : $0 }
            if safe != stored {
                cfg.customVPNEndpoint = safe
                cfg.customVPNIPs = nil
                cfg.save()
            }
        }
        return cfg
    }

    func save() {
        try? FileManager.default.createDirectory(atPath: SchleuseSocketConfig.supportDirectory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(self) {
            try? data.write(to: URL(fileURLWithPath: SchleuseSocketConfig.configPath), options: .atomic)
            chmod(SchleuseSocketConfig.configPath, 0o600)
        }
    }
}

private let logClock: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return formatter
}()
private let logLock = NSLock()

/// Every line carries a timestamp, so events can be matched against other apps' logs.
func log(_ message: String) {
    logLock.lock()
    defer { logLock.unlock() }
    print("\(logClock.string(from: Date())) [SchleuseDaemon] \(message)")
    fflush(stdout)
}

final class DaemonServer: @unchecked Sendable {
    private var state = SchleuseState()
    private var config = DaemonConfig.load()
    private let lock = NSLock()
    /// Serialises everything that talks to pfctl, so two commands can never interleave rule loads.
    private let commandQueue = DispatchQueue(label: "com.vainberg.claude-schleuse.commands")
    private let pfQueue = DispatchQueue(label: "com.vainberg.claude-schleuse.pf")
    private var serverFD: Int32 = -1
    private let socketPath = ProcessInfo.processInfo.environment["SCHLEUSE_MANAGED"] == "1"
        ? SchleuseSocketConfig.managedSocketPath : SchleuseSocketConfig.standardSocketPath
    private let ipChecker = ExternalIPChecker()
    private var ipContext: ExternalIPContext?
    private var ipCheckInFlight = false
    private var ipLastAttempt = Date.distantPast
    private var ipGeneration = 0
    private var ipGateQueued = false
    // Owned by pfQueue. Keep the last loaded targets so an IP lock needs no DNS lookup.
    private var cachedTargets: Set<String> = []
    private var cachedGoogleFallback: Set<String> = []
    private var cachedGoogleIPs: Set<String> = []
    private var pendingStateKills: Set<String> = []
    private var cachedDirectTargets: Set<String> = []
    private var cachedEndpoints: Set<String> = []
    private var cachedIPSources: Set<String> = []
    private var cachedSelection = ""
    private var wasVPNActive = false
    private var pauseDeadline: Date?
    private var tick = 0
    private var signalSources: [DispatchSourceSignal] = []
    /// True when launchd handed us the listening socket (normal installed mode).
    private var socketFromLaunchd = false
    /// Last command that changed something; read-only polls do not count.
    private var lastActivity = Date()
    private var activeClients = 0
    /// With the guard off the daemon has nothing to do and exits after this long without commands.
    private static let idleExitSeconds: TimeInterval = 15

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: Lifecycle

    func start() -> Never {
        guard geteuid() == 0 else {
            log("Нужны права root: pf и заморозка чужих процессов без них недоступны. Запустите через scripts/install.sh.")
            exit(1)
        }
        signal(SIGPIPE, SIG_IGN)
        adoptLaunchdSocket()
        // Started by hand (development): a second instance must not steal the socket from a healthy one.
        if !socketFromLaunchd, SchleuseClient.isDaemonAwake {
            log("Другой экземпляр демона уже работает. Выход.")
            exit(0)
        }
        log("Запуск (PID \(getpid()), \(socketFromLaunchd ? "по обращению через launchd" : "вручную"))")
        try? "\(getpid())".write(toFile: SchleuseSocketConfig.runningMarkerPath, atomically: true, encoding: .utf8)

        let thawed = ProcessManager.shared.adoptPersistence(at: SchleuseSocketConfig.frozenStatePath)
        if thawed > 0 { log("Разморожено \(thawed) процессов, оставшихся от прошлого запуска.") }

        let marker = FileManager.default.contents(atPath: SchleuseSocketConfig.guardMarkerPath)
        let legacyRulesPresent = marker?.isEmpty == true && PFController.shared.isPFEnabled()
            && !PFController.shared.checkAnchorRules().isEmpty
        let resumeGuard = GuardStartupPolicy.shouldRestore(enableAtBoot: config.enableAtBoot,
            marker: marker, currentBootID: GuardStartupPolicy.bootID, legacyRulesPresent: legacyRulesPresent)
        setGuardMarker(resumeGuard)
        if config.guardEnabled != resumeGuard {
            config.guardEnabled = resumeGuard
            config.save()
        }

        locked {
            state.browserProtection = config.browserProtection
            state.googleFilteringMode = config.googleFilteringMode
            state.googleDNSFallback = false
            state.helperVersion = "1.5"
            state.managementAuthorizationVersion = 1
            state.ipGuard = IPGuardState(settings: config.ipGuardSettings,
                status: config.ipGuardSettings.enabled ? .pending : .off)
            state.supportedServices = TargetDomains.allServiceKeys
            state.enabledServices = config.services
            state.autoFreeze = config.autoFreeze
            state.enableAtBoot = config.enableAtBoot
            state.polzaDirect = config.directDomains.contains("polza.ai")
            state.directDomains = config.directDomains
            state.additionalVPNHosts = config.additionalVPNHosts
            state.preventedLeakCount = config.preventedLeakCount
            state.isGuardActive = config.guardEnabled
            state.customVPNEndpoint = config.customVPNEndpoint
            state.vpnEndpointIPs = config.customVPNIPs ?? []
        }

        setupSignalHandlers()
        setupSocket()

        if config.guardEnabled {
            pfQueue.async { [self] in
                let result = applyGuard()
                log("Восстановление защиты после сбоя демона: \(result.message)")
            }
        }

        Thread.detachNewThread { [self] in monitorLoop() }
        Thread.detachNewThread { [self] in acceptLoop() }
        dispatchMain()
    }

    private func setupSignalHandlers() {
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            source.setEventHandler { [self] in
                log("Получен сигнал \(sig). Снимаю правила и размораживаю процессы.")
                pfQueue.sync { teardownFirewall() }
                ProcessManager.shared.resumeProcesses()
                cleanExit()
            }
            source.resume()
            signalSources.append(source)
        }
    }

    /// Takes the listening socket from launchd, which created it and starts us on the first connection.
    private func adoptLaunchdSocket() {
        // The API wants a non-optional pointer to overwrite, so it gets a placeholder to start with.
        let placeholder = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        defer { placeholder.deallocate() }
        var fds = placeholder
        var count = 0
        guard launch_activate_socket("Listeners", &fds, &count) == 0, fds != placeholder else { return }
        defer { free(fds) }
        guard count > 0 else { return }
        serverFD = fds[0]
        for index in 1..<count { close(fds[index]) }
        socketFromLaunchd = true
    }

    /// Leaves without touching launchd's socket, so the next command can start us again.
    private func cleanExit() -> Never {
        unlink(SchleuseSocketConfig.runningMarkerPath)
        if !socketFromLaunchd { unlink(socketPath) }
        exit(0)
    }

    private func setGuardMarker(_ on: Bool) {
        if on {
            let data = GuardStartupPolicy.bootID.map { Data($0.utf8) } ?? Data()
            try? data.write(to: URL(fileURLWithPath: SchleuseSocketConfig.guardMarkerPath), options: .atomic)
            chmod(SchleuseSocketConfig.guardMarkerPath, 0o600)
        } else {
            unlink(SchleuseSocketConfig.guardMarkerPath)
        }
    }

    private func setupSocket() {
        if socketFromLaunchd {
            log("IPC socket: \(socketPath) (от launchd)")
            return
        }
        unlink(socketPath)
        serverFD = SchleuseSocketConfig.open(path: socketPath, bindInstead: true)
        guard serverFD >= 0 else {
            log("Не удалось открыть сокет \(socketPath): errno \(errno)")
            exit(1)
        }
        // Anyone may connect (the app runs as the logged-in user); what they may *do* is decided per command.
        chmod(socketPath, 0o666)
        guard listen(serverFD, 16) == 0 else {
            log("listen() failed: errno \(errno)")
            exit(1)
        }
        log("IPC socket: \(socketPath)")
    }

    // MARK: Firewall

    /// Builds and loads the ruleset for the current settings, then proves it works. Runs on pfQueue.
    private func applyGuard(clearExistingConnections: Bool = false) -> (ok: Bool, message: String) {
        let keys = locked { config.browserProtection.effectiveServices(native: config.services) }
        let routing = locked { (config.directDomains, config.additionalVPNHosts) }
        let googleMode = locked { config.googleFilteringMode }
        let hosts = TargetDomains.routingHosts(services: keys, directDomains: routing.0, additionalVPNHosts: routing.1)
        let resolved = TargetDomains.resolveByHost(hosts: hosts)
        let hostIPs = Set(resolved.values.flatMap { $0 })
        let targets = TargetDomains.staticCIDRs(for: keys, googleMode: googleMode).union(hostIPs)
        let googleFallback = GoogleFilteringPolicy.fallbackRanges(services: keys, mode: googleMode, resolved: resolved)
        var endpoints = NetworkGuard.shared.vpnEndpointHostRoutes()
        endpoints.formUnion(resolveCustomEndpoint())
        // Whatever the source, an address that an AI name resolves to is never allow-listed.
        endpoints = endpoints.filter(TargetDomains.isNumericIP).subtracting(hostIPs)
        locked { state.vpnEndpointIPs = endpoints.sorted() }
        let pf = PFController.shared

        do {
            let selection = ([googleMode.rawValue] + keys.sorted() + routing.0.sorted() + routing.1.sorted()).joined(separator: "|")
            if selection != cachedSelection { cachedTargets = []; cachedGoogleIPs = []; pendingStateKills = []; cachedSelection = selection }
            let googleHosts = TargetDomains.services.filter { keys.contains($0.key) && GoogleFilteringPolicy.services.contains($0.key) }.flatMap(\.hosts)
            let googleIPs = Set(googleHosts.flatMap { resolved[$0] ?? [] })
            let addedGoogle = googleMode == .resolvedAddresses
                ? googleIPs.subtracting(cachedGoogleIPs).union(googleFallback.subtracting(cachedGoogleFallback)) : []
            pendingStateKills.formUnion(addedGoogle)
            cachedGoogleIPs.formUnion(googleIPs)
            cachedTargets.formUnion(targets)
            cachedGoogleFallback = googleFallback
            let guardedTargets = cachedTargets.union(cachedGoogleFallback)
            cachedEndpoints = endpoints
            cachedDirectTargets = TargetDomains.resolve(hosts: routing.0)
            if locked({ config.ipGuardSettings.enabled }) {
                cachedIPSources = TargetDomains.resolve(hosts: ["4.ident.me", "6.ident.me", "checkip.amazonaws.com", "api.ipify.org", "api6.ipify.org", "icanhazip.com", "ifconfig.co"])
            }
            let block = locked { IPGuardPolicy.mustBlock(state.ipGuard?.status ?? .off) }
            let blockV6 = locked { config.ipGuardSettings.enabled && state.ipGuard?.report?.context.checkIPv6 != true }
            try pf.loadAnchor(rules: pf.generateRules(targetIPs: block ? guardedTargets.union(cachedDirectTargets) : guardedTargets,
                vpnEndpoints: endpoints, blockAllTargets: block, blockIPv6Targets: blockV6, ipCheckSourceIPs: cachedIPSources))
            if clearExistingConnections { pendingStateKills.formUnion(guardedTargets) }
            if !pendingStateKills.isEmpty, !pf.killStates(to: pendingStateKills, sparing: cachedEndpoints) {
                throw NSError(domain: "NetworkGuard", code: 1, userInfo: [NSLocalizedDescriptionKey: "Не удалось закрыть прежние соединения к защищаемым адресам."])
            }
            pendingStateKills = []
            if block { _ = pf.killStates(to: guardedTargets.union(cachedDirectTargets), sparing: cachedEndpoints) }
            locked { state.ipGuard?.trafficBlocked = block; state.ipGuard?.ipv6Blocked = block || blockV6; state.googleDNSFallback = !googleFallback.isEmpty }
        } catch {
            let message = error.localizedDescription
            locked {
                state.lastError = message
                state.leakProbePassed = false
                state.pfRuleCount = 0
                state.pfAttachMode = .none
            }
            return (false, message)
        }

        // Loaded is not the same as evaluated: confirm the kernel really refuses direct traffic.
        let primary = TargetDomains.probeIPv4(among: hostIPs, services: keys)
        let polza = hosts.contains("polza.ai") ? TargetDomains.resolve(host: "polza.ai").first { !$0.contains(":") } : nil
        let probeIPs = hosts.contains("polza.ai") ? [primary, polza] : [primary]
        var probeRan = false
        func leaks() -> [String] {
            guard probeIPs.allSatisfy({ $0 != nil }) else { return ["probe address unavailable"] }
            for ip in probeIPs.compactMap({ $0 }) {
                let before = pf.blockPacketCount()
                let result = NetworkGuard.shared.leakProbe(probeIP: ip)
                let after = pf.blockPacketCount()
                probeRan = true
                guard FirewallEvidence.proved(before: before, after: after,
                    blocked: result.blocked.count, leaking: result.leaking.count,
                    untested: result.untested.count) else {
                    return result.leaking.isEmpty
                        ? ["kernel block evidence missing; blocked=\(result.blocked.joined(separator: ",")); untested=\(result.untested.joined(separator: ",")); packets=\(before.map(String.init) ?? "unknown")->\(after.map(String.init) ?? "unknown")"]
                        : result.leaking
                }
            }
            return []
        }

        // Do not rewrite the machine's main firewall policy to make our anchor work.
        let mode: PFAttachMode = pf.mainRulesetReferencesAnchor() ? .wildcard : .none
        let leaking = mode == .none ? ["anchor is not evaluated; main policy left unchanged"] : leaks()

        let ruleCount = pf.checkAnchorRules().count
        let ok = leaking.isEmpty && ruleCount > 0
        let message = ok
            ? "Защита включена: \(targets.count) адресов и подсетей, \(ruleCount) правил, режим \(mode.rawValue)"
            : "Правила загружены, но блокировка прямого выхода ещё не подтверждена (\(leaking.joined(separator: ", ")))"
        locked {
            state.pfRuleCount = ruleCount
            state.pfAttachMode = mode
            state.leakProbePassed = probeRan ? leaking.isEmpty : nil
            state.lastError = ok ? nil : message
        }
        return (ok, message)
    }

    /// Addresses of the user's VPN server: freshly resolved, or the cached ones when DNS fails.
    private func resolveCustomEndpoint() -> Set<String> {
        guard let host = locked({ config.customVPNEndpoint }), !host.isEmpty else { return [] }
        let fresh = TargetDomains.resolveEndpointIPs(input: host).ips
        if fresh.isEmpty {
            return Set(locked { config.customVPNIPs ?? [] })
        }
        locked {
            if config.customVPNIPs.map(Set.init) != fresh {
                config.customVPNIPs = fresh.sorted()
                config.save()
            }
        }
        return fresh
    }

    /// Removes our rules and gives back the pf enable reference. Runs on pfQueue.
    @discardableResult
    private func teardownFirewall() -> String? {
        let pf = PFController.shared
        do { try pf.flushAnchor() }
        catch { return error.localizedDescription }
        pf.releasePF()
        locked {
            state.ipGuard?.trafficBlocked = false
            state.ipGuard?.ipv6Blocked = false
            state.pfRuleCount = 0
            state.pfAttachMode = .none
            state.leakProbePassed = nil
        }
        return nil
    }

    // MARK: Monitoring

    private func monitorLoop() {
        while true {
            // With the guard off there is nothing to watch: no route lookups, no process scans.
            let (working, idleFor, busy) = locked {
                (state.isGuardActive, Date().timeIntervalSince(lastActivity), activeClients > 0)
            }
            if working {
                // This thread never returns to a run loop, so it needs its own pool per iteration.
                autoreleasepool { monitorTick() }
            } else if socketFromLaunchd, !busy, !locked({ ipCheckInFlight }), idleFor > Self.idleExitSeconds {
                log("Защита выключена, команд нет \(Int(Self.idleExitSeconds)) с. Демон завершает работу.")
                ProcessManager.shared.resumeProcesses()
                cleanExit()
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    private func monitorTick() {
        tick += 1
        let route = NetworkGuard.shared.checkRoute()
        let services = Set(locked { config.services })
        if tick % 2 == 1 { pollIPGuard() }

        // The process list is only for display; the breach path below always rescans.
        if tick % 4 == 1 {
            let procs = ProcessManager.shared.scanProtectedProcesses(categories: services, includeBrowsers: locked { config.browserProtection.enabled })
            locked { state.protectedProcesses = procs }
        }

        enum Action { case none, freeze, resume, unpause }
        let action: Action = locked {
            state.currentInterface = route.interface
            state.isVPN = route.isVPN
            state.tunnelMode = route.tunnelMode
            state.frozenPIDs = ProcessManager.shared.frozenPIDs

            var result = Action.none
            if state.isPaused, let deadline = pauseDeadline {
                state.pauseRemainingSeconds = max(0, Int(deadline.timeIntervalSinceNow.rounded(.up)))
                if deadline <= Date() { result = .unpause }
            }

            // A failed lookup says nothing about the tunnel. Treating it as a drop would freeze
            // every protected app for no reason, so such a tick changes nothing.
            guard route.interface != "unknown" else { return result }

            let live = state.isGuardActive && !state.isPaused
            if live && wasVPNActive && !route.isVPN && !state.isBreached {
                state.isBreached = true
                state.preventedLeakCount += 1
                state.lastBreachTime = Date()
                config.preventedLeakCount = state.preventedLeakCount
                config.save()
                result = config.autoFreeze ? .freeze : .none
                log("🚨 Туннель упал, маршрут ушёл на \(route.interface). Прямой трафик к ИИ закрыт фаерволом.")
            } else if route.isVPN && state.isBreached {
                state.isBreached = false
                result = .resume
                log("✅ Туннель восстановлен на \(route.interface).")
            }
            wasVPNActive = route.isVPN
            return result
        }

        switch action {
        case .freeze:
            let pids = ProcessManager.shared.scanProtectedProcesses(categories: services).map { $0.pid }
            let frozen = ProcessManager.shared.freezeProcesses(pids)
            locked { state.frozenPIDs = ProcessManager.shared.frozenPIDs }
            log("❄️ Заморожено процессов: \(frozen.count)")
        case .resume:
            let resumed = ProcessManager.shared.resumeProcesses()
            locked { state.frozenPIDs = [] }
            if !resumed.isEmpty { log("▶️ Разморожено процессов: \(resumed.count)") }
        case .unpause:
            endPause()
        case .none:
            break
        }

        let live = locked { state.isGuardActive && !state.isPaused }
        guard live else { return }

        // Every 10 s: if somebody flushed our anchor or disabled pf, put the rules back.
        if tick % 20 == 0 {
            pfQueue.async { [self] in
                guard locked({ state.isGuardActive && !state.isPaused }) else { return }
                let count = PFController.shared.checkAnchorRules().count
                if count == 0 || !PFController.shared.isPFEnabled() {
                    log("Правила исчезли из ядра или pf выключен. Загружаю заново.")
                    _ = applyGuard()
                } else {
                    locked { state.pfRuleCount = count }
                    let needsProof = locked { state.leakProbePassed != true && state.currentInterface != "unknown" }
                    if needsProof {
                        let result = applyGuard()
                        if result.ok { log("Блокировка подтверждена после появления сети.") }
                    }
                }
            }
        }
        // Every 60 s: CDN addresses rotate, so add whatever the names resolve to now.
        if tick % 120 == 0 {
            pfQueue.async { [self] in
                guard locked({ state.isGuardActive && !state.isPaused }) else { return }
                if locked({ config.googleFilteringMode == .resolvedAddresses && !config.browserProtection.effectiveServices(native: config.services).isDisjoint(with: GoogleFilteringPolicy.services) }) {
                    // Reevaluate DNS fallback without retaining its broad ranges
                    // in the monotonically growing exact-address cache.
                    _ = applyGuard()
                    return
                }
                let settings = locked { (Array(config.browserProtection.effectiveServices(native: config.services)), config.directDomains, config.additionalVPNHosts) }
                let addresses = TargetDomains.resolveRoutingIPs(services: Set(settings.0), directDomains: settings.1, additionalVPNHosts: settings.2)
                cachedTargets.formUnion(addresses)
                PFController.shared.addIPsToTable(addresses)
            }
        }
    }

    /// Loads the closed gate using already known IPs; no DNS work may delay blocking.
    private func applyIPGate() {
        guard locked({ state.isGuardActive && !state.isPaused }) else {
            locked { state.ipGuard?.trafficBlocked = false }; return
        }
        guard !cachedTargets.isEmpty || !cachedGoogleFallback.isEmpty else { _ = applyGuard(); return }
        let block = locked { IPGuardPolicy.mustBlock(state.ipGuard?.status ?? .off) }
        let blockV6 = locked { config.ipGuardSettings.enabled && state.ipGuard?.report?.context.checkIPv6 != true }
        let guardedTargets = cachedTargets.union(cachedGoogleFallback)
        let targets = block ? guardedTargets.union(cachedDirectTargets) : guardedTargets
        do {
            try PFController.shared.loadAnchor(rules: PFController.shared.generateRules(targetIPs: targets,
                vpnEndpoints: cachedEndpoints, blockAllTargets: block, blockIPv6Targets: blockV6, ipCheckSourceIPs: cachedIPSources))
            if block, !locked({ state.ipGuard?.trafficBlocked == true }), !PFController.shared.killStates(to: targets, sparing: cachedEndpoints) {
                locked { state.lastError = "Не удалось завершить прежние соединения." }
            }
            locked {
                if state.ipGuard?.trafficBlocked != block { state.ipGuard?.eventSequence += 1 }
                state.ipGuard?.trafficBlocked = block
                state.ipGuard?.ipv6Blocked = block || blockV6
                state.pfRuleCount = PFController.shared.checkAnchorRules().count
            }
        } catch {
            locked { state.lastError = error.localizedDescription; state.leakProbePassed = nil }
        }
    }

    private func queueIPGate() {
        let queue = locked { () -> Bool in
            guard !ipGateQueued else { return false }; ipGateQueued = true; return true
        }
        guard queue else { return }
        pfQueue.async { [self] in
            applyIPGate()
            locked { ipGateQueued = false }
        }
    }

    private func pollIPGuard(force: Bool = false, allowDisabled: Bool = false) {
        let settings = locked { config.ipGuardSettings }
        let context = ExternalIPContext.current()
        let now = Date()
        let work = locked { () -> (reload: Bool, check: Bool, generation: Int) in
            let previous = state.ipGuard?.status ?? .off
            let next = IPGuardPolicy.status(settings: settings, report: state.ipGuard?.report, context: context, now: now)
            let contextChanged = ipContext != context
            ipContext = context
            state.ipGuard?.status = next
            let reload = previous != next || (IPGuardPolicy.mustBlock(next) && state.ipGuard?.trafficBlocked != true)
            let due = force || contextChanged || now.timeIntervalSince(ipLastAttempt) >= Double(settings.enabled ? settings.intervalSeconds : 60)
            guard due, !ipCheckInFlight else { return (reload, false, ipGeneration) }
            ipCheckInFlight = true; ipLastAttempt = now; state.ipGuard?.checking = true
            return (reload, true, ipGeneration)
        }
        if work.reload { queueIPGate() }
        guard work.check else { return }
        Task { [self] in
            // Prepare only exact diagnostic endpoints. Exceptions apply to root HTTPS,
            // never to protected user processes or a whole CDN range.
            let diagnostics = TargetDomains.resolve(hosts: ["4.ident.me", "6.ident.me", "checkip.amazonaws.com", "api.ipify.org", "api6.ipify.org", "icanhazip.com", "ifconfig.co"])
            pfQueue.sync {
                cachedIPSources.formUnion(diagnostics)
                if settings.enabled {
                    cachedDirectTargets.formUnion(TargetDomains.resolve(hosts: locked { config.directDomains }))
                    applyIPGate()
                }
            }
            let rules = settings.enabled ? settings.allowedIPs : "0.0.0.0/0 ::/0"
            let report = await ipChecker.check(rules: rules, context: context)
            let after = ExternalIPContext.current()
            locked {
                ipCheckInFlight = false; state.ipGuard?.checking = false
                guard work.generation == ipGeneration else { ipLastAttempt = .distantPast; return }
                ipContext = after
                state.ipGuard?.report = report
                state.ipGuard?.status = IPGuardPolicy.status(settings: config.ipGuardSettings, report: report, context: after)
                if after != context { ipLastAttempt = .distantPast }
            }
            queueIPGate()
        }
    }

    private func endPause() {
        locked {
            state.isPaused = false
            state.pauseRemainingSeconds = 0
            pauseDeadline = nil
        }
        pfQueue.async { [self] in
            guard locked({ state.isGuardActive }) else { return }
            log("Пауза окончена: \(applyGuard().message)")
        }
    }

    // MARK: IPC

    private func acceptLoop() {
        while true {
            let clientFD = accept(serverFD, nil, nil)
            guard clientFD >= 0 else {
                if errno != EINTR { Thread.sleep(forTimeInterval: 0.05) }
                continue
            }
            guard fcntl(clientFD, F_SETFD, FD_CLOEXEC) == 0 else { close(clientFD); continue }
            // One slow or silent client must not block the others.
            DispatchQueue.global(qos: .userInitiated).async { [self] in autoreleasepool { handleClient(clientFD) } }
        }
    }

    private static func consoleUserID() -> uid_t? {
        var info = stat()
        guard stat("/dev/console", &info) == 0 else { return nil }
        return info.st_uid
    }

    private func handleClient(_ fd: Int32) {
        locked { activeClients += 1 }
        defer {
            close(fd)
            locked { activeClients -= 1 }
        }
        SchleuseSocketConfig.setTimeouts(fd, seconds: 5)

        // A request may arrive in several pieces; read until it parses, the client closes its side
        // or the size limit is reached.
        var request = Data()
        var parsed: IPCCommand?
        var buffer = [UInt8](repeating: 0, count: 8192)
        while parsed == nil, request.count < 65536 {
            let bytesRead = read(fd, &buffer, buffer.count)
            guard bytesRead > 0 else { break }
            request.append(contentsOf: buffer[0..<bytesRead])
            parsed = try? JSONDecoder().decode(IPCCommand.self, from: request)
        }
        guard !request.isEmpty else { return }

        guard let cmd = parsed else {
            sendResponse(IPCResponse(success: false, message: "Некорректная команда"), to: fd)
            return
        }

        var uid: uid_t = 0
        var gid: gid_t = 0
        let known = getpeereid(fd, &uid, &gid) == 0
        // A shell or AI tool has the console user's UID too. Only the exact
        // root-pinned, hardened GUI (or root maintenance) may change protection.
        if !cmd.isReadOnly, !ManagementAuthorization.allows(socket: fd, consoleUID: Self.consoleUserID()) {
            sendResponse(IPCResponse(success: false, message: "Изменять защиту можно только из установленного Claude Schleuse или с правами администратора."), to: fd)
            return
        }
        if cmd.isReadOnly, !(known && (uid == 0 || uid == Self.consoleUserID())) {
            // Other local accounts can check liveness, not inspect this user's
            // processes, IP observations, gateway list and configuration.
            sendResponse(IPCResponse(success: known, message: known ? "OK" : "Недостаточно прав для этой команды"), to: fd)
            return
        }

        var peerPID: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peerPID, &len)

        if !cmd.isReadOnly { locked { lastActivity = Date() } }
        // With the guard off nothing is polled in the background, so a status request looks things up itself.
        if cmd.isReadOnly, !locked({ state.isGuardActive }) { refreshIdleSnapshot() }
        let response = cmd.isReadOnly ? processCommand(cmd, peerPID: peerPID > 1 ? peerPID : nil)
            : commandQueue.sync { processCommand(cmd, peerPID: peerPID > 1 ? peerPID : nil) }
        sendResponse(response, to: fd)
        if !cmd.isReadOnly { locked { lastActivity = Date() } }
    }

    private func snapshot() -> SchleuseState { locked { state } }

    private func refreshIdleSnapshot() {
        let route = NetworkGuard.shared.checkRoute()
        let procs = ProcessManager.shared.scanProtectedProcesses(categories: Set(locked { config.services }), includeBrowsers: locked { config.browserProtection.enabled })
        locked {
            state.currentInterface = route.interface
            state.isVPN = route.isVPN
            state.tunnelMode = route.tunnelMode
            state.protectedProcesses = procs
            state.frozenPIDs = ProcessManager.shared.frozenPIDs
        }
    }

    private func processCommand(_ cmd: IPCCommand, peerPID: pid_t?) -> IPCResponse {
        switch cmd {
        case .ping:
            return IPCResponse(success: true, message: "pong", state: snapshot())

        case .status:
            // Overview keeps reporting the public address even with both guards off.
            // The scheduler still limits background observation to once per minute.
            pollIPGuard()
            return IPCResponse(success: true, message: "OK", state: snapshot())

        case .configureBrowserProtection(let settings):
            guard settings.isValid, !settings.effectiveServices(native: locked { config.services }).isEmpty else { return IPCResponse(success: false, message: "Выберите ИИ-сервисы для браузеров.", state: snapshot()) }
            locked { config.browserProtection = settings; config.save(); state.browserProtection = settings }
            if locked({ state.isGuardActive && !state.isPaused }) {
                let result = pfQueue.sync { applyGuard() }
                return IPCResponse(success: result.ok, message: result.message, state: snapshot())
            }
            return IPCResponse(success: true, message: "Настройки браузеров сохранены", state: snapshot())

        case .configureGoogleFiltering(let mode):
            let previous = locked { config.googleFilteringMode }
            locked { config.googleFilteringMode = mode; config.save(); state.googleFilteringMode = mode; state.googleDNSFallback = false }
            if locked({ state.isGuardActive && !state.isPaused }) {
                let result = pfQueue.sync {
                    let result = applyGuard()
                    if previous == .resolvedAddresses, mode == .strict, result.ok,
                       !PFController.shared.killStates(to: cachedTargets.union(cachedGoogleFallback), sparing: cachedEndpoints) {
                        pendingStateKills.formUnion(cachedTargets.union(cachedGoogleFallback))
                        locked { state.lastError = "Не удалось закрыть прежние соединения Google."; state.leakProbePassed = false }
                        return (ok: false, message: "Не удалось закрыть прежние соединения Google.")
                    }
                    return result
                }
                return IPCResponse(success: result.ok, message: result.message, state: snapshot())
            }
            return IPCResponse(success: true, message: "Настройка Google сохранена", state: snapshot())

        case .testIPGate:
            let result = pfQueue.sync { PFController.shared.testIPGate(interface: NetworkGuard.shared.checkRoute().interface, sparing: cachedEndpoints) }
            return IPCResponse(success: result.ok, message: result.detail, state: snapshot())

        case .configureIPGuard(let settings):
            guard settings.isValid else { return IPCResponse(success: false, message: "Введите корректный IP или диапазон CIDR", state: snapshot()) }
            locked {
                let previous = state.ipGuard
                let samePin = config.ipGuardSettings.enabled == settings.enabled && config.ipGuardSettings.allowedIPs == settings.allowedIPs
                let report = samePin || !settings.enabled ? previous?.report : nil
                config.ipGuardSettings = settings; config.save(); ipGeneration += 1; ipLastAttempt = .distantPast
                state.ipGuard = IPGuardState(settings: settings,
                    status: IPGuardPolicy.status(settings: settings, report: report, context: ipContext), report: report,
                    trafficBlocked: previous?.trafficBlocked ?? false, eventSequence: previous?.eventSequence ?? 0)
            }
            pfQueue.sync { applyIPGate() }
            pollIPGuard(force: true, allowDisabled: false)
            return IPCResponse(success: true, message: "Настройки сверки IP сохранены", state: snapshot())

        case .checkExternalIP:
            pollIPGuard(force: true, allowDisabled: true)
            return IPCResponse(success: true, message: "Проверяем внешний IP…", state: snapshot())

        case .setBootProtection(let enabled):
            locked {
                config.enableAtBoot = enabled
                config.save()
                state.enableAtBoot = enabled
            }
            return IPCResponse(success: true,
                message: enabled ? "Защита будет включаться при загрузке macOS." : "Автоматическое включение при загрузке macOS выключено.", state: snapshot())

        case .enableGuard:
            let wasActive = locked {
                let active = state.isGuardActive && !state.isPaused
                config.guardEnabled = true
                config.save()
                setGuardMarker(true)
                state.isGuardActive = true
                state.isPaused = false
                state.pauseRemainingSeconds = 0
                pauseDeadline = nil
                return active
            }
            let result = pfQueue.sync { applyGuard(clearExistingConnections: !wasActive) }
            log(result.message)
            // The monitor has not ticked yet after a cold start; without this the reply says "unknown".
            refreshIdleSnapshot()
            return IPCResponse(success: result.ok, message: result.message, state: snapshot())

        case .disableIfIdle:
            refreshIdleSnapshot()
            guard locked({ state.protectedProcesses.isEmpty }) else {
                return IPCResponse(success: false, message: "Защищаемые приложения ещё работают. Защита сохранена.", state: snapshot())
            }
            return processCommand(.disableGuard, peerPID: peerPID)

        case .disableGuard:
            if let error = pfQueue.sync(execute: { teardownFirewall() }) {
                locked { state.lastError = error }
                return IPCResponse(success: false, message: "Не удалось снять правила: " + error, state: snapshot())
            }
            locked {
                config.guardEnabled = false
                config.save()
                setGuardMarker(false)
                state.isGuardActive = false
                state.isPaused = false
                state.isBreached = false
                state.pauseRemainingSeconds = 0
                state.lastError = nil
                pauseDeadline = nil
            }
            ProcessManager.shared.resumeProcesses()
            locked { state.frozenPIDs = [] }
            log("Защита выключена, правила сняты.")
            return IPCResponse(success: true, message: "Защита выключена", state: snapshot())

        case .pause, .unpause:
            return IPCResponse(success: false, message: "Временная пауза защиты отключена в этой сборке.", state: snapshot())

        case .freeze:
            let services = Set(locked { config.services })
            let pids = ProcessManager.shared.scanProtectedProcesses(categories: services, sparing: peerPID).map { $0.pid }
            let frozen = ProcessManager.shared.freezeProcesses(pids)
            locked { state.frozenPIDs = ProcessManager.shared.frozenPIDs }
            return IPCResponse(success: true, message: "Заморожено процессов: \(frozen.count)", state: snapshot())

        case .resume:
            let resumed = ProcessManager.shared.resumeProcesses()
            locked {
                state.frozenPIDs = []
                state.isBreached = false
            }
            return IPCResponse(success: true, message: "Разморожено процессов: \(resumed.count)", state: snapshot())

        case .configure(let services, let autoFreeze, let customVPNEndpoint, let polzaDirect):
            // The link is reduced to its host before anything is stored; a full link carries credentials.
            var parsedEndpoint: String?
            if let raw = customVPNEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines) {
                if raw.isEmpty {
                    parsedEndpoint = ""
                } else if let host = TargetDomains.parseEndpointHost(from: raw) {
                    guard !TargetDomains.isProtectedAIHost(host) else {
                        return IPCResponse(success: false, message: "\(host) — адрес ИИ-сервиса, его нельзя добавить в белый список", state: snapshot())
                    }
                    parsedEndpoint = host
                } else {
                    return IPCResponse(success: false, message: "Не удалось распознать адрес VPN-сервера в этой строке", state: snapshot())
                }
            }
            var needsReload = false
            locked {
                if let services {
                    let valid = TargetDomains.allServiceKeys.filter { services.contains($0) }
                    if valid != config.services { needsReload = true }
                    config.services = valid
                    state.enabledServices = valid
                }
                if let polzaDirect {
                    if polzaDirect != config.polzaDirect { needsReload = true }
                    config.polzaDirect = polzaDirect
                    config.directDomains.removeAll { $0 == "polza.ai" }
                    if polzaDirect { config.directDomains.append("polza.ai") }
                    state.polzaDirect = polzaDirect
                    state.directDomains = config.directDomains
                }
                if let autoFreeze {
                    config.autoFreeze = autoFreeze
                    state.autoFreeze = autoFreeze
                }
                if let newEndpoint = parsedEndpoint {
                    let value = newEndpoint.isEmpty ? nil : newEndpoint
                    if value != config.customVPNEndpoint {
                        needsReload = true
                        config.customVPNIPs = nil
                    }
                    config.customVPNEndpoint = value
                    state.customVPNEndpoint = value
                }
                config.save()
            }
            var message = "Настройки сохранены"
            var ok = true
            let procs = ProcessManager.shared.scanProtectedProcesses(categories: Set(locked { config.services }), includeBrowsers: locked { config.browserProtection.enabled })
            locked { state.protectedProcesses = procs }
            if needsReload && locked({ state.isGuardActive && !state.isPaused }) {
                let result = pfQueue.sync { applyGuard() }
                ok = result.ok
                message = result.message
                if ok, let host = parsedEndpoint {
                    let ips = locked { state.vpnEndpointIPs }
                    if host.isEmpty {
                        message = "Пользовательский VPN-сервер удалён. " + message
                    } else if ips.isEmpty {
                        message = "Сервер \(host) сохранён, но его адрес пока не резолвится. " + message
                    } else {
                        message = "Сервер \(host) в белом списке. " + message
                    }
                }
            } else if parsedEndpoint != nil {
                // Guard is off: still resolve now, so the UI can show what will be allow-listed.
                let ips = resolveCustomEndpoint().sorted()
                locked { state.vpnEndpointIPs = ips }
                if let host = parsedEndpoint, !host.isEmpty {
                    message = ips.isEmpty ? "Сервер \(host) сохранён, но его адрес пока не резолвится" : "Сервер \(host) сохранён: \(ips.joined(separator: ", "))"
                } else {
                    message = "Пользовательский VPN-сервер удалён"
                }
            }
            return IPCResponse(success: ok, message: message, state: snapshot())

        case .routing(let directDomains, let additionalVPNHosts):
            guard let direct = RoutingPreferences.normalize(directDomains),
                  let vpn = RoutingPreferences.normalize(additionalVPNHosts) else {
                return IPCResponse(success: false, message: "Введите домены без ссылок и IP-адресов: example.com. Максимум 100 адресов в списке.", state: snapshot())
            }
            if let error = RoutingPreferences.conflict(direct: direct, vpn: vpn) {
                return IPCResponse(success: false, message: error, state: snapshot())
            }
            locked {
                config.directDomains = direct
                config.additionalVPNHosts = vpn
                config.polzaDirect = direct.contains("polza.ai")
                config.save()
                state.directDomains = direct
                state.additionalVPNHosts = vpn
                state.polzaDirect = config.polzaDirect
            }
            if locked({ state.isGuardActive && !state.isPaused }) {
                let result = pfQueue.sync { applyGuard() }
                return IPCResponse(success: result.ok, message: result.ok ? "Адреса сохранены" : result.message, state: snapshot())
            }
            return IPCResponse(success: true, message: "Адреса сохранены", state: snapshot())

        case .resetStats:
            locked {
                config.preventedLeakCount = 0
                config.save()
                state.preventedLeakCount = 0
                state.lastBreachTime = nil
            }
            log("Счётчик обрывов VPN сброшен.")
            return IPCResponse(success: true, message: "Счётчик обрывов VPN сброшен", state: snapshot())

        case .selfTest:
            let result = runSelfTest()
            return IPCResponse(success: result.passed, message: result.detail, state: snapshot())
        }
    }

    private func runSelfTest() -> (passed: Bool, detail: String) {
        guard locked({ state.isGuardActive && !state.isPaused }) else {
            return (false, "Сначала включите защиту.")
        }
        pollIPGuard()
        let proof = pfQueue.sync { applyGuard() }
        guard proof.ok else { return (false, proof.message) }
        let route = NetworkGuard.shared.checkRoute()
        locked {
            state.currentInterface = route.interface
            state.isVPN = route.isVPN
            state.tunnelMode = route.tunnelMode
        }
        guard route.isVPN, route.tunnelMode == .tun else {
            return (false, "Правила загружены, но активный VPN/TUN не подтверждён. Claude не откроется.")
        }
        refreshIdleSnapshot()
        return (true, "Прямой IPv4-выход к защищённым адресам Claude заблокирован firewall. VPN/TUN подтверждён. Правила IPv6 загружены; живой тест IPv6 не выполнялся.")
    }

    private func sendResponse(_ response: IPCResponse, to fd: Int32) {
        guard let data = try? JSONEncoder().encode(response) else { return }
        _ = SchleuseSocketConfig.writeAll(fd, data)
    }
}

DaemonServer().start()
