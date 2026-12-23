import CoreAudio
import Synchronization

public struct Packet: Equatable {
    public var frames: Int
    public var hostNs: UInt64
}

/// Låsefri kø med én produsent (lydtråden) og én konsument (skrivekøen).
/// Produsenten allokerer aldri og venter aldri; er køen full, droppes pakken.
/// Pakkens tidsstempel gjør at et slikt hull blir synlig på tidslinjen.
public final class RingBuffer: @unchecked Sendable {
    private let capacity: Int
    private let packetCapacity = 1 << 14
    private let samples: UnsafeMutablePointer<Float>
    private let packets: UnsafeMutablePointer<Packet>
    private let sampleHead = Atomic<Int>(0), sampleTail = Atomic<Int>(0)
    private let packetHead = Atomic<Int>(0), packetTail = Atomic<Int>(0)
    private let droppedCount = Atomic<Int>(0)

    public init(capacity: Int = 1 << 20) {
        precondition(capacity.nonzeroBitCount == 1)
        self.capacity = capacity
        samples = .allocate(capacity: capacity)
        samples.initialize(repeating: 0, count: capacity)
        packets = .allocate(capacity: packetCapacity)
        packets.initialize(repeating: Packet(frames: 0, hostNs: 0), count: packetCapacity)
    }

    deinit { samples.deallocate(); packets.deallocate() }

    public var dropped: Int { droppedCount.load(ordering: .relaxed) }

    /// Kalles på lydtråden. Mikser kanalene i `source` til mono.
    public func push(_ source: UnsafePointer<Float>, frames: Int, channels: Int, hostNs: UInt64) {
        let head = sampleHead.load(ordering: .relaxed)
        let pHead = packetHead.load(ordering: .relaxed)
        guard frames > 0, channels > 0 else { return }
        guard head - sampleTail.load(ordering: .acquiring) + frames <= capacity,
              pHead - packetTail.load(ordering: .acquiring) < packetCapacity else {
            droppedCount.add(1, ordering: .relaxed)
            return
        }
        let mix = min(channels, 2)
        for i in 0..<frames {
            var v = source[i * channels]
            if mix == 2 { v = (v + source[i * channels + 1]) * 0.5 }
            samples[(head + i) & (capacity - 1)] = v
        }
        packets[pHead & (packetCapacity - 1)] = Packet(frames: frames, hostNs: hostNs)
        sampleHead.store(head + frames, ordering: .releasing)
        packetHead.store(pHead + 1, ordering: .releasing)
    }

    /// Kalles på skrivekøen. Returnerer false når køen er tom.
    public func pop(into buffer: inout [Float], packet: inout Packet) -> Bool {
        let pTail = packetTail.load(ordering: .relaxed)
        guard pTail < packetHead.load(ordering: .acquiring) else { return false }
        packet = packets[pTail & (packetCapacity - 1)]
        let tail = sampleTail.load(ordering: .relaxed)
        buffer.removeAll(keepingCapacity: true)
        for i in 0..<packet.frames { buffer.append(samples[(tail + i) & (capacity - 1)]) }
        sampleTail.store(tail + packet.frames, ordering: .releasing)
        packetTail.store(pTail + 1, ordering: .releasing)
        return true
    }
}
