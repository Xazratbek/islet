import Foundation
import IOKit
import Observation

struct FanReading: Sendable, Identifiable, Equatable {
    let id: Int
    let actual: Int
    let min: Int
    let max: Int
    var target: Int?
}

struct SMCSample: Sendable, Equatable {
    var cpu: Double?
    var gpu: Double?
    var fans: [FanReading]
}

/// Reads CPU/GPU temperature and fan RPM from the System Management Controller (AppleSMC).
/// Reading needs no privileges (the same access iStat Menus / Stats use); writing fan speed does and
/// lives in a separate privileged helper (added later).
@MainActor
@Observable
final class SMCService {
    private(set) var cpuTemp: Double?
    private(set) var gpuTemp: Double?
    private(set) var fans: [FanReading] = []
    private(set) var isAvailable = false

    @ObservationIgnored private let smc = SMC()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var sampling = false

    func start() {
        guard timer == nil else { return }
        Task { [weak self] in
            let ok = await self?.smc.open() ?? false
            guard let self else { return }
            self.isAvailable = ok
            guard ok else { IsletLog.write("hud", "SMC unavailable"); return }
            self.sampleNow()
            self.timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.sampleNow() }
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        Task { [smc] in await smc.close() }
    }

    func refreshSoon() { sampleNow() }

    private func sampleNow() {
        guard !sampling else { return }
        sampling = true
        Task { [weak self] in
            let sample = await self?.smc.sample()
            guard let self else { return }
            self.sampling = false
            guard let sample else { return }
            if self.cpuTemp != sample.cpu { self.cpuTemp = sample.cpu }
            if self.gpuTemp != sample.gpu { self.gpuTemp = sample.gpu }
            if self.fans != sample.fans { self.fans = sample.fans }
        }
    }
}

// MARK: - Low-level AppleSMC access

/// Serializes all AppleSMC I/O on its own executor. Not UI-facing.
///
/// The request/response is the 80-byte `SMCKeyData_t`. Rather than mirror that C struct as a Swift
/// struct (whose field padding Swift does NOT guarantee to match C — which silently makes every call
/// fail), the fields are written into and read from a raw 80-byte buffer at fixed offsets.
private actor SMC {
    // Field byte offsets inside SMCKeyData_t (natural C alignment, total size 80).
    private enum Off {
        static let key = 0            // UInt32  FourCharCode
        static let keyInfoDataSize = 28   // UInt32
        static let keyInfoDataType = 32   // UInt32  FourCharCode
        static let data8 = 42         // UInt8   command
        static let data32 = 44        // UInt32  index (for GET_KEY_FROM_INDEX)
        static let bytes = 48         // 32-byte payload
    }
    private static let structSize = 80

    private let selector: UInt32 = 2      // kSMCHandleYPCEvent
    private let cmdReadBytes: UInt8 = 5
    private let cmdReadIndex: UInt8 = 8
    private let cmdReadKeyInfo: UInt8 = 9

    private var conn: io_connect_t = 0
    private var cpuKeys: [String] = []
    private var gpuKeys: [String] = []

    func open() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &conn) == kIOReturnSuccess, conn != 0 else { return false }
        discoverTemperatureKeys()
        return true
    }

    func close() {
        if conn != 0 { IOServiceClose(conn); conn = 0 }
    }

    func sample() -> SMCSample? {
        guard conn != 0 else { return nil }
        return SMCSample(cpu: average(cpuKeys), gpu: average(gpuKeys), fans: readFans())
    }

    // MARK: Discovery

    private func discoverTemperatureKeys() {
        let all = allKeys()
        // Apple-Silicon temperature sensors are the "T…" keys. Verified on M2 Pro (Mac14,9):
        // GPU = "Tg…"; CPU/SoC die = "Te…" + "TC…". ("Tp…" exists but reads ~6-8 here — not a real
        // temperature.) Validate each candidate once and keep only sensors reading a plausible
        // temperature, so bogus keys never pollute the average.
        func plausible(_ keys: [String]) -> [String] {
            keys.filter { key in
                guard let v = readValue(key), let t = decode(v.type, v.bytes) else { return false }
                return t > 20 && t < 115
            }
        }
        cpuKeys = plausible(all.filter { $0.hasPrefix("Te") || $0.hasPrefix("TC") || $0.hasPrefix("Tp") || $0.hasPrefix("Tc") })
        gpuKeys = plausible(all.filter { $0.hasPrefix("Tg") || $0.hasPrefix("TG") })
        IsletLog.write("hud", "SMC sensors: total=\(all.count) cpu=\(cpuKeys.count) gpu=\(gpuKeys.count)")
    }

    private func allKeys() -> [String] {
        guard let kc = readValue("#KEY"), let count = decode(kc.type, kc.bytes).map({ Int($0) }),
              count > 0, count < 20000 else { return [] }
        var keys: [String] = []
        keys.reserveCapacity(count)
        for i in 0..<count {
            var buf = [UInt8](repeating: 0, count: Self.structSize)
            buf[Off.data8] = cmdReadIndex
            putU32(&buf, Off.data32, UInt32(i))
            guard let out = callRaw(buf) else { continue }
            let key = getU32(out, Off.key)
            if key != 0 { keys.append(keyString(key)) }
        }
        return keys
    }

    // MARK: Reads

    private func average(_ keys: [String]) -> Double? {
        let values = keys.compactMap { key -> Double? in
            guard let v = readValue(key) else { return nil }
            return decode(v.type, v.bytes)
        }.filter { $0 > 20 && $0 < 115 }
        guard !values.isEmpty else { return nil }
        return (values.reduce(0, +) / Double(values.count) * 10).rounded() / 10
    }

    private func readFans() -> [FanReading] {
        guard let n = readValue("FNum").flatMap({ decode($0.type, $0.bytes) }).map({ Int($0) }), n > 0, n < 10 else { return [] }
        func rpm(_ key: String) -> Int? { readValue(key).flatMap { decode($0.type, $0.bytes) }.map { Int($0.rounded()) } }
        return (0..<n).map { i in
            FanReading(id: i,
                       actual: rpm("F\(i)Ac") ?? 0,
                       min: rpm("F\(i)Mn") ?? 0,
                       max: rpm("F\(i)Mx") ?? 0,
                       target: rpm("F\(i)Tg"))
        }
    }

    private func readValue(_ key: String) -> (type: String, bytes: [UInt8])? {
        let k = fourCC(key)
        // READ_KEYINFO → data size + type
        var info = [UInt8](repeating: 0, count: Self.structSize)
        putU32(&info, Off.key, k)
        info[Off.data8] = cmdReadKeyInfo
        guard let infoOut = callRaw(info) else { return nil }
        let size = Int(getU32(infoOut, Off.keyInfoDataSize))
        let typeCode = getU32(infoOut, Off.keyInfoDataType)
        guard size > 0, size <= 32 else { return nil }

        // READ_BYTES → payload
        var read = [UInt8](repeating: 0, count: Self.structSize)
        putU32(&read, Off.key, k)
        putU32(&read, Off.keyInfoDataSize, UInt32(size))
        read[Off.data8] = cmdReadBytes
        guard let out = callRaw(read) else { return nil }
        return (keyString(typeCode), Array(out[Off.bytes..<Off.bytes + size]))
    }

    private func callRaw(_ input: [UInt8]) -> [UInt8]? {
        guard conn != 0 else { return nil }
        var output = [UInt8](repeating: 0, count: Self.structSize)
        var outSize = Self.structSize
        let r = input.withUnsafeBytes { inPtr in
            output.withUnsafeMutableBytes { outPtr in
                IOConnectCallStructMethod(conn, selector, inPtr.baseAddress, Self.structSize, outPtr.baseAddress, &outSize)
            }
        }
        return r == kIOReturnSuccess ? output : nil
    }

    // MARK: Byte helpers (little-endian native, matching the C struct's integer fields)

    private func putU32(_ buf: inout [UInt8], _ offset: Int, _ value: UInt32) {
        buf[offset] = UInt8(value & 0xff)
        buf[offset + 1] = UInt8((value >> 8) & 0xff)
        buf[offset + 2] = UInt8((value >> 16) & 0xff)
        buf[offset + 3] = UInt8((value >> 24) & 0xff)
    }

    private func getU32(_ buf: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(buf[offset]) | UInt32(buf[offset + 1]) << 8 | UInt32(buf[offset + 2]) << 16 | UInt32(buf[offset + 3]) << 24
    }

    // MARK: Decode value payloads (SMC numeric formats)

    private func decode(_ type: String, _ bytes: [UInt8]) -> Double? {
        func be16(_ a: Int) -> UInt16 { bytes.count > a + 1 ? (UInt16(bytes[a]) << 8 | UInt16(bytes[a + 1])) : 0 }
        switch type {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            return Double(Float(bitPattern: bits))
        case "fpe2": return Double(be16(0) >> 2)
        case "fp2e": return Double(be16(0)) / 16384
        case "sp78":
            guard bytes.count >= 2 else { return nil }
            return Double(Int16(bitPattern: be16(0))) / 256
        case "ui8 ", "si8 ": return bytes.first.map(Double.init)
        case "ui16", "si16": return Double(be16(0))
        case "ui32", "si32":
            guard bytes.count >= 4 else { return nil }
            return Double(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
        default:
            return bytes.count >= 2 ? Double(be16(0)) : bytes.first.map(Double.init)
        }
    }

    private func fourCC(_ s: String) -> UInt32 {
        var r: UInt32 = 0
        for b in s.utf8.prefix(4) { r = (r << 8) | UInt32(b) }
        return r
    }

    private func keyString(_ v: UInt32) -> String {
        let chars = [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)]
        return String(bytes: chars, encoding: .ascii) ?? ""
    }
}
