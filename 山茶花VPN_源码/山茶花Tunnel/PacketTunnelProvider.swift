import Foundation
import NetworkExtension
import Darwin

final class PacketTunnelProvider: NEPacketTunnelProvider {

    private var socksHost = "103.236.55.246"
    private var socksPort: UInt16 = 1080

    private let workQ = DispatchQueue(label: "sct.tunnel.work")
    private let readQ = DispatchQueue(label: "sct.tunnel.read")

    private var relays: [String: Relay] = [:]
    private var lock = NSLock()
    private var running = false

    // MARK: - 启动
    override func startTunnel(options: [String : NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        if let cfg = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration {
            if let h = cfg["host"] as? String { socksHost = h }
            if let p = cfg["port"] as? Int { socksPort = UInt16(p) }
        }

        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: socksHost)
        let v4 = NEIPv4Settings(addresses: ["10.8.0.1"], subnetMasks: ["255.255.255.0"])
        v4.includedRoutes = [NEIPv4Route.default()]
        v4.excludedRoutes = [
            NEIPv4Route(destinationAddress: "10.0.0.0", subnetMask: "255.0.0.0"),
            NEIPv4Route(destinationAddress: "172.16.0.0", subnetMask: "255.240.0.0"),
            NEIPv4Route(destinationAddress: "192.168.0.0", subnetMask: "255.255.0.0"),
            NEIPv4Route(destinationAddress: "127.0.0.0", subnetMask: "255.0.0.0"),
            NEIPv4Route(destinationAddress: "169.254.0.0", subnetMask: "255.255.0.0")
        ]
        settings.ipv4Settings = v4
        settings.dnsSettings = NEDNSSettings(servers: ["8.8.8.8", "1.1.1.1"])
        settings.mtu = 1400

        setTunnelNetworkSettings(settings) { [weak self] err in
            guard let self = self else { completionHandler(err); return }
            if let err = err { completionHandler(err); return }
            self.running = true
            self.readLoop()
            completionHandler(nil)
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        running = false
        lock.lock()
        for (_, r) in relays { r.close() }
        relays.removeAll()
        lock.unlock()
        completionHandler()
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        completionHandler?("ok".data(using: .utf8))
    }

    // MARK: - 收包循环
    private func readLoop() {
        packetFlow.readPackets { [weak self] packets, _ in
            guard let self = self else { return }
            for p in packets { self.handlePacket(p) }
            if self.running { self.readLoop() }
        }
    }

    private func handlePacket(_ data: Data) {
        let b = [UInt8](data)
        guard b.count >= 20, (b[0] >> 4) == 4 else { return }
        let ihl = Int(b[0] & 0xF) * 4
        let proto = b[9]
        let srcIP = Array(b[12..<16]), dstIP = Array(b[16..<20])
        if proto == 6 { handleTCP(b, ihl, srcIP, dstIP) }
        else if proto == 17 { handleUDP(b, ihl, srcIP, dstIP) }
    }

    // MARK: - TCP
    private func handleTCP(_ b: [UInt8], _ ihl: Int, _ srcIP: [UInt8], _ dstIP: [UInt8]) {
        guard b.count >= ihl + 20 else { return }
        let srcPort = UInt16(b[ihl]) << 8 | UInt16(b[ihl + 1])
        let dstPort = UInt16(b[ihl + 2]) << 8 | UInt16(b[ihl + 3])
        let seq = UInt32(b[ihl + 4]) << 24 | UInt32(b[ihl + 5]) << 16 | UInt32(b[ihl + 6]) << 8 | UInt32(b[ihl + 7])
        let ack = UInt32(b[ihl + 8]) << 24 | UInt32(b[ihl + 9]) << 16 | UInt32(b[ihl + 10]) << 8 | UInt32(b[ihl + 11])
        let off = Int(b[ihl + 12] >> 4) * 4
        let flags = b[ihl + 13]
        let totalLen = Int(b[2]) << 8 | Int(b[3])
        let payloadLen = max(0, totalLen - ihl - off)
        let payload = payloadLen > 0 ? Array(b[(ihl + off)..<(ihl + off + payloadLen)]) : []

        let key = "\(srcIP.map{String($0)}.joined(separator: ".")):\(srcPort)->\(dstIP.map{String($0)}.joined(separator: ".")):\(dstPort)"

        if flags & 0x02 != 0 { // SYN
            if relays[key] != nil { return }
            let r = Relay(provider: self, key: key, clientIP: srcIP, clientPort: srcPort,
                          serverIP: dstIP, serverPort: dstPort,
                          clientSeq: seq &+ 1)
            lock.lock(); relays[key] = r; lock.unlock()
            workQ.async { [weak self] in
                guard let self = self else { return }
                if r.connectSocks(host: self.socksHost, port: self.socksPort) {
                    r.sendSYNACK()
                    r.startReadLoop()
                } else {
                    r.sendRST(seq: r.ourSeq)
                    self.drop(key)
                }
            }
            return
        }

        guard let r = relays[key] else { return }
        if flags & 0x04 != 0 { r.close(); drop(key); return }
        if !payload.isEmpty {
            r.ackToClient = seq &+ UInt32(payload.count)
            r.write(payload)
        }
        if flags & 0x01 != 0 { // FIN
            r.sendFINACK()
        }
    }

    func drop(_ key: String) {
        lock.lock(); relays.removeValue(forKey: key); lock.unlock()
    }

    func writePacket(_ data: Data) {
        workQ.async { [weak self] in
            self?.packetFlow.writePackets([data], withProtocols: [NSNumber(value: AF_INET)])
        }
    }

    // MARK: - UDP（只处理 DNS：转成 TCP 53 走 SOCKS5）
    private func handleUDP(_ b: [UInt8], _ ihl: Int, _ srcIP: [UInt8], _ dstIP: [UInt8]) {
        guard b.count >= ihl + 8 else { return }
        let srcPort = UInt16(b[ihl]) << 8 | UInt16(b[ihl + 1])
        let dstPort = UInt16(b[ihl + 2]) << 8 | UInt16(b[ihl + 3])
        guard dstPort == 53 else { return }
        let udpLen = Int(b[ihl + 4]) << 8 | Int(b[ihl + 5])
        guard udpLen > 8, b.count >= ihl + udpLen else { return }
        let dnsQuery = Array(b[(ihl + 8)..<(ihl + udpLen)])

        workQ.async { [weak self] in
            guard let self = self else { return }
            guard let resp = self.dnsOverTCP(dnsQuery, dstIP: dstIP) else { return }
            guard let pkt = PacketBuilder.udp(srcIP: dstIP, srcPort: 53, dstIP: srcIP, dstPort: srcPort, payload: resp) else { return }
            self.writePacket(pkt)
        }
    }

    private func dnsOverTCP(_ query: [UInt8], dstIP: [UInt8]) -> [UInt8]? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { return nil }
        defer { close(fd) }
        if !socksConnect(fd: fd, socksHost: socksHost, socksPort: socksPort,
                         dstIP: dstIP, dstPort: 53) { return nil }
        var msg = [UInt8(query.count >> 8), UInt8(query.count & 0xFF)] + query
        if !writeAll(fd, &msg) { return nil }
        var hdr = [UInt8](repeating: 0, count: 2)
        if recvAll(fd, &hdr, 2) == false { return nil }
        let n = Int(hdr[0]) << 8 | Int(hdr[1])
        if n <= 0 || n > 4096 { return nil }
        var buf = [UInt8](repeating: 0, count: n)
        if recvAll(fd, &buf, n) == false { return nil }
        return buf
    }

    // MARK: - sock 工具
    func socksConnect(fd: Int32, socksHost: String, socksPort: UInt16, dstIP: [UInt8], dstPort: UInt16) -> Bool {
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = socksPort.bigEndian
        inet_pton(AF_INET, socksHost, &addr.sin_addr)
        let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        } }
        if r != 0 { return false }
        var greeting: [UInt8] = [0x05, 0x01, 0x00]
        if !writeAll(fd, &greeting) { return false }
        var reply = [UInt8](repeating: 0, count: 2)
        if recvAll(fd, &reply, 2) == false || reply[0] != 0x05 || reply[1] != 0x00 { return false }
        var req: [UInt8] = [0x05, 0x01, 0x00, 0x01] + dstIP + [UInt8(dstPort >> 8), UInt8(dstPort & 0xFF)]
        if !writeAll(fd, &req) { return false }
        var resp = [UInt8](repeating: 0, count: 10)
        if recvAll(fd, &resp, 10) == false { return false }
        return resp[0] == 0x05 && resp[1] == 0x00
    }

    static func writeAll(_ fd: Int32, _ buf: inout [UInt8]) -> Bool {
        var sent = 0
        while sent < buf.count {
            let n = buf.withUnsafeBytes { send(fd, $0.baseAddress!.advanced(by: sent), buf.count - sent, 0) }
            if n <= 0 { return false }
            sent += n
        }
        return true
    }

    static func recvAll(_ fd: Int32, _ buf: inout [UInt8], _ count: Int) -> Bool {
        var got = 0
        while got < count {
            let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress!.advanced(by: got), count - got, 0) }
            if n <= 0 { return false }
            got += n
        }
        return true
    }
}

// MARK: - 单条 TCP 连接
final class Relay {
    let key: String
    let clientIP: [UInt8], clientPort: UInt16
    let serverIP: [UInt8], serverPort: UInt16

    var ourSeq: UInt32 = UInt32.random(in: 1...0x7FFFFFFF)
    var ackToClient: UInt32
    private(set) var fd: Int32 = -1
    private weak var provider: PacketTunnelProvider?
    private var readQueue = DispatchQueue(label: "sct.relay.read")
    private var closed = false

    init(provider: PacketTunnelProvider?, key: String, clientIP: [UInt8], clientPort: UInt16,
         serverIP: [UInt8], serverPort: UInt16, clientSeq: UInt32) {
        self.provider = provider
        self.key = key
        self.clientIP = clientIP
        self.clientPort = clientPort
        self.serverIP = serverIP
        self.serverPort = serverPort
        self.ackToClient = clientSeq
    }

    func connectSocks(host: String, port: UInt16) -> Bool {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { return false }
        guard let p = provider else { return false }
        return p.socksConnect(fd: fd, socksHost: host, socksPort: port,
                              dstIP: serverIP, dstPort: serverPort)
    }

    func sendSYNACK() {
        if let p = PacketBuilder.tcp(srcIP: serverIP, dstIP: clientIP,
                                     srcPort: serverPort, dstPort: clientPort,
                                     seq: ourSeq, ack: ackToClient,
                                     flags: 0x12, payload: []) {
            provider?.writePacket(p)
        }
        ourSeq &+= 1
    }

    func sendFINACK() {
        if let p = PacketBuilder.tcp(srcIP: serverIP, dstIP: clientIP, srcPort: serverPort, dstPort: clientPort,
                                     seq: ourSeq, ack: ackToClient, flags: 0x11, payload: []) {
            provider?.writePacket(p)
            ourSeq &+= 1
        }
    }

    func sendRST(seq: UInt32) {
        if let p = PacketBuilder.tcp(srcIP: serverIP, dstIP: clientIP, srcPort: serverPort, dstPort: clientPort,
                                     seq: seq, ack: ackToClient, flags: 0x14, payload: []) {
            provider?.writePacket(p)
        }
    }

    func write(_ payload: [UInt8]) {
        guard fd >= 0 else { return }
        _ = provider?.writeAll(fd, &payload)
    }

    func startReadLoop() {
        readQueue.async { [weak self] in
            guard let self = self else { return }
            var buf = [UInt8](repeating: 0, count: 16 * 1024)
            while !self.closed {
                let n = buf.withUnsafeMutableBytes { recv(self.fd, $0.baseAddress!, buf.count, 0) }
                if n <= 0 { break }
                let chunk = Array(buf[0..<n])
                var off = 0
                while off < chunk.count {
                    let mss = 1300
                    let piece = Array(chunk[off..<min(off + mss, chunk.count)])
                    if let p = PacketBuilder.tcp(srcIP: self.serverIP, dstIP: self.clientIP,
                                                 srcPort: self.serverPort, dstPort: self.clientPort,
                                                 seq: self.ourSeq, ack: self.ackToClient,
                                                 flags: 0x18, payload: piece) {
                        self.provider?.writePacket(p)
                    }
                    self.ourSeq &+= UInt32(piece.count)
                    off += piece.count
                }
            }
            self.close()
        }
    }

    func close() {
        if closed { return }
        closed = true
        if fd >= 0 { Darwin.close(fd); fd = -1 }
        provider?.drop(key)
    }
}

// MARK: - 打包
enum PacketBuilder {

    static func tcpFlags(srcIP: [UInt8], dstIP: [UInt8], srcPort: UInt16, dstPort: UInt16,
                         seq: UInt32, ack: UInt32, flags: UInt8, payload: [UInt8]) -> ([UInt8], UInt32, UInt32) {
        return (srcIP, seq, ack)
    }

    static func tcp(srcIP: [UInt8], dstIP: [UInt8], srcPort: UInt16, dstPort: UInt16,
                    seq: UInt32, ack: UInt32, flags: UInt8, payload: [UInt8]) -> Data? {
        var tcp = [UInt8]()
        tcp += [UInt8(srcPort >> 8), UInt8(srcPort & 0xFF), UInt8(dstPort >> 8), UInt8(dstPort & 0xFF)]
        tcp += be32(seq) + be32(ack)
        tcp += [0x50, flags, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00]
        tcp += payload
        // pseudo header checksum
        var pseudo: [UInt8] = srcIP + dstIP + [0x00, 0x06, UInt8(tcp.count >> 8), UInt8(tcp.count & 0xFF)]
        let c = checksum(pseudo + tcp)
        tcp[16] = UInt8(c >> 8); tcp[17] = UInt8(c & 0xFF)

        var ip: [UInt8] = [0x45, 0x00]
        let total = 20 + tcp.count
        ip += [UInt8(total >> 8), UInt8(total & 0xFF)]
        ip += [0x00, 0x00, 0x40, 0x00, 0x40, 0x06, 0x00, 0x00]
        ip += srcIP + dstIP
        let ic = checksum(ip)
        ip[10] = UInt8(ic >> 8); ip[11] = UInt8(ic & 0xFF)
        return Data(ip + tcp)
    }

    static func udp(srcIP: [UInt8], srcPort: UInt16, dstIP: [UInt8], dstPort: UInt16, payload: [UInt8]) -> Data? {
        var udp: [UInt8] = [UInt8(srcPort >> 8), UInt8(srcPort & 0xFF), UInt8(dstPort >> 8), UInt8(dstPort & 0xFF)]
        let ulen = 8 + payload.count
        udp += [UInt8(ulen >> 8), UInt8(ulen & 0xFF), 0x00, 0x00]
        udp += payload
        var pseudo: [UInt8] = srcIP + dstIP + [0x00, 0x11, UInt8(ulen >> 8), UInt8(ulen & 0xFF)]
        var c = checksum(pseudo + udp)
        if c == 0 { c = 0xFFFF }
        udp[6] = UInt8(c >> 8); udp[7] = UInt8(c & 0xFF)

        var ip: [UInt8] = [0x45, 0x00]
        let total = 20 + udp.count
        ip += [UInt8(total >> 8), UInt8(total & 0xFF)]
        ip += [0x00, 0x00, 0x40, 0x00, 0x40, 0x11, 0x00, 0x00]
        ip += srcIP + dstIP
        let ic = checksum(ip)
        ip[10] = UInt8(ic >> 8); ip[11] = UInt8(ic & 0xFF)
        return Data(ip + udp)
    }

    static func be32(_ v: UInt32) -> [UInt8] {
        return [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < bytes.count {
            sum += UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1])
            i += 2
        }
        if i < bytes.count { sum += UInt32(bytes[i]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum & 0xFFFF)
    }
}
