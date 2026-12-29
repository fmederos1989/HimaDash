import Foundation
import Network
import CoreLocation
import UIKit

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
    @Published var mapZoomSpanLevel: Int = 1 // 0 close, 1 medium, 2 wide
    @Published var latestPreviewFrame: UIImage?

    // Diagnostics
    @Published var actualFPS: Double = 0
    @Published var packetsSent: Int = 0
    @Published var bytesPerSecond: Int = 0
    @Published var lastHandshakeStatus: String = "Sin iniciar"
    @Published var eventLog: [DashLogEntry] = []

    var onQuickReportRequested: (() -> Void)?
    var onZoomChanged: ((Int) -> Void)?
    var stateProvider: (() -> NavigationDisplayState)?
    var mapSnapshotProvider: (() -> UIImage?)?

    let tileMapRenderer = BackgroundTileMapRenderer()
    private let keepAliveAudio = BackgroundKeepAliveAudio()
    private let renderer = TripperDashRenderer()
    private let networkQueue = DispatchQueue(label: "com.himadash.tripper.udp", qos: .userInteractive)
    private let timerQueue = DispatchQueue(label: "com.himadash.tripper.timers", qos: .userInteractive)
    private var pathMonitor: NWPathMonitor?

    private var controlConn: NWConnection?
    private var videoConn: NWConnection?
    private var encoder: H264HardwareEncoder?
    private var packetizer = RTPH264Packetizer()

    private var frameTimer: DispatchSourceTimer?
    private var keepAliveTimer: DispatchSourceTimer?
    private var controlSequence: UInt16 = 0
    private var lastAlertSentID: UUID?
    private var isTickingFrame: Bool = false
    private var shouldReconnectWhenWiFiReturns: Bool = false
    private var lifecycleObservers: [NSObjectProtocol] = []

    // Throughput counters
    private var framesInWindow = 0
    private var bytesInWindow = 0
    private var lastWindowTime = Date()

    init() {
        startLifecycleObservers()
        startWiFiMonitor()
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
            let available = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isWiFiAvailable = available
                if available && (self.config.autoConnect || self.shouldReconnectWhenWiFiReturns) && self.connectionState == .disconnected {
                    self.connectAndProject()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.himadash.wifi.monitor"))
        pathMonitor = monitor
    }

    func startPreviewLoop() {
        frameTimer?.cancel()
        frameTimer = nil
        let intervalMs = Int(1000.0 / Double(max(1, min(15, config.targetFPS))))
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(max(66, intervalMs)), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.tickFrame()
            }
        }
        timer.resume()
        frameTimer = timer
    }

    func applyUpdatedConfig() {
        config.save()
        startPreviewLoop()
        if connectionState == .projecting {
            disconnect()
            connectAndProject()
        }
    }

    func connectAndProject() {
        disconnect(keepPreviewRunning: true)

        guard isWiFiAvailable else {
            connectionState = .searchingWiFi
            appendLog("WIFI", "Activá el Wi-Fi del iPhone y conectate a RE_xxxx (clave habitual: 12345678).", isError: true)
            return
        }

        guard let controlPort = NWEndpoint.Port(rawValue: config.controlPort),
              let videoPort = NWEndpoint.Port(rawValue: config.videoPort) else {
            connectionState = .error("Puertos inválidos")
            return
        }

        let host = NWEndpoint.Host(config.dashIP)
        connectionState = .handshaking
        appendLog("NET", "Abriendo UDP control \(config.dashIP):\(config.controlPort) y video :\(config.videoPort)")

        let cConn = NWConnection(host: host, port: controlPort, using: .udp)
        let vConn = NWConnection(host: host, port: videoPort, using: .udp)
        controlConn = cConn
        videoConn = vConn

        cConn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.appendLog("CTRL", "Socket de control listo.")
                    self.performHandshakeAndStartStreaming()
                case .failed(let err):
                    self.connectionState = .error(err.localizedDescription)
                    self.appendLog("CTRL", "Error socket: \(err.localizedDescription)", isError: true)
                default:
                    break
                }
            }
        }

        vConn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                if case .failed(let err) = state {
                    self?.appendLog("RTP", "Error video UDP: \(err.localizedDescription)", isError: true)
                }
            }
        }

        cConn.start(queue: networkQueue)
        vConn.start(queue: networkQueue)
        receiveControlLoop(connection: cConn)

        if config.keepScreenAwake {
            UIApplication.shared.isIdleTimerDisabled = true
        }
    }

    func disconnect(keepPreviewRunning: Bool = true) {
        if let conn = controlConn {
            let stopPkt = K1GProtocolCodec.buildProjectionStop(sequence: nextSeq())
            conn.send(content: stopPkt, completion: .contentProcessed { _ in })
            conn.cancel()
        }
        controlConn = nil
        videoConn?.cancel()
        videoConn = nil
        encoder?.stop()
        encoder = nil
        keepAliveTimer?.cancel()
        keepAliveTimer = nil
        keepAliveAudio.stop()
        isBackgroundKeepAliveActive = false
        connectionState = .disconnected
        actualFPS = 0
        bytesPerSecond = 0
        UIApplication.shared.isIdleTimerDisabled = false

        if !keepPreviewRunning {
            shouldReconnectWhenWiFiReturns = false
            frameTimer?.cancel()
            frameTimer = nil
        }
        appendLog("NET", "Desconectado del Tripper Dash.")
    }

    private func performHandshakeAndStartStreaming() {
        let sessionKey = K1GProtocolCodec.generateRandomSessionKey()
        let pem = config.skipRSAHandshake ? nil : config.rsaPublicKeyPEM
        let (handshakePkt, usedRSA) = K1GProtocolCodec.buildHandshakeInit(
            sequence: nextSeq(),
            sessionKey: sessionKey,
            rsaPublicKeyPEM: pem
        )
        sendControl(handshakePkt)
        lastHandshakeStatus = usedRSA ? "Handshake RSA enviado" : "Handshake directo (sin RSA)"
        appendLog("K1G", "\(lastHandshakeStatus) [\(K1GProtocolCodec.hexPreview(handshakePkt))]")

        let size = config.resolutionPreset.pixelSize
        let startPkt = K1GProtocolCodec.buildProjectionStart(
            sequence: nextSeq(),
            width: Int(size.width),
            height: Int(size.height),
            fps: config.targetFPS
        )
        sendControl(startPkt)

        // Start VideoToolbox hardware H.264 encoder
        packetizer = RTPH264Packetizer()
        let newEncoder = H264HardwareEncoder(
            width: Int(size.width),
            height: Int(size.height),
            fps: config.targetFPS,
            bitrateKbps: config.bitrateKbps
        ) { [weak self] nals, isKeyframe, sps, pps in
            Task { @MainActor [weak self] in
                guard let self else { return }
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
            shouldReconnectWhenWiFiReturns = true
            if config.keepAliveWhenLocked {
                keepAliveAudio.start()
                isBackgroundKeepAliveActive = keepAliveAudio.isRunning
            }
            appendLog("H264", "VideoToolbox activo (\(Int(size.width))×\(Int(size.height)) @ \(config.targetFPS)fps, \(config.bitrateKbps)kbps)")
            appendLog("BG", config.keepAliveWhenLocked ? "Modo pantalla bloqueada armado (audio silencioso + tiles CPU)." : "Modo pantalla bloqueada desactivado.")
        } else {
            connectionState = .error("VideoToolbox no pudo iniciar")
            appendLog("H264", "Falló inicio de VTCompressionSession.", isError: true)
            return
        }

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
        startPreviewLoop()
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

        let mapSnap: UIImage?
        if displayMode == .map3D {
            if isAppInBackground || UIApplication.shared.applicationState != .active {
                // Pure CPU tile map rendering — 100% safe when the iPhone screen is locked!
                let zoom = mapZoomSpanLevel == 0 ? 16 : (mapZoomSpanLevel == 2 ? 13 : 15)
                let coord = CLLocationCoordinate2D(latitude: state.latitude, longitude: state.longitude)
                mapSnap = tileMapRenderer.renderMapFrame(
                    size: config.resolutionPreset.pixelSize,
                    center: coord,
                    courseDegrees: state.courseDegrees,
                    zoom: zoom
                )
            } else {
                mapSnap = mapSnapshotProvider?()
            }
        } else {
            mapSnap = nil
        }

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

    private func sendKeepAliveAndMetadata() {
        guard connectionState == .projecting else { return }
        sendControl(K1GProtocolCodec.buildKeepAlive(sequence: nextSeq()))

        if let state = stateProvider?() {
            if state.isNavigating {
                let routePkt = K1GProtocolCodec.buildRouteCardUpdate(
                    sequence: nextSeq(),
                    maneuver: state.maneuver,
                    distanceMeters: state.distanceToNextTurnMeters,
                    remainingSeconds: state.remainingTimeSeconds,
                    streetName: state.currentInstruction,
                    speedLimitKmh: state.speedLimitKmh
                )
                sendControl(routePkt)
            }
            if let alert = state.activeRadarAlert, alert.cameraID != lastAlertSentID {
                lastAlertSentID = alert.cameraID
                sendControl(K1GProtocolCodec.buildRadarBanner(sequence: nextSeq(), alert: alert))
            } else if state.activeRadarAlert == nil {
                lastAlertSentID = nil
            }
        }
    }

    private func sendControl(_ data: Data) {
        controlConn?.send(content: data, completion: .contentProcessed { _ in })
    }

    private func sendRTPPackets(_ packets: [Data]) {
        guard let videoConn else { return }
        var totalBytes = 0
        for pkt in packets {
            totalBytes += pkt.count
            videoConn.send(content: pkt, completion: .contentProcessed { _ in })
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

    private func receiveControlLoop(connection: NWConnection) {
        connection.receiveMessage { [weak self] content, _, _, error in
            if let content, !content.isEmpty {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let joy = K1GProtocolCodec.parseJoystickEvent(from: content) {
                        self.handleJoystickEvent(joy, fromHardware: true)
                    } else if let pkt = K1GProtocolCodec.decodePacket(content), pkt.messageType == .handshakeAck {
                        self.lastHandshakeStatus = "ACK recibido del tablero"
                        self.appendLog("K1G", "ACK handshake confirmado.")
                    }
                }
            }
            if error == nil {
                Task { @MainActor [weak self] in
                    guard let self, self.controlConn === connection else { return }
                    self.receiveControlLoop(connection: connection)
                }
            }
        }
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
            displayMode = displayMode.previous
            appendLog(origin, "Izquierda → Modo \(displayMode.displayName)")
        case .right:
            displayMode = displayMode.next
            appendLog(origin, "Derecha → Modo \(displayMode.displayName)")
        case .up:
            mapZoomSpanLevel = max(0, mapZoomSpanLevel - 1)
            onZoomChanged?(mapZoomSpanLevel)
            appendLog(origin, "Arriba → Zoom acercar (nivel \(mapZoomSpanLevel))")
        case .down:
            mapZoomSpanLevel = min(2, mapZoomSpanLevel + 1)
            onZoomChanged?(mapZoomSpanLevel)
            appendLog(origin, "Abajo → Zoom alejar (nivel \(mapZoomSpanLevel))")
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

    private func nextSeq() -> UInt16 {
        controlSequence = controlSequence &+ 1
        return controlSequence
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
