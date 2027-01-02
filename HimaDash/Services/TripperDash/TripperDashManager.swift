import Foundation
import Combine
import Network
import NetworkExtension
import CoreLocation
import UIKit

/// Thread-safe per-session RX diagnostics used directly on the BSD socket receive thread.
private final class TripperSessionRXState: @unchecked Sendable {
    private let lock = NSLock()
    private var rxCount = 0
    private var loggedBoot = false
    private var loggedFirstIDR = false
    private var lastAnalogMode: Bool?

    var packetCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return rxCount
    }

    func recordPacket() -> Int {
        lock.lock()
        defer { lock.unlock() }
        rxCount += 1
        return rxCount
    }

    func markBootLogged() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !loggedBoot else { return false }
        loggedBoot = true
        return true
    }

    func markFirstIDRLogged() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !loggedFirstIDR else { return false }
        loggedFirstIDR = true
        return true
    }

    func updateAnalogMode(_ isAnalog: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard lastAnalogMode != isAnalog else { return false }
        lastAnalogMode = isAnalog
        return true
    }
}

@MainActor
final class TripperDashManager: ObservableObject {
    @Published var config: TripperDashConfig = TripperDashConfig.load() {
        didSet { config.save() }
    }
    @Published var connectionState: TripperConnectionState = .disconnected
    @Published var isWiFiAvailable: Bool = false
    @Published var isSimulatorPreviewActive: Bool = true
    @Published var isAppInBackground: Bool = false
    @Published var isBackgroundKeepAliveActive: Bool = false
    @Published var displayMode: DashDisplayMode = .map3D
    @Published var mapZoomSpanLevel: Int = 1 // 0 close, 1 medium, 2 wide, 3 extra-wide
    @Published var latestPreviewFrame: UIImage?

    // Diagnostics & dash state
    @Published var actualFPS: Double = 0
    @Published var packetsSent: Int = 0
    @Published var packetsReceived: Int = 0
    @Published var bytesPerSecond: Int = 0
    @Published var lastHandshakeStatus: String = "Sin iniciar"
    @Published var isDashInAnalogMode: Bool = false
    @Published var needsSSIDPrompt: Bool = false
    @Published var wifiLocalIP: String?
    @Published var detectedWiFiSSID: String?
    @Published var eventLog: [DashLogEntry] = []

    var onQuickReportRequested: (() -> Void)?
    var onCancelNavigationRequested: (() -> Void)?
    var onProjectionEnded: (() -> Void)?
    var onZoomChanged: ((Int) -> Void)?
    var onConfigUpdated: (() -> Void)?
    var stateProvider: (() -> NavigationDisplayState)?
    var mapSnapshotProvider: (() -> UIImage?)?
    var temperatureProvider: (() -> Int?)?

    let tileMapRenderer = BackgroundTileMapRenderer()
    private let keepAliveAudio = BackgroundKeepAliveAudio()
    private let renderer = TripperDashRenderer()
    private let timerQueue = DispatchQueue(label: "com.himadash.tripper.timers", qos: .userInteractive)
    private var pathMonitor: NWPathMonitor?
    private var pathMonitorSatisfied: Bool = false

    private var udpSocket: TripperUDPSocket?
    private var authState: K1GAuthState?
    private var rxState: TripperSessionRXState?
    private var encoder: H264HardwareEncoder?
    private var packetizer = RTPH264Packetizer()

    private var sessionTask: Task<Void, Never>?
    private var activeSessionID: UUID?
    private var activeSessionConfig: TripperDashConfig?
    private var projectionStarted: Bool = false

    private var frameTimer: DispatchSourceTimer?
    private var keepAliveTimer: DispatchSourceTimer?
    private var projHeartbeatTimer: DispatchSourceTimer?
    private var keepAliveTickCount: Int = 0
    private var isTickingFrame: Bool = false
    private var shouldReconnectWhenWiFiReturns: Bool = false
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var audioCancellable: AnyCancellable?

    // Throughput counters
    private var framesInWindow = 0
    private var bytesInWindow = 0
    private var lastWindowTime = Date()

    nonisolated static func matchesMotoNetwork(
        localIP: String?,
        dashIP: String,
        detectedSSID: String?,
        configuredSSID: String
    ) -> Bool {
        if let rawSSID = detectedSSID?.trimmingCharacters(in: .whitespacesAndNewlines), !rawSSID.isEmpty {
            let trimmedConfig = configuredSSID.trimmingCharacters(in: .whitespacesAndNewlines)
            if rawSSID.uppercased().hasPrefix("RE_") {
                return true
            }
            if !trimmedConfig.isEmpty && rawSSID.caseInsensitiveCompare(trimmedConfig) == .orderedSame {
                return true
            }
            return false
        }
        guard let localIP else { return false }
        let localPrefix = localIP.split(separator: ".").prefix(3)
        let dashPrefix = dashIP.split(separator: ".").prefix(3)
        return localPrefix.count == 3 && dashPrefix.count == 3 && localPrefix == dashPrefix
    }

    init() {
        audioCancellable = keepAliveAudio.$isRunning
            .receive(on: DispatchQueue.main)
            .sink { [weak self] running in
                self?.isBackgroundKeepAliveActive = running
            }
        startLifecycleObservers()
        startWiFiMonitor()
        refreshWiFiStatus()
        startPreviewLoop()
    }

    private func startLifecycleObservers() {
        let didBg = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAppInBackground = true
                if self.connectionState == .projecting {
                    self.appendLog("BG", "Pantalla bloqueada → usando motor CPU OSM sin cortar RTP.")
                    if self.config.keepAliveWhenLocked {
                        self.keepAliveAudio.start()
                        self.isBackgroundKeepAliveActive = self.keepAliveAudio.isRunning
                    }
                }
            }
        }
        let willFg = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAppInBackground = false
                self.refreshWiFiStatus()
                if self.connectionState == .projecting {
                    self.appendLog("FG", "Pantalla desbloqueada → volviendo a vista en vivo.")
                }
            }
        }
        lifecycleObservers = [didBg, willFg]
    }

    private func startWiFiMonitor() {
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pathMonitorSatisfied = satisfied
                self.refreshWiFiStatus()
                if self.isWiFiAvailable &&
                    (self.config.autoConnect || self.shouldReconnectWhenWiFiReturns) &&
                    self.connectionState == .disconnected {
                    let shouldReconnect = self.shouldReconnectWhenWiFiReturns
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        let ssid = await self.detectCurrentWiFiSSID()
                        guard self.connectionState == .disconnected else { return }
                        let matches = Self.matchesMotoNetwork(
                            localIP: self.wifiLocalIP,
                            dashIP: self.config.dashIP,
                            detectedSSID: ssid,
                            configuredSSID: self.config.dashSSID
                        )
                        if matches || shouldReconnect {
                            if self.config.autoConnect && matches {
                                self.appendLog("AUTO", "Wi-Fi de la moto detectado (\(ssid ?? self.wifiLocalIP ?? "192.168.1.x")) → conectando…")
                            }
                            self.connectAndProject()
                        }
                    }
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.himadash.wifi.monitor"))
        pathMonitor = monitor
    }

    @discardableResult
    func refreshWiFiStatus() -> Bool {
        let iface = TripperUDPSocket.detectWiFiInterface(preferredSubnetIP: config.dashIP)
        wifiLocalIP = iface?.localIP
        let available = pathMonitorSatisfied || iface != nil
        isWiFiAvailable = available
        return available
    }

    /// Best-effort Wi-Fi SSID lookup via `NEHotspotNetwork.fetchCurrent`.
    /// Note: without the paid Wi-Fi info entitlement iOS may return `nil`, so users can type `RE_xxxx` once.
    func detectCurrentWiFiSSID() async -> String? {
        let detected = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            NEHotspotNetwork.fetchCurrent { network in
                let ssid = network?.ssid.trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: (ssid?.isEmpty == false) ? ssid : nil)
            }
        }
        detectedWiFiSSID = detected
        if let detected, detected.hasPrefix("RE_") {
            config.dashSSID = detected
            needsSSIDPrompt = false
            appendLog("WIFI", "SSID detectado automáticamente: \(detected)")
        }
        return detected
    }

    func startPreviewLoop() {
        frameTimer?.cancel()
        frameTimer = nil
        let targetFPS = max(1, min(12, config.targetFPS))
        let intervalMs = Int(1000.0 / Double(targetFPS))
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(max(83, intervalMs)), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.tickFrame()
            }
        }
        timer.resume()
        frameTimer = timer
    }

    private func requiresReconnect(from old: TripperDashConfig?, to new: TripperDashConfig) -> Bool {
        guard let old else { return true }
        return old.dashSSID != new.dashSSID ||
            old.deviceHostname != new.deviceHostname ||
            old.dashIP != new.dashIP ||
            old.broadcastIP != new.broadcastIP ||
            old.controlTxPort != new.controlTxPort ||
            old.controlRxPort != new.controlRxPort ||
            old.videoPort != new.videoPort ||
            old.transportMode != new.transportMode ||
            old.targetFPS != new.targetFPS ||
            old.bitrateKbps != new.bitrateKbps ||
            old.resolutionPreset != new.resolutionPreset ||
            old.skipRSAHandshake != new.skipRSAHandshake ||
            old.hideNativeManeuverBubble != new.hideNativeManeuverBubble
    }

    func applyUpdatedConfig() {
        config.save()
        onConfigUpdated?()
        refreshWiFiStatus()
        startPreviewLoop()
        if connectionState == .projecting {
            if requiresReconnect(from: activeSessionConfig, to: config) {
                disconnect(keepPreviewRunning: true)
                connectAndProject()
            } else {
                if config.keepAliveWhenLocked {
                    keepAliveAudio.start()
                } else {
                    keepAliveAudio.stop()
                }
                isBackgroundKeepAliveActive = keepAliveAudio.isRunning
                activeSessionConfig = config
            }
        }
    }

    func connectAndProject() {
        disconnect(keepPreviewRunning: true)

        guard refreshWiFiStatus() else {
            connectionState = .searchingWiFi
            lastHandshakeStatus = "Sin Wi-Fi de la moto"
            appendLog("WIFI", "Activá el Wi-Fi del iPhone y conectate a RE_xxxx (clave habitual: 12345678).", isError: true)
            return
        }

        let sessionID = UUID()
        activeSessionID = sessionID
        connectionState = .handshaking
        lastHandshakeStatus = "Preparando conexión K1G…"
        packetsReceived = 0
        packetsSent = 0
        isDashInAnalogMode = false
        needsSSIDPrompt = false

        sessionTask = Task { [weak self] in
            await self?.runConnectionSession(sessionID: sessionID)
        }
    }

    private func runConnectionSession(sessionID: UUID) async {
        activeSessionConfig = config
        // 1) Try automatic SSID lookup; require SSID when RSA handshake is enabled.
        _ = await detectCurrentWiFiSSID()
        guard !Task.isCancelled, activeSessionID == sessionID else { return }

        let cleanSSID = config.dashSSID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !config.skipRSAHandshake && cleanSSID.isEmpty {
            needsSSIDPrompt = true
            lastHandshakeStatus = "Falta nombre Wi-Fi (RE_xxxx)"
            connectionState = .error("Ingresá el nombre Wi-Fi de la moto (RE_xxxx)")
            appendLog("AUTH", "La moto exige cifrar el SSID en el handshake RSA. Escribí tu red RE_xxxx (ej. RE_731W_240923) y reintentá.", isError: true)
            return
        }

        // 2) Open BSD UDP sockets (RX :2002 bound FIRST, TX :2000, RTP :5000).
        let socket = TripperUDPSocket()
        let auth = K1GAuthState(ssid: cleanSSID)
        let rxTracker = TripperSessionRXState()
        udpSocket = socket
        authState = auth
        rxState = rxTracker

        let wifiInfo: WiFiInterfaceInfo?
        do {
            wifiInfo = try socket.open(
                dashIP: config.dashIP.trimmingCharacters(in: .whitespacesAndNewlines),
                broadcastIP: config.broadcastIP.trimmingCharacters(in: .whitespacesAndNewlines),
                controlTxPort: config.controlTxPort,
                controlRxPort: config.controlRxPort,
                videoPort: config.videoPort,
                transportMode: config.transportMode,
                onReceive: { [weak self, weak socket] data, srcIP in
                    guard let socket else { return }
                    let count = rxTracker.recordPacket()
                    let tlvs = K1GProtocolCodec.parseIncomingTLVs(data)

                    var buttonEventsToDispatch: [DashJoystickEvent] = []
                    var logsToEmit: [(String, String, Bool)] = []
                    var statusUpdate: String?
                    var analogUpdate: Bool?

                    for tlv in tlvs {
                        switch (tlv.type, tlv.sub) {
                        case (0x07, _):
                            let action = auth.ingest(tlv)
                            switch action {
                            case .sendKey(let keyPkt):
                                socket.sendControl(keyPkt)
                                statusUpdate = "Clave RSA enviada (esperando 07 01 01)…"
                                logsToEmit.append(("AUTH", "Clave RSA-1024 enviada (\(keyPkt.count) B) para SSID '\(cleanSSID)'.", false))
                            case .confirmed:
                                statusUpdate = "Autenticado (07 01 01)"
                                logsToEmit.append(("AUTH", "Autenticación confirmada por la moto (07 01 01).", false))
                            case .rejected(let retry, let shouldRetry):
                                statusUpdate = "Rechazado (reintento \(retry))"
                                logsToEmit.append(("AUTH", "Moto rechazó la clave (07 01) intento #\(retry). Verificá SSID exacto.", true))
                                if shouldRetry {
                                    socket.sendControl(K1GProtocolCodec.authRequest())
                                }
                            case .none:
                                if tlv.sub == 0x00 {
                                    logsToEmit.append(("AUTH", "Recibido módulo RSA (\(tlv.value.count) B) desde \(srcIP).", false))
                                } else if tlv.sub == 0x03 {
                                    logsToEmit.append(("AUTH", "Recibido exponente RSA (\(tlv.value.count) B).", false))
                                }
                            }

                        case (0x09, 0x06):
                            if tlv.value.first == 0x55 {
                                // Mandatory immediate ACK to 09 06 55 or dash watchdog resets decoder.
                                socket.sendControl(K1GProtocolCodec.frameDecodedIdrAck())
                                if rxTracker.markFirstIDRLogged() {
                                    logsToEmit.append(("ACK", "Dash confirmó 09 06 55 → respondido 06 11 55.", false))
                                }
                            }

                        case (0x09, 0x04):
                            if tlv.value.first == 0x55 {
                                socket.sendControl(K1GProtocolCodec.frameDecodedPAck())
                            }

                        case (0x09, 0x00):
                            if let code = tlv.value.last {
                                socket.sendControl(K1GProtocolCodec.buttonAck(code: code))
                                if K1GProtocolCodec.isZoomButtonCode(code) {
                                    socket.sendControl(K1GProtocolCodec.zoomIcons())
                                }
                                if let event = K1GProtocolCodec.mapDashButtonByte(code) {
                                    buttonEventsToDispatch.append(event)
                                } else {
                                    logsToEmit.append(("JOY-RAW", String(format: "Botón 0x%02X", code), false))
                                }
                            }

                        case (0x09, 0x07):
                            if let modeByte = tlv.value.first {
                                let isAnalog = (modeByte == 0x55)
                                if rxTracker.updateAnalogMode(isAnalog) {
                                    analogUpdate = isAnalog
                                    logsToEmit.append((
                                        "TFT",
                                        isAnalog
                                            ? "Tablero en modo Analógico: presioná ARRIBA en el joystick para pasar a Digital."
                                            : "Tablero en modo Digital listo para video.",
                                        isAnalog
                                    ))
                                }
                            }

                        case (0x01, 0x01):
                            if rxTracker.markBootLogged() {
                                let counter = tlv.value.first.map { Int($0) } ?? -1
                                logsToEmit.append(("DASH", "Heartbeat de moto recibido desde \(srcIP) (cnt=\(counter)).", false))
                            }

                        default:
                            break
                        }
                    }

                    Task { @MainActor [weak self] in
                        guard let self, self.activeSessionID == sessionID else { return }
                        self.packetsReceived = count
                        if let statusUpdate {
                            self.lastHandshakeStatus = statusUpdate
                        }
                        if let analogUpdate {
                            self.isDashInAnalogMode = analogUpdate
                        }
                        for (tag, msg, isErr) in logsToEmit {
                            self.appendLog(tag, msg, isError: isErr)
                        }
                        for evt in buttonEventsToDispatch {
                            self.handleJoystickEvent(evt, fromHardware: true)
                        }
                    }
                },
                onLog: { [weak self] tag, msg, isErr in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeSessionID == sessionID else { return }
                        self.appendLog(tag, msg, isError: isErr)
                    }
                }
            )
        } catch {
            udpSocket = nil
            authState = nil
            rxState = nil
            connectionState = .error(error.localizedDescription)
            lastHandshakeStatus = "Error al abrir UDP"
            appendLog("UDP", error.localizedDescription, isError: true)
            return
        }

        if let info = wifiInfo {
            wifiLocalIP = info.localIP
            appendLog("NET", "Wi-Fi \(info.name) IP \(info.localIP) • RX :\(config.controlRxPort) → TX \(socket.currentControlTargetIP()):\(config.controlTxPort) • RTP \(config.dashIP):\(config.videoPort)")
        } else {
            appendLog("NET", "Aviso: interfaz Wi-Fi no identificada; intentando RX :\(config.controlRxPort) / TX \(socket.currentControlTargetIP()):\(config.controlTxPort)")
        }

        // 3) Send 9-packet initial burst (20 ms spacing).
        lastHandshakeStatus = "Enviando saludo K1G…"
        await sendInitialBurst(socket: socket)
        guard !Task.isCancelled, activeSessionID == sessionID else { return }

        // 4) Wait for dynamic RSA-1024 + AES-256 confirmation (`07 01 01`).
        if !config.skipRSAHandshake {
            let start = Date()
            var lastBurst = Date()
            let timeoutSeconds: TimeInterval = 20.0

            while !auth.isConfirmed {
                if Task.isCancelled || activeSessionID != sessionID { return }
                let elapsed = Date().timeIntervalSince(start)
                if elapsed >= timeoutSeconds {
                    let diag: String
                    if rxTracker.packetCount == 0 {
                        diag = "Sin respuesta de la moto (0 pkts RX) — revisá Wi-Fi RE_xxxx y permiso de Red Local"
                    } else if auth.retryCount > 0 {
                        diag = "La moto rechazó la clave RSA — verificá que '\(cleanSSID)' sea el SSID exacto"
                    } else if auth.keySeen {
                        diag = "Clave RSA enviada sin confirmación 07 01 01 — verificá modo Digital en el TFT"
                    } else {
                        diag = "La moto respondió (\(rxTracker.packetCount) pkts) pero no envió su clave RSA — esperá unos segundos y reintentá"
                    }
                    lastHandshakeStatus = "Timeout autenticación"
                    appendLog("AUTH", diag, isError: true)
                    disconnect(keepPreviewRunning: true, preserveError: diag)
                    return
                }

                if Date().timeIntervalSince(lastBurst) >= 2.5 && !auth.keySeen {
                    if rxTracker.packetCount == 0 && config.transportMode == .auto {
                        let nextTarget = socket.toggleAutoTransportTarget()
                        appendLog("UDP", "Reintentando saludo K1G hacia \(nextTarget):\(config.controlTxPort)…")
                    } else {
                        appendLog("AUTH", "Reenviando saludo K1G (sin clave RSA aún)…")
                    }
                    await sendInitialBurst(socket: socket)
                    lastBurst = Date()
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        } else {
            lastHandshakeStatus = "Handshake RSA omitido (modo pruebas)"
            appendLog("AUTH", "Aviso: RSA omitido; la moto puede ignorar comandos de proyección.", isError: true)
        }

        guard !Task.isCancelled, activeSessionID == sessionID else { return }

        // 5) Exact Navigation-Mode entry sequence.
        lastHandshakeStatus = "Abriendo modo navegación…"
        appendLog("NAV", "Iniciando secuencia K1G (route cards → projectionFrame → navStart)…")

        let routeTitle = activeRouteTitle()
        let navState = stateProvider?() ?? NavigationDisplayState()
        let entryCardOff = K1GProtocolCodec.buildRouteCard(
            title: routeTitle,
            projectionOn: false,
            maneuverCode: K1GProtocolCodec.maneuverArrivalPin,
            nextManeuverCode: K1GProtocolCodec.nextManeuverNone,
            distanceToTurnMeters: navState.distanceToNextTurnMeters,
            totalDistanceMeters: navState.remainingDistanceMeters,
            remainingSeconds: navState.remainingTimeSeconds
        )
        let entryOnManeuver: UInt8 = config.hideNativeManeuverBubble
            ? K1GProtocolCodec.maneuverNone
            : (navState.isNavigating ? navState.maneuver.k1gCode : K1GProtocolCodec.maneuverArrivalPin)
        let entryCardOn = K1GProtocolCodec.buildRouteCard(
            title: routeTitle,
            projectionOn: true,
            maneuverCode: entryOnManeuver,
            nextManeuverCode: K1GProtocolCodec.nextManeuverNone,
            distanceToTurnMeters: navState.distanceToNextTurnMeters,
            totalDistanceMeters: navState.remainingDistanceMeters,
            remainingSeconds: navState.remainingTimeSeconds
        )

        socket.sendControl(K1GProtocolCodec.navContext())
        try? await Task.sleep(nanoseconds: 40_000_000)
        guard !Task.isCancelled, activeSessionID == sessionID else { return }

        socket.sendControl(K1GProtocolCodec.emptyLists())
        try? await Task.sleep(nanoseconds: 40_000_000)
        guard !Task.isCancelled, activeSessionID == sessionID else { return }

        for _ in 0..<4 {
            socket.sendControl(entryCardOff)
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, activeSessionID == sessionID else { return }
        }

        socket.sendControl(K1GProtocolCodec.projectionFrame())
        try? await Task.sleep(nanoseconds: 60_000_000)
        guard !Task.isCancelled, activeSessionID == sessionID else { return }

        socket.sendControl(K1GProtocolCodec.navPlaceholder())
        try? await Task.sleep(nanoseconds: 10_000_000)
        guard !Task.isCancelled, activeSessionID == sessionID else { return }

        socket.sendControl(K1GProtocolCodec.navStart())
        try? await Task.sleep(nanoseconds: 40_000_000)
        guard !Task.isCancelled, activeSessionID == sessionID else { return }

        socket.sendControl(entryCardOn)
        socket.sendControl(K1GProtocolCodec.projectionOn())
        socket.sendControl(K1GProtocolCodec.zoomIcons())
        projectionStarted = true

        // Give the dash decoder ~450 ms to allocate its UDP/5000 surface before the first IDR arrives.
        try? await Task.sleep(nanoseconds: 450_000_000)
        guard !Task.isCancelled, activeSessionID == sessionID else { return }

        // 6) Start VideoToolbox H.264 Baseline 4.1 encoder + RTP packetizer.
        let size = config.resolutionPreset.pixelSize
        packetizer = RTPH264Packetizer(maxPayloadSize: 1380)
        let targetFPS = max(1, min(12, config.targetFPS))

        let newEncoder = H264HardwareEncoder(
            width: Int(size.width),
            height: Int(size.height),
            fps: targetFPS,
            bitrateKbps: config.bitrateKbps
        ) { [weak self] nals, isKeyframe, sps, pps in
            Task { @MainActor [weak self] in
                guard let self, self.activeSessionID == sessionID else { return }
                let increment = UInt32(90_000 / max(1, self.config.targetFPS))
                let rtpPackets = self.packetizer.packetize(
                    nalUnits: nals,
                    isKeyframe: isKeyframe,
                    sps: sps,
                    pps: pps,
                    timestampIncrement90kHz: increment
                )
                self.sendRTPPackets(rtpPackets)
            }
        }

        if newEncoder.start() {
            encoder = newEncoder
            connectionState = .projecting
            lastHandshakeStatus = config.skipRSAHandshake ? "Proyectando (sin RSA)" : "Autenticado • TFT activo"
            shouldReconnectWhenWiFiReturns = true
            lastWindowTime = Date()
            framesInWindow = 0
            bytesInWindow = 0
            keepAliveTickCount = 0

            if config.keepAliveWhenLocked {
                keepAliveAudio.start()
                isBackgroundKeepAliveActive = keepAliveAudio.isRunning
            }
            appendLog("H264", "VideoToolbox Baseline 4.1 activo (\(Int(size.width))×\(Int(size.height)) @ \(targetFPS)fps, \(config.bitrateKbps)kbps)")
            appendLog("BG", config.keepAliveWhenLocked ? "Modo pantalla bloqueada armado (audio silencioso + tiles CPU)." : "Modo pantalla bloqueada desactivado.")
        } else {
            let err = "VideoToolbox no pudo iniciar"
            appendLog("H264", "Falló inicio de VTCompressionSession.", isError: true)
            disconnect(keepPreviewRunning: true, preserveError: err)
            return
        }

        // Send initial active-nav metadata immediately, then start 1 Hz keep-alive & projection-frame heartbeat.
        sendKeepAliveAndMetadata()
        startKeepAliveTimers(targetFPS: targetFPS)
        startPreviewLoop()
    }

    private func sendInitialBurst(socket: TripperUDPSocket) async {
        let bat = currentBatterySnapshot()
        let burst = K1GProtocolCodec.initialBurst(
            hostname: config.deviceHostname,
            batteryPercent: bat.percent,
            isCharging: bat.isCharging,
            gpsOn: true
        )
        for pkt in burst {
            if Task.isCancelled { return }
            socket.sendControl(pkt)
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func startKeepAliveTimers(targetFPS: Int) {
        keepAliveTimer?.cancel()
        let ka = DispatchSource.makeTimerSource(queue: timerQueue)
        ka.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(50))
        ka.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.sendKeepAliveAndMetadata()
            }
        }
        ka.resume()
        keepAliveTimer = ka

        projHeartbeatTimer?.cancel()
        let hbHz = max(1, min(4, targetFPS))
        let hbMs = Int(1000.0 / Double(hbHz))
        let ph = DispatchSource.makeTimerSource(queue: timerQueue)
        ph.schedule(deadline: .now() + .milliseconds(hbMs), repeating: .milliseconds(hbMs), leeway: .milliseconds(25))
        ph.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.connectionState == .projecting else { return }
                self.udpSocket?.sendControl(K1GProtocolCodec.projectionFrame())
            }
        }
        ph.resume()
        projHeartbeatTimer = ph
    }

    func disconnect(keepPreviewRunning: Bool = true, preserveError: String? = nil) {
        let wasProjecting = projectionStarted
        projectionStarted = false
        activeSessionID = nil
        sessionTask?.cancel()
        sessionTask = nil

        keepAliveTimer?.cancel()
        keepAliveTimer = nil
        projHeartbeatTimer?.cancel()
        projHeartbeatTimer = nil

        encoder?.stop()
        encoder = nil

        if let socket = udpSocket {
            udpSocket = nil
            if wasProjecting {
                socket.close(sendingExitPackets: K1GProtocolCodec.exitSequence())
            } else {
                socket.close()
            }
        }
        authState = nil
        rxState = nil

        keepAliveAudio.stop()
        isBackgroundKeepAliveActive = false
        actualFPS = 0
        bytesPerSecond = 0

        if let preserveError {
            connectionState = .error(preserveError)
        } else {
            connectionState = .disconnected
            appendLog("NET", "Desconectado del Tripper Dash.")
        }

        if wasProjecting && config.autoSaveParkingOnDisconnect {
            onProjectionEnded?()
        }

        if !keepPreviewRunning {
            shouldReconnectWhenWiFiReturns = false
            frameTimer?.cancel()
            frameTimer = nil
        }
    }

    func setDashMapStyle(_ style: DashMapStyle) {
        guard config.dashMapStyle != style else { return }
        config.dashMapStyle = style
        config.save()
        onConfigUpdated?()
        tickFrame()
    }

    private func tickFrame() {
        guard !isTickingFrame else { return }
        let shouldEncode = (connectionState == .projecting && encoder != nil)
        guard shouldEncode || isSimulatorPreviewActive else { return }

        isTickingFrame = true
        defer { isTickingFrame = false }

        var state = stateProvider?() ?? NavigationDisplayState()
        state.displayMode = displayMode
        state.mapZoomSpanLevel = mapZoomSpanLevel
        state.suppressLocalTurnCard = !config.hideNativeManeuverBubble
        state.dashMapStyle = config.dashMapStyle

        let mapSnap: UIImage?
        let usingLiveSnapshot: Bool
        if displayMode == .map3D {
            let isForegroundActive = !isAppInBackground && UIApplication.shared.applicationState == .active
            if config.dashMapStyle == .appleMaps3D, isForegroundActive, let live = mapSnapshotProvider?() {
                mapSnap = live
                usingLiveSnapshot = true
            } else {
                mapSnap = renderCPUTileMap(state: state, perspective3D: config.dashMapStyle != .classic2D)
                usingLiveSnapshot = false
            }
        } else {
            mapSnap = nil
            usingLiveSnapshot = false
        }
        state.mapSnapshotIncludesRider = usingLiveSnapshot

        let (img, pixelBuffer) = renderer.renderFrame(
            size: config.resolutionPreset.pixelSize,
            state: state,
            mapSnapshot: mapSnap
        )
        latestPreviewFrame = img

        if shouldEncode, let pixelBuffer {
            encoder?.encode(pixelBuffer: pixelBuffer)
        }
    }

    private func renderCPUTileMap(state: NavigationDisplayState, perspective3D: Bool) -> UIImage {
        let zoom: Int
        switch mapZoomSpanLevel {
        case 0: zoom = 16
        case 2: zoom = 14
        case 3: zoom = 13
        default: zoom = 15
        }
        let coord = CLLocationCoordinate2D(latitude: state.latitude, longitude: state.longitude)
        return tileMapRenderer.renderMapFrame(
            size: config.resolutionPreset.pixelSize,
            center: coord,
            courseDegrees: state.courseDegrees,
            zoom: zoom,
            perspective3D: perspective3D,
            isDaySunMode: state.isDaySunMode,
            speedKmh: state.speedKmh,
            isOverspeeding: state.isOverspeeding,
            animationPhase: Date().timeIntervalSince1970
        )
    }

    private func sendKeepAliveAndMetadata() {
        guard connectionState == .projecting, let socket = udpSocket else { return }
        let state = stateProvider?() ?? NavigationDisplayState()
        let bat = currentBatterySnapshot()
        let tempC = temperatureProvider?()

        // 1 Hz status heartbeat (0049)
        socket.sendControl(
            K1GProtocolCodec.buildStatusHeartbeat(
                temperatureC: tempC,
                batteryPercent: bat.percent,
                isCharging: bat.isCharging,
                gpsOn: true,
                headingDegrees: state.courseDegrees
            )
        )

        // 1 Hz route-card keep-alive (0x007E, projectionOn=true) prevents ~15-20s dash watchdog timeout.
        let dashManeuverCode: UInt8 = config.hideNativeManeuverBubble
            ? K1GProtocolCodec.maneuverNone
            : (state.isNavigating ? state.maneuver.k1gCode : K1GProtocolCodec.maneuverArrivalPin)
        socket.sendControl(
            K1GProtocolCodec.buildRouteCard(
                title: activeRouteTitle(from: state),
                projectionOn: true,
                maneuverCode: dashManeuverCode,
                nextManeuverCode: K1GProtocolCodec.nextManeuverNone,
                distanceToTurnMeters: state.isNavigating ? state.distanceToNextTurnMeters : 0,
                totalDistanceMeters: state.isNavigating ? state.remainingDistanceMeters : 0,
                remainingSeconds: state.isNavigating ? state.remainingTimeSeconds : 0
            )
        )

        // 1 Hz active-nav instruction bubble TLV
        socket.sendControl(
            K1GProtocolCodec.buildActiveNavPacket(
                maneuverCode: dashManeuverCode,
                nextManeuverCode: K1GProtocolCodec.nextManeuverNone,
                distanceToTurnMeters: state.isNavigating ? state.distanceToNextTurnMeters : 0,
                totalDistanceMeters: state.isNavigating ? state.remainingDistanceMeters : 0,
                roadName: config.hideNativeManeuverBubble ? "" : (state.isNavigating ? state.currentStreetName : ""),
                projectionOn: true
            )
        )

        // Keep dash clock synced every 30 s
        keepAliveTickCount += 1
        if keepAliveTickCount % 30 == 0 {
            socket.sendControl(K1GProtocolCodec.timeSync())
        }
    }

    private func sendRTPPackets(_ packets: [Data]) {
        guard let socket = udpSocket, !packets.isEmpty else { return }
        socket.sendRTPPackets(packets)

        var totalBytes = 0
        for pkt in packets {
            totalBytes += pkt.count
        }
        packetsSent += packets.count
        framesInWindow += 1
        bytesInWindow += totalBytes

        let elapsed = Date().timeIntervalSince(lastWindowTime)
        if elapsed >= 1.0 {
            actualFPS = Double(framesInWindow) / elapsed
            bytesPerSecond = Int(Double(bytesInWindow) / elapsed)
            framesInWindow = 0
            bytesInWindow = 0
            lastWindowTime = Date()
        }
    }

    private func activeRouteTitle(from suppliedState: NavigationDisplayState? = nil) -> String {
        let state = suppliedState ?? stateProvider?() ?? NavigationDisplayState()
        let dest = state.destinationName.trimmingCharacters(in: .whitespacesAndNewlines)
        if state.isNavigating && !dest.isEmpty {
            return dest
        }
        return "HimaDash"
    }

    private func currentBatterySnapshot() -> (percent: Int, isCharging: Bool) {
        let device = UIDevice.current
        let level = device.batteryLevel
        let percent = level >= 0 ? Int((level * 100.0).rounded()) : 80
        let charging = device.batteryState == .charging || device.batteryState == .full
        return (percent, charging)
    }

    // MARK: - Handlebar Joystick Events (Physical UDP or Virtual Simulator)

    func handleJoystickEvent(_ event: DashJoystickEvent, fromHardware: Bool = false) {
        if !fromHardware {
            let gen = UIImpactFeedbackGenerator(style: .medium)
            gen.impactOccurred()
        }
        let origin = fromHardware ? "JOY-MOTO" : "JOY-SIM"
        switch event {
        case .left:
            mapZoomSpanLevel = min(3, mapZoomSpanLevel + 1)
            onZoomChanged?(mapZoomSpanLevel)
            appendLog(origin, "Izquierda → Zoom alejar (nivel \(mapZoomSpanLevel))")
        case .right:
            mapZoomSpanLevel = max(0, mapZoomSpanLevel - 1)
            onZoomChanged?(mapZoomSpanLevel)
            appendLog(origin, "Derecha → Zoom acercar (nivel \(mapZoomSpanLevel))")
        case .down:
            displayMode = displayMode.next
            appendLog(origin, "Abajo → Modo \(displayMode.displayName)")
        case .up:
            appendLog(origin, "Arriba → Cancelar recorrido")
            onCancelNavigationRequested?()
        case .click:
            appendLog(origin, "Click → Reportar radar / marcador")
            onQuickReportRequested?()
        case .longRight:
            if connectionState == .projecting {
                disconnect()
            } else {
                connectAndProject()
            }
        }
        tickFrame()
    }

    func appendLog(_ tag: String, _ message: String, isError: Bool = false) {
        let entry = DashLogEntry(timestamp: Date(), tag: tag, message: message, isError: isError)
        eventLog.insert(entry, at: 0)
        if eventLog.count > 40 {
            eventLog.removeLast(eventLog.count - 40)
        }
    }

    func clearLog() {
        eventLog.removeAll()
    }
}
