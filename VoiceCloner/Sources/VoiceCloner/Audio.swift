import Accelerate
@preconcurrency import AVFoundation
import CoreAudio
import Foundation

/// Lock-protected sample store written from the audio thread.
final class SampleSink: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var rate: Double = 0

    func append(_ pointer: UnsafePointer<Float>, count: Int, rate: Double) {
        lock.lock()
        samples.append(contentsOf: UnsafeBufferPointer(start: pointer, count: count))
        self.rate = rate
        lock.unlock()
    }

    func take() -> (samples: [Float], rate: Double) {
        lock.lock()
        defer { samples = []; lock.unlock() }
        return (samples, rate)
    }
}

/// The most recent few thousand samples, so the orb can draw the shape of the live voice.
final class ScopeBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var ring = [Float](repeating: 0, count: 8192)
    private var head = 0
    private var rate: Double = 48_000

    func write(_ pointer: UnsafePointer<Float>, count: Int, rate: Double) {
        lock.lock()
        defer { lock.unlock() }
        self.rate = rate
        for i in 0..<count {
            ring[head] = pointer[i]
            head = (head + 1) & 8191
        }
    }

    func latest(_ n: Int) -> (samples: [Float], rate: Double) {
        lock.lock()
        defer { lock.unlock() }
        let n = min(n, ring.count)
        var out = [Float](repeating: 0, count: n)
        var j = (head - n + ring.count) & 8191
        for i in 0..<n {
            out[i] = ring[j]
            j = (j + 1) & 8191
        }
        return (out, rate)
    }

    func clear() {
        lock.lock()
        for i in ring.indices { ring[i] = 0 }
        lock.unlock()
    }
}

private func levelDB(_ pointer: UnsafePointer<Float>, _ count: Int) -> Double {
    var rms: Float = 0
    vDSP_rmsqv(pointer, 1, &rms, vDSP_Length(count))
    return 20 * log10(max(Double(rms), 1e-7))
}

// MARK: - Input devices

/// A Core Audio device that can record.
struct InputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let builtIn: Bool
    let bluetooth: Bool

    static func all() -> [InputDevice] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard inputChannels(id) > 0, let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName),
                  !name.hasPrefix("CADefaultDeviceAggregate") else { return nil }   // Core Audio's private helper
            let transport = transportType(id)
            return InputDevice(id: id, uid: uid, name: name,
                               builtIn: transport == kAudioDeviceTransportTypeBuiltIn,
                               bluetooth: transport == kAudioDeviceTransportTypeBluetooth
                                   || transport == kAudioDeviceTransportTypeBluetoothLE)
        }
    }

    static var systemDefaultID: AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != 0 ? id : nil
    }

    private static func inputChannels(_ id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func transportType(_ id: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : 0
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

// MARK: - Microphone

/// Records one input device. Defaults to the Mac's built-in microphone: Bluetooth headsets
/// (AirPods) record in low-quality call mode, which makes a worse clone.
@MainActor @Observable
final class MicRecorder {
    var level: Double = 0          // 0…1, smoothed, for the orb
    var decibels: Double = -90
    private(set) var running = false
    private(set) var sampleRate: Double = 48_000
    private(set) var devices: [InputDevice] = []
    /// macOS mic mode for this app (Control Center › Mic Mode). Voice Isolation muddies the clone.
    private(set) var micMode: AVCaptureDevice.MicrophoneMode = .standard
    var selectedUID: String? {
        didSet { UserDefaults.standard.set(selectedUID, forKey: "inputDeviceUID") }
    }

    @ObservationIgnored private let sink = SampleSink()
    @ObservationIgnored let scope = ScopeBuffer()
    @ObservationIgnored private let queue = DispatchQueue(label: "voicecloner.mic")
    @ObservationIgnored private var session: AVCaptureSession?
    @ObservationIgnored private var receiver: CaptureReceiver?
    /// When the last buffer of sound arrived (nil until the mic delivers anything).
    @ObservationIgnored private(set) var lastAudio: Date?
    @ObservationIgnored private(set) var startedAt = Date()

    init() {
        selectedUID = UserDefaults.standard.string(forKey: "inputDeviceUID")
        refreshDevices()
    }

    static var permission: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }

    static func requestAccess() async -> Bool {
        switch permission {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    var selectedDevice: InputDevice? { devices.first { $0.uid == selectedUID } }
    var deviceName: String { selectedDevice?.name ?? "Microphone" }

    func refreshDevices() {
        devices = InputDevice.all()
        if selectedDevice == nil {
            let fallback = devices.first(where: \.builtIn)
                ?? devices.first(where: { $0.id == InputDevice.systemDefaultID })
                ?? devices.first
            selectedUID = fallback?.uid
        }
    }

    /// Opens just the chosen microphone with AVCaptureSession. (AVAudioEngine can't record from one
    /// device while sound plays through another, e.g. Mac mic + AirPods: it fails with error -10868.)
    func start() throws {
        guard !running else { return }
        refreshDevices()
        let chosen = selectedDevice.flatMap(Self.captureDevice(for:)) ?? AVCaptureDevice.default(for: .audio)
        guard let device = chosen else {
            throw EngineError(message: "No microphone found. Plug one in or pick one below.")
        }
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw EngineError(message: "Couldn't open \(device.localizedName). Pick another microphone below.")
        }
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let session = AVCaptureSession()
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw EngineError(message: "\(device.localizedName) can't record right now. Pick another microphone below.")
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()

        _ = sink.take()
        let receiver = CaptureReceiver(sink: sink, scope: scope) { [weak self] db in
            Task { @MainActor in self?.update(db) }
        }
        output.setSampleBufferDelegate(receiver, queue: queue)
        self.receiver = receiver
        self.session = session
        lastAudio = nil
        startedAt = Date()
        queue.async { session.startRunning() }
        running = true
    }

    /// Stops recording and returns the mono samples (at `sampleRate`).
    @discardableResult
    func stop() -> [Float] {
        guard running else { return [] }
        if let session { queue.sync { session.stopRunning() } }
        session = nil
        receiver = nil
        running = false
        level = 0
        decibels = -90
        scope.clear()
        let (samples, rate) = sink.take()
        if rate > 0 { sampleRate = rate }
        return samples
    }

    private func update(_ db: Double) {
        guard running else { return }
        lastAudio = Date()
        let mode = AVCaptureDevice.activeMicrophoneMode
        if mode != micMode { micMode = mode }
        decibels = db
        let target = max(0, min(1, (db + 58) / 44))
        level = target > level ? level * 0.35 + target * 0.65 : level * 0.85 + target * 0.15
    }

    private static func captureDevice(for device: InputDevice) -> AVCaptureDevice? {
        if let match = AVCaptureDevice(uniqueID: device.uid) { return match }   // same UID as Core Audio
        return AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified)
            .devices.first { $0.localizedName == device.name }
    }
}

/// Receives mic buffers on the capture queue and stores them as mono float samples.
final class CaptureReceiver: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let sink: SampleSink
    private let scope: ScopeBuffer
    private let report: @Sendable (Double) -> Void

    init(sink: SampleSink, scope: ScopeBuffer, report: @escaping @Sendable (Double) -> Void) {
        self.sink = sink
        self.scope = scope
        self.report = report
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { return }
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0 else { return }
        var needed = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: &needed, bufferListOut: nil, bufferListSize: 0,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil)
        guard needed > 0 else { return }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: needed, alignment: 16)
        defer { raw.deallocate() }
        let list = raw.assumingMemoryBound(to: AudioBufferList.self)
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: list, bufferListSize: needed,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &block) == noErr else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard let first = buffers.first, let data = first.mData else { return }
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let interleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        let channels = interleaved ? max(1, Int(asbd.mChannelsPerFrame)) : 1
        let bytes = Int(asbd.mBitsPerChannel / 8)
        guard bytes > 0, Int(first.mDataByteSize) >= frames * channels * bytes else { return }
        var mono = [Float](repeating: 0, count: frames)
        if isFloat && asbd.mBitsPerChannel == 32 {
            let src = data.assumingMemoryBound(to: Float.self)
            for i in 0..<frames { mono[i] = src[i * channels] }
        } else if !isFloat && asbd.mBitsPerChannel == 16 {
            let src = data.assumingMemoryBound(to: Int16.self)
            for i in 0..<frames { mono[i] = Float(src[i * channels]) / 32_768 }
        } else if !isFloat && asbd.mBitsPerChannel == 32 {
            let src = data.assumingMemoryBound(to: Int32.self)
            for i in 0..<frames { mono[i] = Float(src[i * channels]) / 2_147_483_648 }
        } else {
            return
        }
        mono.withUnsafeBufferPointer { ptr in
            sink.append(ptr.baseAddress!, count: frames, rate: asbd.mSampleRate)
            scope.write(ptr.baseAddress!, count: frames, rate: asbd.mSampleRate)
            report(levelDB(ptr.baseAddress!, frames))
        }
    }
}

// MARK: - Playback

/// Plays streamed chunks back to back, or a whole file, and reports the output level.
@MainActor @Observable
final class StreamPlayer {
    var level: Double = 0
    private(set) var playing = false
    private(set) var currentURL: URL?

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let node = AVAudioPlayerNode()
    @ObservationIgnored let scope = ScopeBuffer()
    @ObservationIgnored let format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1)!
    @ObservationIgnored private var configured = false
    @ObservationIgnored private var pending = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var streamOpen = false
    @ObservationIgnored var muted = false {
        didSet { engine.mainMixerNode.outputVolume = muted ? 0 : 1 }
    }

    private func ensureRunning() throws {
        if !configured {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil,
                                            block: Self.levelTap(scope: scope) { [weak self] db in
                                                Task { @MainActor in self?.update(db) }
                                            })
            configured = true
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    func stop() {
        generation += 1
        if configured { node.stop() }
        pending = 0
        streamOpen = false
        playing = false
        currentURL = nil
        level = 0
        scope.clear()
    }

    /// Start of a streamed line: chunks follow with `enqueue`, then `endStream`.
    func beginStream() {
        stop()
        streamOpen = true
        playing = true
    }

    func endStream() {
        streamOpen = false
        if pending <= 0 { playing = false; level = 0 }
    }

    func enqueue(_ samples: [Float]) {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        schedule(buffer)
    }

    func play(url: URL) {
        stop()
        do {
            let file = try AVAudioFile(forReading: url)
            guard let buffer = try Self.read(file, as: format) else { return }
            playing = true
            currentURL = url
            schedule(buffer)
        } catch {
            playing = false
        }
    }

    func play(wavData: Data) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vc-preview-\(UUID().uuidString).wav")
        guard (try? wavData.write(to: url)) != nil else { return }
        play(url: url)
    }

    private func schedule(_ buffer: AVAudioPCMBuffer) {
        do { try ensureRunning() } catch { return }
        pending += 1
        let gen = generation
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack,
                            completionHandler: Self.completion { [weak self] in
                                Task { @MainActor in self?.played(gen) }
                            })
        if !node.isPlaying { node.play() }
        playing = true
    }

    private func played(_ gen: Int) {
        guard gen == generation else { return }
        pending -= 1
        if pending <= 0 && !streamOpen {
            playing = false
            currentURL = nil
            level = 0
        }
    }

    private func update(_ db: Double) {
        let target = playing ? max(0, min(1, (db + 50) / 40)) : 0
        level = target > level ? level * 0.4 + target * 0.6 : level * 0.86 + target * 0.14
    }

    nonisolated private static func levelTap(scope: ScopeBuffer, _ report: @escaping @Sendable (Double) -> Void) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let data = buffer.floatChannelData else { return }
            scope.write(data[0], count: Int(buffer.frameLength), rate: buffer.format.sampleRate)
            report(levelDB(data[0], Int(buffer.frameLength)))
        }
    }

    nonisolated private static func completion(_ done: @escaping @Sendable () -> Void) -> @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void {
        { (_: AVAudioPlayerNodeCompletionCallbackType) in done() }
    }

    /// Reads a whole file into one buffer in the player's format (22.05 kHz mono float).
    nonisolated private static func read(_ file: AVAudioFile, as format: AVAudioFormat) throws -> AVAudioPCMBuffer? {
        let source = file.processingFormat
        guard let raw = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(file.length)) else { return nil }
        try file.read(into: raw)
        if source.sampleRate == format.sampleRate && source.channelCount == 1 { return raw }
        guard let converter = AVAudioConverter(from: source, to: format) else { return nil }
        let capacity = AVAudioFrameCount(Double(raw.frameLength) * format.sampleRate / source.sampleRate) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return raw
        }
        if let error { throw error }
        return out
    }
}

// MARK: - WAV

enum WAV {
    /// 16-bit PCM mono WAV.
    static func encode(_ samples: [Float], sampleRate: Int) -> Data {
        var data = Data()
        func ascii(_ s: String) { data.append(s.data(using: .ascii)!) }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = samples.count * 2
        ascii("RIFF"); u32(UInt32(36 + bytes)); ascii("WAVE")
        ascii("fmt "); u32(16); u16(1); u16(1); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        ascii("data"); u32(UInt32(bytes))
        var pcm = [Int16](repeating: 0, count: samples.count)
        for i in samples.indices { pcm[i] = Int16(max(-1, min(1, samples[i])) * 32_767) }
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}
