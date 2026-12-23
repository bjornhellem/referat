import CoreAudio
import Foundation
import Synchronization

/// Leser inndata fra en Core Audio-enhet og legger dem i en ringbuffer.
final class DeviceCapture {
    let device: AudioDeviceID
    let sampleRate: Double
    let ring = RingBuffer()
    private var proc: AudioDeviceIOProcID?

    init(device: AudioDeviceID) throws {
        self.device = device
        guard let stream = try HAL.ids(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).first else {
            throw ReferatError("\(HAL.name(device)) har ingen lydinngang")
        }
        let f = try HAL.get(stream, kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription())
        guard f.mFormatID == kAudioFormatLinearPCM, f.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              f.mBitsPerChannel == 32, f.mSampleRate > 0 else {
            throw ReferatError("\(HAL.name(device)) bruker et lydformat som ikke støttes")
        }
        sampleRate = f.mSampleRate
    }

    func start() throws {
        let ring = ring
        // Uten kø kjøres blokken direkte på lydtråden. Den må derfor ikke allokere eller låse.
        try HAL.check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { _, input, time, _, _ in
            let b = input.pointee.mBuffers
            guard input.pointee.mNumberBuffers > 0, let data = b.mData, b.mNumberChannels > 0 else { return }
            let host = time.pointee.mFlags.contains(.hostTimeValid) ? time.pointee.mHostTime : AudioGetCurrentHostTime()
            let channels = Int(b.mNumberChannels)
            ring.push(data.assumingMemoryBound(to: Float.self), frames: Int(b.mDataByteSize) / (4 * channels),
                      channels: channels, hostNs: AudioConvertHostTimeToNanos(host))
        }, "Tilkobling til lydenheten")
        do { try HAL.check(AudioDeviceStart(device, proc), "Start av lydenheten") } catch { stop(); throw error }
    }

    func stop() {
        guard let p = proc else { return }
        AudioDeviceStop(device, p)
        AudioDeviceDestroyIOProcID(device, p)
        proc = nil
    }

    deinit { stop() }
}

/// Process tap for et sett prosesser, lest gjennom en privat samleenhet som bare inneholder tappen.
/// Utdataenheten tas bevisst ikke med: et headset ville ellers lagt sin egen mikrofon inn i appsporet.
final class ProcessTap {
    private(set) var processes: Set<AudioObjectID>
    private let description: CATapDescription
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private(set) var device = AudioObjectID(kAudioObjectUnknown)

    init(processes: Set<AudioObjectID>) throws {
        self.processes = processes
        description = CATapDescription(stereoMixdownOfProcesses: processes.sorted())
        description.name = "Referat"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try HAL.check(AudioHardwareCreateProcessTap(description, &tap), "Oppretting av lydtapp")
        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Referat",
            kAudioAggregateDeviceUIDKey: "no.referat.tap.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        do { try HAL.check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &device), "Oppretting av opptaksenhet") }
        catch { destroy(); throw error }
    }

    /// Bytter prosesser uten å avbryte opptaket.
    func update(processes new: Set<AudioObjectID>) throws {
        description.processes = new.sorted()
        var a = HAL.address(kAudioTapPropertyDescription)
        var ref: CATapDescription = description
        try withUnsafePointer(to: &ref) {
            try HAL.check(AudioObjectSetPropertyData(tap, &a, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0),
                          "Oppdatering av lydtapp")
        }
        processes = new
    }

    func destroy() {
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device); device = 0 }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }

    deinit { destroy() }
}

/// Tømmer ringbufferen til én CAF-fil og logger ankre på tidslinjen.
final class SegmentWriter {
    let file: String
    private let ring: RingBuffer
    private let writer: CAFWriter
    private let log: TimelineLog
    private var tracker: AnchorTracker
    private var floats: [Float] = []
    private var ints: [Int16] = []
    private var lastSync = HAL.nowNs()
    private(set) var peak: Float = 0
    private(set) var lastPacketNs = HAL.nowNs()
    private(set) var lastSoundNs = HAL.nowNs()

    init(track: Track, index: Int, directory: URL, rate: Double, ring: RingBuffer, log: TimelineLog) throws {
        file = String(format: "%@-%03d.caf", track.rawValue, index)
        self.ring = ring; self.log = log
        writer = try CAFWriter(url: directory.appendingPathComponent(file), sampleRate: rate)
        tracker = AnchorTracker(rate: rate)
        try log.append(.segment(track, file: file, rate: rate))
    }

    func drain() throws {
        peak = 0
        var packet = Packet(frames: 0, hostNs: 0)
        while ring.pop(into: &floats, packet: &packet) {
            let jump = tracker.observe(packet)
            if let jump { try log.append(.anchor(file: file, frame: writer.frames, hostNs: packet.hostNs, jump: jump)) }
            ints.removeAll(keepingCapacity: true)
            var top: Float = 0
            for v in floats {
                let x = v.isFinite ? v : 0
                top = max(top, abs(x))
                ints.append(Int16(max(-32768, min(32767, (x * 32767).rounded()))))
            }
            try ints.withUnsafeBufferPointer { try writer.append($0) }
            peak = max(peak, top)
            lastPacketNs = HAL.nowNs()
            if top > 0 { lastSoundNs = lastPacketNs }
        }
        if HAL.nowNs() > lastSync + 5_000_000_000 { try writer.sync(); lastSync = HAL.nowNs() }
    }

    func close() throws { try drain(); try writer.close() }
}
