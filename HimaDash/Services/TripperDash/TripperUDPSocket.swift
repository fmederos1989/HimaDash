import Foundation
import Darwin

struct WiFiInterfaceInfo: Sendable {
    let name: String
    let index: UInt32
    let localIP: String
    let broadcastIP: String
}

enum TripperSocketError: LocalizedError {
    case socketCreationFailed(String, Int32)
    case bindFailed(UInt16, Int32)
    case invalidAddress(String)

    var errorDescription: String? {
        switch self {
        case .socketCreationFailed(let label, let err):
            return "No se pudo crear socket \(label) (errno \(err): \(String(cString: strerror(err))))"
        case .bindFailed(let port, let err):
            return "No se pudo abrir UDP :\(port) (errno \(err): \(String(cString: strerror(err))))"
        case .invalidAddress(let ip):
            return "Dirección IP inválida: \(ip)"
        }
    }
}

/// Low-level BSD UDP transport for the Royal Enfield Tripper Dash on iOS.
///
/// Matches the real wire topology:
/// - RX socket bound FIRST on `0.0.0.0:2002` (catches early RSA pubkey replies & avoids ICMP unreachables)
/// - TX socket bound on `0.0.0.0:2000`, `SO_BROADCAST`, bound to Wi-Fi interface via `IP_BOUND_IF`
/// - RTP socket bound to Wi-Fi interface via `IP_BOUND_IF`, sends H.264/RTP to `192.168.1.1:5000`
///
/// On sideloaded iOS builds without the multicast entitlement, sending to `192.168.1.255` can fail
/// with `EHOSTUNREACH`/`EPERM`/`EACCES`. In `.auto` mode, `TripperUDPSocket` automatically falls back
/// to unicast `dashIP:2000`.
final class TripperUDPSocket: @unchecked Sendable {
    private let stateLock = NSLock()
    private let sendQueue = DispatchQueue(label: "com.himadash.tripper.tx", qos: .userInteractive)
    private let rxQueue = DispatchQueue(label: "com.himadash.tripper.rx", qos: .userInteractive)

    private var rxFD: Int32 = -1
    private var txFD: Int32 = -1
    private var rtpFD: Int32 = -1
    private var closed = false

    private var rollingSeq: UInt8 = 0
    private var lastSendTime: CFAbsoluteTime = 0
    private var useUnicastFallback = false
    private var loggedUnicastFallback = false

    private var dashIP: String = "192.168.1.1"
    private var effectiveBroadcastIP: String = "192.168.1.255"
    private var controlTxPort: UInt16 = 2000
    private var videoPort: UInt16 = 5000
    private var transportMode: DashControlTransportMode = .auto
    private var onLog: (@Sendable (String, String, Bool) -> Void)?

    private var dashCtrlAddr = sockaddr_in()
    private var bcastCtrlAddr = sockaddr_in()
    private var videoAddr = sockaddr_in()

    /// Detects the active IPv4 Wi-Fi interface, preferring any interface in the same /24 subnet as `preferredSubnetIP`.
    static func detectWiFiInterface(preferredSubnetIP: String = "192.168.1.1") -> WiFiInterfaceInfo? {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return nil }
        defer { freeifaddrs(ifaddrPtr) }

        let targetPrefix = preferredSubnetIP.split(separator: ".").prefix(3).joined(separator: ".")
        var best: (score: Int, info: WiFiInterfaceInfo)?

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor?.pointee {
            cursor = ifa.ifa_next
            guard let addrPtr = ifa.ifa_addr, addrPtr.pointee.sa_family == sa_family_t(AF_INET) else {
                continue
            }
            let flags = Int32(ifa.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_RUNNING) != 0, (flags & IFF_LOOPBACK) == 0 else {
                continue
            }

            let name = String(cString: ifa.ifa_name)
            var sin = sockaddr_in()
            memcpy(&sin, addrPtr, MemoryLayout<sockaddr_in>.size)
            let localIP = ipString(from: sin.sin_addr)
            let localPrefix = localIP.split(separator: ".").prefix(3).joined(separator: ".")

            let isExactSubnet = !targetPrefix.isEmpty && localPrefix == targetPrefix
            let isEn0 = (name == "en0")
            let isEn = name.hasPrefix("en")

            guard isExactSubnet || isEn0 || isEn else { continue }

            var broadcastIP = localPrefix.isEmpty ? "192.168.1.255" : "\(localPrefix).255"
            if let maskPtr = ifa.ifa_netmask, maskPtr.pointee.sa_family == sa_family_t(AF_INET) {
                var maskSin = sockaddr_in()
                memcpy(&maskSin, maskPtr, MemoryLayout<sockaddr_in>.size)
                var bcast = in_addr()
                bcast.s_addr = sin.sin_addr.s_addr | ~maskSin.sin_addr.s_addr
                broadcastIP = ipString(from: bcast)
            }

            let ifIndex = if_nametoindex(ifa.ifa_name)
            let score = (isExactSubnet ? 100 : 0) + (isEn0 ? 20 : (isEn ? 10 : 0))
            let info = WiFiInterfaceInfo(
                name: name,
                index: ifIndex,
                localIP: localIP,
                broadcastIP: broadcastIP
            )
            if best == nil || score > best!.score {
                best = (score, info)
            }
        }
        return best?.info
    }

    func open(
        dashIP: String,
        broadcastIP: String,
        controlTxPort: UInt16,
        controlRxPort: UInt16,
        videoPort: UInt16,
        transportMode: DashControlTransportMode,
        onReceive: @escaping @Sendable (Data, String) -> Void,
        onLog: @escaping @Sendable (String, String, Bool) -> Void
    ) throws -> WiFiInterfaceInfo? {
        close()

        let wifiInfo = Self.detectWiFiInterface(preferredSubnetIP: dashIP)
        let resolvedBroadcast: String
        if let info = wifiInfo,
           broadcastIP == "192.168.1.255",
           info.broadcastIP != "192.168.1.255",
           info.localIP.split(separator: ".").prefix(3) == dashIP.split(separator: ".").prefix(3) {
            resolvedBroadcast = info.broadcastIP
        } else {
            resolvedBroadcast = broadcastIP
        }

        let dashCtrl = try Self.makeSockAddr(ip: dashIP, port: controlTxPort)
        let bcastCtrl = try Self.makeSockAddr(ip: resolvedBroadcast, port: controlTxPort)
        let vidAddr = try Self.makeSockAddr(ip: dashIP, port: videoPort)

        // 1) Open & bind RX :2002 FIRST so early pubkey replies aren't dropped or ICMP-rejected.
        let rx = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard rx >= 0 else {
            throw TripperSocketError.socketCreationFailed("RX", errno)
        }
        Self.setIntOption(rx, level: SOL_SOCKET, name: SO_REUSEADDR, value: 1)
        Self.setIntOption(rx, level: SOL_SOCKET, name: SO_REUSEPORT, value: 1)
        Self.setIntOption(rx, level: SOL_SOCKET, name: SO_NOSIGPIPE, value: 1)
        var rcvTimeout = timeval(tv_sec: 0, tv_usec: 500_000)
        withUnsafePointer(to: &rcvTimeout) { ptr in
            _ = Darwin.setsockopt(rx, SOL_SOCKET, SO_RCVTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }
        if let info = wifiInfo, info.index > 0 {
            var idx = info.index
            _ = Darwin.setsockopt(rx, IPPROTO_IP, IP_BOUND_IF, &idx, socklen_t(MemoryLayout<UInt32>.size))
        }

        var rxBindAddr = Self.makeAnySockAddr(port: controlRxPort)
        let rxBindResult = withUnsafePointer(to: &rxBindAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(rx, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rxBindResult == 0 else {
            let err = errno
            Darwin.close(rx)
            throw TripperSocketError.bindFailed(controlRxPort, err)
        }

        // 2) Open TX :2000 (SO_BROADCAST + bound to Wi-Fi interface)
        let tx = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard tx >= 0 else {
            let err = errno
            Darwin.close(rx)
            throw TripperSocketError.socketCreationFailed("TX", err)
        }
        Self.setIntOption(tx, level: SOL_SOCKET, name: SO_REUSEADDR, value: 1)
        Self.setIntOption(tx, level: SOL_SOCKET, name: SO_REUSEPORT, value: 1)
        Self.setIntOption(tx, level: SOL_SOCKET, name: SO_BROADCAST, value: 1)
        Self.setIntOption(tx, level: SOL_SOCKET, name: SO_NOSIGPIPE, value: 1)
        Self.setIntOption(tx, level: IPPROTO_IP, name: IP_TOS, value: 48 << 2) // CS6 voice queue priority
        if let info = wifiInfo, info.index > 0 {
            var idx = info.index
            _ = Darwin.setsockopt(tx, IPPROTO_IP, IP_BOUND_IF, &idx, socklen_t(MemoryLayout<UInt32>.size))
        }

        var txBindAddr = Self.makeAnySockAddr(port: controlTxPort)
        let txBindResult = withUnsafePointer(to: &txBindAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(tx, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if txBindResult != 0 {
            let err = errno
            onLog("UDP", "Aviso: puerto TX :\(controlTxPort) ocupado (errno \(err)); usando puerto efímero.", false)
        }

        // 3) Open RTP UDP socket -> dashIP:videoPort
        let rtp = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard rtp >= 0 else {
            let err = errno
            Darwin.close(rx)
            Darwin.close(tx)
            throw TripperSocketError.socketCreationFailed("RTP", err)
        }
        Self.setIntOption(rtp, level: SOL_SOCKET, name: SO_SNDBUF, value: 524_288)
        Self.setIntOption(rtp, level: SOL_SOCKET, name: SO_NOSIGPIPE, value: 1)
        Self.setIntOption(rtp, level: IPPROTO_IP, name: IP_TOS, value: 34 << 2) // AF41 video queue priority
        if let info = wifiInfo, info.index > 0 {
            var idx = info.index
            _ = Darwin.setsockopt(rtp, IPPROTO_IP, IP_BOUND_IF, &idx, socklen_t(MemoryLayout<UInt32>.size))
        }

        stateLock.lock()
        self.rxFD = rx
        self.txFD = tx
        self.rtpFD = rtp
        self.closed = false
        self.rollingSeq = 0
        self.lastSendTime = 0
        self.useUnicastFallback = false
        self.loggedUnicastFallback = false
        self.dashIP = dashIP
        self.effectiveBroadcastIP = resolvedBroadcast
        self.controlTxPort = controlTxPort
        self.videoPort = videoPort
        self.transportMode = transportMode
        self.dashCtrlAddr = dashCtrl
        self.bcastCtrlAddr = bcastCtrl
        self.videoAddr = vidAddr
        self.onLog = onLog
        stateLock.unlock()

        rxQueue.async { [weak self] in
            self?.runReceiveLoop(fd: rx, onReceive: onReceive)
        }

        return wifiInfo
    }

    func sendControl(_ packet: Data) {
        sendQueue.async { [weak self] in
            guard let self else { return }
            self.paceLockedSend(minGapSeconds: 0.0015)

            let snapshot = self.snapshotTXState(advanceSeq: true)
            guard !snapshot.closed, snapshot.txFD >= 0 else { return }

            let numbered = K1GProtocolCodec.patchSequence(packet, sequence: snapshot.seq)
            let useUnicast: Bool
            switch snapshot.mode {
            case .unicast:
                useUnicast = true
            case .broadcast:
                useUnicast = false
            case .auto:
                useUnicast = snapshot.useUnicastFallback
            }

            var target = useUnicast ? snapshot.dashAddr : snapshot.bcastAddr
            let sent = Self.sendDatagram(fd: snapshot.txFD, data: numbered, addr: &target)
            if sent < 0 {
                let err = errno
                if snapshot.mode == .auto && !useUnicast &&
                    (err == EHOSTUNREACH || err == EPERM || err == EACCES || err == ENETUNREACH) {
                    let shouldLog = self.markUnicastFallback()
                    if shouldLog {
                        snapshot.onLog?(
                            "UDP",
                            "Broadcast bloqueado por iOS (errno \(err)) → cambiando a unicast \(snapshot.dashIP):\(snapshot.controlTxPort)",
                            false
                        )
                    }
                    var retryTarget = snapshot.dashAddr
                    _ = Self.sendDatagram(fd: snapshot.txFD, data: numbered, addr: &retryTarget)
                }
            }
        }
    }

    func sendRTPPackets(_ packets: [Data]) {
        guard !packets.isEmpty else { return }
        sendQueue.async { [weak self] in
            guard let self else { return }
            let snapshot = self.snapshotRTPState()
            guard !snapshot.closed, snapshot.rtpFD >= 0 else { return }
            var target = snapshot.videoAddr
            for pkt in packets {
                if self.isClosed() { break }
                self.paceLockedSend(minGapSeconds: 0.0015)
                _ = Self.sendDatagram(fd: snapshot.rtpFD, data: pkt, addr: &target)
            }
        }
    }

    func enableUnicastFallback() {
        stateLock.lock()
        useUnicastFallback = true
        stateLock.unlock()
    }

    /// Alternates broadcast/unicast in `.auto` mode when retrying a silent auth handshake.
    func toggleAutoTransportTarget() -> String {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard transportMode == .auto else {
            return transportMode == .unicast ? dashIP : effectiveBroadcastIP
        }
        useUnicastFallback.toggle()
        return useUnicastFallback ? dashIP : effectiveBroadcastIP
    }

    func currentControlTargetIP() -> String {
        stateLock.lock()
        defer { stateLock.unlock() }
        switch transportMode {
        case .unicast: return dashIP
        case .broadcast: return effectiveBroadcastIP
        case .auto: return useUnicastFallback ? dashIP : effectiveBroadcastIP
        }
    }

    func close(sendingExitPackets exitPackets: [Data] = []) {
        if !exitPackets.isEmpty {
            sendQueue.sync {
                let snapshot = self.snapshotTXState(advanceSeq: false)
                guard !snapshot.closed, snapshot.txFD >= 0 else { return }
                let useUnicast: Bool
                switch snapshot.mode {
                case .unicast: useUnicast = true
                case .broadcast: useUnicast = false
                case .auto: useUnicast = snapshot.useUnicastFallback
                }
                var target = useUnicast ? snapshot.dashAddr : snapshot.bcastAddr
                for pkt in exitPackets {
                    self.paceLockedSend(minGapSeconds: 0.002)
                    let seqSnap = self.snapshotTXState(advanceSeq: true)
                    let numbered = K1GProtocolCodec.patchSequence(pkt, sequence: seqSnap.seq)
                    _ = Self.sendDatagram(fd: snapshot.txFD, data: numbered, addr: &target)
                }
            }
        }

        stateLock.lock()
        closed = true
        let fds = [rxFD, txFD, rtpFD]
        rxFD = -1
        txFD = -1
        rtpFD = -1
        onLog = nil
        stateLock.unlock()

        for fd in fds where fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    deinit {
        close()
    }

    // MARK: - Private Helpers

    private func runReceiveLoop(fd: Int32, onReceive: @escaping @Sendable (Data, String) -> Void) {
        var buffer = [UInt8](repeating: 0, count: 65_535)
        while !isClosed() {
            var srcAddr = sockaddr_in()
            var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = buffer.withUnsafeMutableBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return withUnsafeMutablePointer(to: &srcAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        Darwin.recvfrom(fd, base, rawBuf.count, 0, sa, &srcLen)
                    }
                }
            }
            if count > 0 {
                let data = Data(buffer[0..<count])
                let srcIP = Self.ipString(from: srcAddr.sin_addr)
                onReceive(data, srcIP)
            } else if count < 0 {
                let err = errno
                if err == EAGAIN || err == EWOULDBLOCK || err == EINTR {
                    continue
                }
                if err == EBADF || err == EINVAL || isClosed() {
                    break
                }
                usleep(10_000)
            }
        }
    }

    private func isClosed() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return closed
    }

    private func markUnicastFallback() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        useUnicastFallback = true
        if !loggedUnicastFallback {
            loggedUnicastFallback = true
            return true
        }
        return false
    }

    private func paceLockedSend(minGapSeconds: Double) {
        let now = CFAbsoluteTimeGetCurrent()
        let wait = minGapSeconds - (now - lastSendTime)
        if wait > 0 && wait < 0.05 {
            usleep(useconds_t(wait * 1_000_000))
        }
        lastSendTime = CFAbsoluteTimeGetCurrent()
    }

    private func snapshotTXState(advanceSeq: Bool) -> (
        closed: Bool,
        txFD: Int32,
        seq: UInt8,
        mode: DashControlTransportMode,
        useUnicastFallback: Bool,
        dashIP: String,
        controlTxPort: UInt16,
        dashAddr: sockaddr_in,
        bcastAddr: sockaddr_in,
        onLog: (@Sendable (String, String, Bool) -> Void)?
    ) {
        stateLock.lock()
        defer { stateLock.unlock() }
        let seq = rollingSeq
        if advanceSeq {
            rollingSeq = rollingSeq &+ 1
        }
        return (
            closed,
            txFD,
            seq,
            transportMode,
            useUnicastFallback,
            dashIP,
            controlTxPort,
            dashCtrlAddr,
            bcastCtrlAddr,
            onLog
        )
    }

    private func snapshotRTPState() -> (closed: Bool, rtpFD: Int32, videoAddr: sockaddr_in) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (closed, rtpFD, videoAddr)
    }

    private static func sendDatagram(fd: Int32, data: Data, addr: inout sockaddr_in) -> Int {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return -1 }
            return withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.sendto(fd, base, rawBuf.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private static func setIntOption(_ fd: Int32, level: Int32, name: Int32, value: Int32) {
        var v = value
        _ = Darwin.setsockopt(fd, level, name, &v, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func makeAnySockAddr(port: UInt16) -> sockaddr_in {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)
        return addr
    }

    private static func makeSockAddr(ip: String, port: UInt16) throws -> sockaddr_in {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        let res = ip.withCString { cStr in
            Darwin.inet_pton(AF_INET, cStr, &addr.sin_addr)
        }
        guard res == 1 else {
            throw TripperSocketError.invalidAddress(ip)
        }
        return addr
    }

    private static func ipString(from addr: in_addr) -> String {
        var copy = addr
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard Darwin.inet_ntop(AF_INET, &copy, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
            return ""
        }
        return String(cString: buffer)
    }
}
