import Foundation
import Darwin

/// Receives GDL90 over Wi-Fi (UDP port 4000), the format EFIS Wi-Fi adapters send to ForeFlight
/// (ForeFlight "GDL 90 Extended Specification"). Decodes:
///  - Ownship Report (ID 10): position, pressure altitude, groundspeed, track, vertical speed
///  - Ownship Geometric Altitude (ID 11)
///  - ForeFlight ID (0x65/0) and AHRS (0x65/1): attitude, heading, IAS, TAS
/// Every field is optional: whatever the EFIS does not send stays nil and the phone's sensors are used.
struct EFISData: Equatable, Sendable {
    var latitude: Double?
    var longitude: Double?
    var pressureAltFt: Double?
    var geoAltFt: Double?
    var groundspeedKt: Double?
    var trackTrue: Double?
    var verticalSpeedFPM: Double?
    var iasKt: Double?
    var tasKt: Double?
    var headingDeg: Double?
    var headingIsMagnetic = false
    var rollDeg: Double?
    var pitchDeg: Double?
    var deviceName: String?

    var lastOwnship: Date?
    var lastAHRS: Date?
    var lastPacket: Date?
    var sourceIP: String?
    var packets = 0
    var badCRC = 0
    var messageCounts: [String: Int] = [:]
    /// Last raw text line received per message type (simulator protocol), for troubleshooting.
    var lastRaw: [String: String] = [:]

    func fresh(_ d: Date?, _ seconds: Double = 3) -> Bool { d.map { Date().timeIntervalSince($0) < seconds } ?? false }
    var ownshipFresh: Bool { fresh(lastOwnship) }
    var ahrsFresh: Bool { fresh(lastAHRS, 2) }
    var connected: Bool { fresh(lastPacket, 5) }
}

final class EFISLink: @unchecked Sendable {
    var onUpdate: (@Sendable (EFISData) -> Void)?
    /// Extra address to send ForeFlight discovery to (e.g. the EFIS adapter's IP). Optional.
    var targetIP: String = ""
    var sendDiscovery = true

    private let lock = NSLock()
    private var data = EFISData()
    private var generation = 0
    private var running = false
    private var lastDiscovery = Date.distantPast

    /// Port 4000: GDL90 from an EFIS / ADS-B box. Port 49002: ForeFlight simulator protocol
    /// (XGPS/XATT text) from MSFS add-ons such as FlightEvents, X-Plane, etc.
    func start() {
        lock.lock(); defer { lock.unlock() }
        guard !running else { return }
        running = true
        generation += 1
        let gen = generation
        for port: UInt16 in [4000, 49002] {
            guard let s = Self.openSocket(port: port) else { continue }
            let t = Thread { [weak self] in self?.loop(socket: s, generation: gen, sendsDiscovery: port == 4000) }
            t.name = "EFISLink-\(port)"
            t.qualityOfService = .userInitiated
            t.start()
        }
    }

    private static func openSocket(port: UInt16) -> Int32? {
        let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard s >= 0 else { return nil }
        var yes: Int32 = 1
        let sz = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, sz)
        setsockopt(s, SOL_SOCKET, SO_REUSEPORT, &yes, sz)
        setsockopt(s, SOL_SOCKET, SO_BROADCAST, &yes, sz)
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = INADDR_ANY
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else { close(s); return nil }
        return s
    }

    func stop() {
        lock.lock(); running = false; lock.unlock()
    }

    private func isCurrent(_ gen: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return running && generation == gen }

    private func loop(socket fd: Int32, generation gen: Int, sendsDiscovery: Bool) {
        let capacity = 4096
        var buf = [UInt8](repeating: 0, count: capacity)
        while isCurrent(gen) {
            if sendsDiscovery, sendDiscovery, Date().timeIntervalSince(lastDiscovery) > 5 { discover(fd); lastDiscovery = Date() }
            var from = sockaddr_in()
            var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { fp in
                fp.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, capacity, 0, $0, &fromLen) }
            }
            guard n > 0 else { continue }
            let ip = String(cString: inet_ntoa(from.sin_addr))
            handleDatagram(Array(buf[0..<n]), from: ip)
        }
        close(fd)
    }

    // MARK: Discovery (ForeFlight spec: JSON to UDP 63093). Broadcast may be blocked by iOS without the
    // multicast entitlement, so we also send it straight to the likely adapter address (gateway .1) and targetIP.
    private func discover(_ fd: Int32) {
        let msg = Array(#"{"App":"ForeFlight","GDL90":{"port":4000}}"#.utf8)
        var targets = ["255.255.255.255"]
        if let (ip, mask) = Self.wifiAddress() {
            let bcast = (ip & mask) | ~mask
            let gateway = (ip & mask) | 1
            targets += [Self.ipString(bcast), Self.ipString(gateway)]
        }
        let extra = targetIP.trimmingCharacters(in: .whitespaces)
        if !extra.isEmpty { targets.append(extra) }
        for t in Set(targets) {
            var a = sockaddr_in()
            a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = UInt16(63093).bigEndian
            guard inet_pton(AF_INET, t, &a.sin_addr) == 1 else { continue }
            _ = msg.withUnsafeBytes { mb in
                withUnsafePointer(to: &a) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, mb.baseAddress, msg.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }

    /// Wi-Fi (en0) IPv4 address and netmask, host byte order.
    static func wifiAddress() -> (UInt32, UInt32)? {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return nil }
        defer { freeifaddrs(ifap) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = p.pointee
            guard String(cString: ifa.ifa_name) == "en0", let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  let nm = ifa.ifa_netmask else { continue }
            let ip = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = nm.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            return (ip, mask)
        }
        return nil
    }

    static func ipString(_ v: UInt32) -> String { "\(v >> 24 & 255).\(v >> 16 & 255).\(v >> 8 & 255).\(v & 255)" }

    // MARK: GDL90 framing

    private func handleDatagram(_ bytes: [UInt8], from ip: String) {
        if bytes.first == UInt8(ascii: "X") {       // ForeFlight simulator protocol (plain text)
            lock.lock()
            data.packets += 1
            data.lastPacket = Date()
            data.sourceIP = ip
            for line in (String(bytes: bytes, encoding: .utf8) ?? "").split(whereSeparator: \.isNewline) {
                ForeFlightSim.decode(String(line), into: &data)
            }
            let snapshot = data
            lock.unlock()
            onUpdate?(snapshot)
            return
        }
        var frames: [[UInt8]] = []
        var cur: [UInt8] = []
        var inFrame = false, escape = false
        for b in bytes {
            if b == 0x7E {
                if inFrame && !cur.isEmpty { frames.append(cur) }
                cur = []; inFrame = true; escape = false
                continue
            }
            guard inFrame else { continue }
            if escape { cur.append(b ^ 0x20); escape = false }
            else if b == 0x7D { escape = true }
            else { cur.append(b) }
        }
        lock.lock()
        data.packets += 1
        data.lastPacket = Date()
        data.sourceIP = ip
        for f in frames where f.count >= 3 {
            let msg = Array(f[0..<(f.count - 2)])
            let crc = UInt16(f[f.count - 2]) | UInt16(f[f.count - 1]) << 8
            guard GDL90.crc(msg) == crc else { data.badCRC += 1; continue }
            GDL90.decode(msg, into: &data)
        }
        let snapshot = data
        lock.unlock()
        onUpdate?(snapshot)
    }
}

enum GDL90 {
    static let table: [UInt16] = (0..<256).map { i -> UInt16 in
        var crc = UInt16(i) << 8
        for _ in 0..<8 { crc = (crc & 0x8000) != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
        return crc
    }

    static func crc(_ msg: [UInt8]) -> UInt16 {
        var c: UInt16 = 0
        for b in msg { c = table[Int(c >> 8)] ^ (c << 8) ^ UInt16(b) }
        return c
    }

    static func s24(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> Int {
        var v = Int(a) << 16 | Int(b) << 8 | Int(c)
        if v & 0x800000 != 0 { v -= 0x1000000 }
        return v
    }

    static func u16(_ m: [UInt8], _ i: Int) -> UInt16 { UInt16(m[i]) << 8 | UInt16(m[i + 1]) }

    static func decode(_ m: [UInt8], into d: inout EFISData) {
        guard let id = m.first else { return }
        switch id {
        case 10 where m.count >= 28:            // Ownship Report
            d.messageCounts["Ownship", default: 0] += 1
            let nic = m[13] >> 4
            let lat = Double(s24(m[5], m[6], m[7])) * 180 / 8_388_608
            let lon = Double(s24(m[8], m[9], m[10])) * 180 / 8_388_608
            if !(lat == 0 && lon == 0 && nic == 0) { d.latitude = lat; d.longitude = lon } else { d.latitude = nil; d.longitude = nil }
            let alt = Int(m[11]) << 4 | Int(m[12] >> 4)
            d.pressureAltFt = alt == 0xFFF ? nil : Double(alt * 25 - 1000)
            let misc = m[12] & 0x0F
            let hv = Int(m[14]) << 4 | Int(m[15] >> 4)
            d.groundspeedKt = hv == 0xFFF ? nil : Double(hv)
            var vv = Int(m[15] & 0x0F) << 8 | Int(m[16])
            if vv == 0x800 { d.verticalSpeedFPM = nil } else {
                if vv & 0x800 != 0 { vv -= 0x1000 }
                d.verticalSpeedFPM = Double(vv * 64)
            }
            d.trackTrue = (misc & 0x03) == 1 ? Double(m[17]) * 360 / 256 : nil
            d.lastOwnship = Date()
        case 11 where m.count >= 5:             // Ownship Geometric Altitude
            d.messageCounts["Geo altitude", default: 0] += 1
            d.geoAltFt = Double(Int16(bitPattern: u16(m, 1))) * 5
        case 0:
            d.messageCounts["Heartbeat", default: 0] += 1
        case 0x65 where m.count >= 2:           // ForeFlight extension
            if m[1] == 0, m.count >= 19 {
                d.messageCounts["FF ID", default: 0] += 1
                let name = String(bytes: m[11..<19], encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
                if let name, !name.isEmpty { d.deviceName = name }
            } else if m[1] == 1, m.count >= 12 {
                d.messageCounts["FF AHRS", default: 0] += 1
                let roll = Int16(bitPattern: u16(m, 2)), pitch = Int16(bitPattern: u16(m, 4))
                d.rollDeg = roll == 0x7FFF ? nil : Double(roll) / 10
                d.pitchDeg = pitch == 0x7FFF ? nil : Double(pitch) / 10
                let hdg = u16(m, 6)
                if hdg == 0xFFFF { d.headingDeg = nil } else {
                    d.headingIsMagnetic = hdg & 0x8000 != 0
                    var v = Int(hdg & 0x7FFF)
                    if v & 0x4000 != 0 { v -= 0x8000 }               // 15-bit signed
                    let deg = Double(v) / 10
                    d.headingDeg = deg < 0 ? deg + 360 : deg
                }
                let ias = u16(m, 8), tas = u16(m, 10)
                d.iasKt = ias == 0xFFFF ? nil : Double(ias)
                d.tasKt = tas == 0xFFFF ? nil : Double(tas)
                d.lastAHRS = Date()
            }
        default:
            d.messageCounts[String(format: "ID 0x%02X", id), default: 0] += 1
        }
    }
}

/// ForeFlight simulator protocol (UDP 49002), as sent by FlightEvents, X-Plane and other sim tools:
///   XGPS<sim>,<lon>,<lat>,<alt MSL metres>,<true track>,<groundspeed m/s>
///   XATT<sim>,<true heading>,<pitch>,<roll>[,...]
enum ForeFlightSim {
    static func decode(_ line: String, into d: inout EFISData) {
        let clean = line.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        let f = clean.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let head = f.first, !head.isEmpty else { return }
        d.lastRaw[String(head.prefix(4))] = String(clean.prefix(140))
        // Tolerant number reader: FlightEvents sends altitude as e.g. "365.8)" (stray bracket in its
        // format string), so read the leading numeric part and ignore anything after it.
        func num(_ i: Int) -> Double? {
            guard i < f.count else { return nil }
            var s = Substring(f[i])
            while let c = s.last, !c.isNumber { s = s.dropLast() }
            return Double(s).flatMap { $0.isFinite ? $0 : nil }
        }
        if head.hasPrefix("XGPS"), let lon = num(1), let lat = num(2),
           abs(lat) <= 90, abs(lon) <= 180, !(lat == 0 && lon == 0) {
            d.messageCounts["Sim XGPS", default: 0] += 1
            d.latitude = lat
            d.longitude = lon
            if let altM = num(3) { d.geoAltFt = altM * 3.28084 }
            if let trk = num(4) { d.trackTrue = trk < 0 ? trk + 360 : trk.truncatingRemainder(dividingBy: 360) }
            if let gs = num(5) { d.groundspeedKt = max(0, gs * 1.94384) }
            d.pressureAltFt = nil
            d.verticalSpeedFPM = nil
            let name = String(head.dropFirst(4))
            if !name.isEmpty { d.deviceName = name }
            d.lastOwnship = Date()
        } else if head.hasPrefix("XATT"), let hdg = num(1), let pitch = num(2), let roll = num(3) {
            d.messageCounts["Sim XATT", default: 0] += 1
            d.headingDeg = hdg < 0 ? hdg + 360 : hdg
            d.headingIsMagnetic = false
            d.pitchDeg = pitch
            d.rollDeg = roll
        } else {
            d.messageCounts["Sim " + String(head.prefix(8)) + (head.hasPrefix("XGPS") ? " (unreadable)" : ""), default: 0] += 1
        }
    }
}
