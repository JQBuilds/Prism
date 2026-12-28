import Darwin
import Foundation
import Network
import PrismCore

public actor UnprivilegedICMPProber {
    private struct Entry: Hashable, Sendable {
        let address: IPv4Address
        let pathEpoch: UUID?
    }

    enum EchoResult: Sendable {
        case reply(Double), noReply, socketError, cancelled
    }

    typealias Echo = @Sendable (IPv4Address, Duration) async -> EchoResult

    private struct Observations {
        let id: String
        var measurements: [Double?] = []
        var lastSent: ContinuousClock.Instant?
        var lastHealthyHTTPS: ContinuousClock.Instant?
        var updatedAt: Date?
        var socketUnavailable = false
    }

    private struct Flight {
        let id: UUID
        let entry: Entry
        let probe: Task<EchoResult, Never>
    }

    private var observations: [Entry: Observations] = [:]
    private var flight: Flight?
    private var resetting = false
    private let interval: Duration
    private let timeout: Duration
    private let windowSize = 20
    private let echo: Echo

    public init(interval: Duration = IcmpLinkStatus.defaultProbeInterval, timeout: Duration = .seconds(1)) {
        self.init(interval: interval, timeout: timeout) { address, timeout in
            await Task.detached(priority: .utility) { Self.echo(address, timeout: timeout) }.value
        }
    }

    init(interval: Duration = IcmpLinkStatus.defaultProbeInterval, timeout: Duration = .seconds(1),
         echo: @escaping Echo) {
        self.interval = max(.milliseconds(1), interval)
        self.timeout = max(.milliseconds(1), min(.seconds(5), timeout))
        self.echo = echo
    }

    /// Pass the *observed first-hop* IPv4 and the separately approved IPv4.
    /// The caller verifies the network path and uses a shared path epoch across
    /// services on that entry. The entry ID is opaque and can go into history.
    public func poll(entryIPv4: String?, approvedIPv4: String?, entryID: String, pathEpoch: UUID? = nil,
                     httpsReachable: Bool = false, enabled: Bool = true, isOnline: Bool = true,
                     allowLoopback: Bool = false) async -> IcmpLinkStatus {
        guard enabled else { return .unavailable(.disabled) }
        guard isOnline else { return .unavailable(.localOffline) }
        guard let entryIPv4, let address = IPv4Address(entryIPv4) else { return .unavailable(.entryHostUnidentified) }
        guard let approvedIPv4, IPv4Address(approvedIPv4) == address, Self.isUnicast(address, allowLoopback: allowLoopback)
        else { return .unavailable(.entryNotPermitted) }

        let entry = Entry(address: address, pathEpoch: pathEpoch)
        let now = ContinuousClock.now
        if observations[entry] == nil {
            observations[entry] = .init(id: PrivacySanitizer.redact(entryID))
        }
        if httpsReachable { observations[entry]?.lastHealthyHTTPS = now }
        if resetting { return status(entry) }
        if let flight {
            if flight.entry == entry {
                let result = await flight.probe.value
                record(result, flight: flight)
            }
            return status(entry)
        }
        if Task.isCancelled { return status(entry) }
        if let lastSent = observations[entry]?.lastSent, lastSent.duration(to: now) < interval {
            return status(entry)
        }
        observations[entry]?.lastSent = now
        let timeout = timeout
        // Only one socket is active. Short poll slices check cancellation while
        // keeping the file descriptor owned by the worker that opened it.
        let echo = self.echo
        let probe = Task.detached(priority: .utility) { await echo(address, timeout) }
        let flight = Flight(id: UUID(), entry: entry, probe: probe)
        self.flight = flight
        let result = await probe.value
        record(result, flight: flight)
        return status(entry)
    }

    /// Clear a shared window after an interface change, sleep or authorization revocation.
    public func reset() async {
        observations.removeAll()
        guard let flight else { return }
        resetting = true
        flight.probe.cancel()
        _ = await flight.probe.value
        if self.flight?.id == flight.id { self.flight = nil }
        resetting = false
    }

    private func record(_ result: EchoResult, flight: Flight) {
        guard self.flight?.id == flight.id else { return }
        self.flight = nil
        guard !resetting, var entry = observations[flight.entry] else { return }
        switch result {
        case let .reply(milliseconds):
            entry.socketUnavailable = false
            entry.measurements.append(milliseconds)
            entry.updatedAt = .now
        case .noReply:
            entry.socketUnavailable = false
            entry.measurements.append(nil)
            entry.updatedAt = .now
        case .socketError:
            entry.socketUnavailable = true
        case .cancelled:
            break
        }
        if entry.measurements.count > windowSize {
            entry.measurements.removeFirst(entry.measurements.count - windowSize)
        }
        observations[flight.entry] = entry
    }

    private func status(_ entry: Entry) -> IcmpLinkStatus {
        guard let entry = observations[entry] else { return .unavailable(.entryHostUnidentified) }
        if entry.socketUnavailable { return .unavailable(.socketPermissionDenied) }
        let count = entry.measurements.count
        let minimum = IcmpLinkStatus.minimumSampleCount
        guard count >= minimum, let updatedAt = entry.updatedAt
        else { return .sampling(entryID: entry.id, sentCount: count, minSamples: minimum) }
        if entry.measurements.suffix(minimum).allSatisfy({ $0 == nil }),
           let lastHealthy = entry.lastHealthyHTTPS, lastHealthy.duration(to: .now) <= interval * 2 {
            return .unavailable(.icmpFilteredOrRateLimited)
        }
        let rtts = entry.measurements.compactMap { $0 }.sorted()
        let median: Double?
        if rtts.isEmpty { median = nil }
        else {
            median = (rtts[(rtts.count - 1) / 2] + rtts[rtts.count / 2]) / 2
        }
        return .available(entryID: entry.id, lossRate: Double(count - rtts.count) / Double(count),
                          rttP50Ms: median, sampleCount: count, updatedAt: updatedAt)
    }

    private static func isUnicast(_ address: IPv4Address, allowLoopback: Bool) -> Bool {
        guard let first = address.rawValue.first else { return false }
        if first == 127 { return allowLoopback }
        if first == 0 || first >= 224 { return false }
        if first == 169, address.rawValue.dropFirst().first == 254 { return false }
        return true
    }

    private static func echo(_ address: IPv4Address, timeout: Duration) -> EchoResult {
        if Task.isCancelled { return .cancelled }
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else { return .socketError }
        defer { Darwin.close(fd) }
        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        let parsed = String(describing: address).withCString { inet_pton(AF_INET, $0, &destination.sin_addr) }
        guard parsed == 1 else { return .socketError }

        var packet = [UInt8](repeating: 0, count: 24)
        packet[0] = 8
        for index in 4..<packet.count { packet[index] = .random(in: .min ... .max) }
        let sum = checksum(packet[...])
        packet[2] = UInt8(sum >> 8)
        packet[3] = UInt8(truncatingIfNeeded: sum)
        let started = ContinuousClock.now
        let sent = withUnsafePointer(to: &destination) { peer in
            peer.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                packet.withUnsafeBytes { Darwin.sendto(fd, $0.baseAddress, $0.count, 0, pointer,
                                                       socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
        guard sent == packet.count else { return .socketError }

        let deadline = started.advanced(by: timeout)
        var pollDescriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var received = [UInt8](repeating: 0, count: 512)
        while !Task.isCancelled {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { return .noReply }
            let wait = Int32(min(50, max(1, ceil(remaining.milliseconds))))
            let ready = Darwin.poll(&pollDescriptor, 1, wait)
            if ready < 0 {
                if errno == EINTR { continue }
                return .socketError
            }
            if ready == 0 { continue }
            guard pollDescriptor.revents & Int16(POLLIN) != 0 else { return .socketError }
            var source = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let read = withUnsafeMutablePointer(to: &source) { peer in
                peer.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                    received.withUnsafeMutableBytes {
                        Darwin.recvfrom(fd, $0.baseAddress, $0.count, MSG_DONTWAIT, pointer, &length)
                    }
                }
            }
            if read < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                return .socketError
            }
            guard read > 0, source.sin_family == sa_family_t(AF_INET),
                  source.sin_addr.s_addr == destination.sin_addr.s_addr
            else { continue }
            let hasIPv4Header = received[0] >> 4 == 4
            let offset = hasIPv4Header ? Int(received[0] & 15) * 4 : 0
            guard (!hasIPv4Header || offset >= 20), read == offset + packet.count,
                  received[offset] == 0, received[offset + 1] == 0,
                  received[(offset + 4)..<read].elementsEqual(packet[4...]),
                  checksum(received[offset..<read]) == 0
            else { continue }
            let arrived = ContinuousClock.now
            return arrived <= deadline ? .reply(started.duration(to: arrived).milliseconds) : .noReply
        }
        return .cancelled
    }

    private static func checksum(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        var sum: UInt32 = 0
        var index = bytes.startIndex
        while index < bytes.endIndex {
            sum += UInt32(bytes[index]) << 8
            if index + 1 < bytes.endIndex { sum += UInt32(bytes[index + 1]) }
            index += 2
        }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum)
    }
}
