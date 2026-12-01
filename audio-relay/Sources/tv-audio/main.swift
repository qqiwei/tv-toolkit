import AVFoundation
import CoreAudio
import Darwin
import Foundation
import os

// MARK: - 协议常量

private let magic: UInt16 = 0xBB7A
private let version: UInt8 = 1
private let typeAudio: UInt8 = 1
private let typePing: UInt8 = 2
private let typePong: UInt8 = 3
private let typeControl: UInt8 = 4

private let cmdFlush: UInt8 = 1
private let cmdPause: UInt8 = 2
private let cmdPlay: UInt8 = 3

// MARK: - 小工具

private struct Reader {
    let bytes: [UInt8]
    var i = 0

    mutating func u8() -> UInt8 {
        guard i < bytes.count else { return 0 }
        defer { i += 1 }
        return bytes[i]
    }

    mutating func u16() -> UInt16 {
        guard i + 2 <= bytes.count else { return 0 }
        defer { i += 2 }
        return (UInt16(bytes[i]) << 8) | UInt16(bytes[i + 1])
    }

    mutating func u32() -> UInt32 {
        guard i + 4 <= bytes.count else { return 0 }
        defer { i += 4 }
        return (UInt32(bytes[i]) << 24) | (UInt32(bytes[i + 1]) << 16)
            | (UInt32(bytes[i + 2]) << 8) | UInt32(bytes[i + 3])
    }

    mutating func u64() -> UInt64 {
        guard i + 8 <= bytes.count else { return 0 }
        defer { i += 8 }
        var value: UInt64 = 0
        for k in 0..<8 { value = (value << 8) | UInt64(bytes[i + k]) }
        return value
    }
}

private func be16(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xff)] }
private func be32(_ value: UInt32) -> [UInt8] {
    [UInt8((value >> 24) & 0xff), UInt8((value >> 16) & 0xff), UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
}
private func be64(_ value: UInt64) -> [UInt8] {
    (0..<8).map { UInt8((value >> (56 - 8 * $0)) & 0xff) }
}

private func nowMicros() -> UInt64 { DispatchTime.now().uptimeNanoseconds / 1000 }

private func defaultOutputDevice() -> (name: String, uid: String)? {
    var deviceID = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    let status = AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
    )
    guard status == noErr, deviceID != 0 else { return nil }

    var nameRef: Unmanaged<CFString>?
    var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    var nameAddress = AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertyName,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    AudioObjectGetPropertyData(deviceID, &nameAddress, 0, nil, &nameSize, &nameRef)
    let name = nameRef?.takeRetainedValue() as String? ?? "?"
    return (name, "\(deviceID)")
}

// MARK: - 音频输出（环形缓冲 + 实时渲染）

final class AudioOut {

    private struct State {
        var read = 0                 // 单调帧号
        var write = 0
        var baseSample: Int64 = -1   // read 位置对应的流采样序号
        var started = false
        var paused = false
        var session: UInt32 = 0
        var packets: UInt64 = 0
        var underruns: UInt64 = 0
        var droppedFrames: UInt64 = 0
        var starving = false
    }

    private let lock = OSAllocatedUnfairLock(uncheckedState: State())
    private let capacityFrames: Int
    private let storage: UnsafeMutablePointer<Float>

    private var engine: AVAudioEngine?
    private var node: AVAudioSourceNode?
    private var rate: Int = 48_000
    private var channels: Int = 2
    private var prebufferFrames: Int = 4_320
    private var maxPadFrames: Int = 24_000
    private var extraLatencyFrames: Int = 0
    private var latencyFrames: Int = 0
    private var volume: Float = 1

    init(prebufferMs: Int, volume: Float) {
        self.prebufferFrames = 48_000 * max(0, prebufferMs) / 1000
        self.capacityFrames = 48_000 * 2  // 2 秒，够任何抖动
        self.storage = UnsafeMutablePointer<Float>.allocate(capacity: capacityFrames * 8)
        self.storage.initialize(repeating: 0, count: capacityFrames * 8)
        self.volume = volume
    }

    deinit {
        engine?.stop()
        storage.deinitialize(count: capacityFrames * 8)
        storage.deallocate()
    }

    var outputLatencyMs: Double {
        guard let engine else { return 0 }
        return engine.outputNode.presentationLatency * 1000
    }

    var bufferMs: Int {
        lock.withLockUnchecked { st in
            guard st.baseSample >= 0, rate > 0 else { return 0 }
            return (st.write - st.read) * 1000 / rate
        }
    }

    func setExtraLatency(ms: Int) {
        extraLatencyFrames = ms * rate / 1000
        refreshLatency()
    }

    private func refreshLatency() {
        guard let engine else { return }
        let device = engine.outputNode.presentationLatency
        latencyFrames = max(0, Int(device * Double(rate)) + extraLatencyFrames)
    }

    private var loggedRenderFrames = false
    private var startFailures = 0
    private var tickDebug = 0

    /// AVAudioEngine 在某些设备（尤其蓝牙切换后）启动会失败，交给主线程重试并打印原因。
    func startEngine() {
        DispatchQueue.main.async { [weak self] in
            self?.startEngineOnMain()
        }
    }

    private func startEngineOnMain() {
        guard let engine else { return }
        let state = lock.withLockUnchecked { st in
            (st.started, st.paused, st.starving, st.baseSample >= 0, st.write - st.read)
        }
        if engine.isRunning {
            if !state.0 {
                engine.pause()
            }
            return
        }
        guard state.0, !state.1, state.3, !state.2 else {
            if tickDebug % 5 == 0 {
                print("引擎未启动：started=\(state.0) paused=\(state.1) starving=\(state.2) base=\(state.3) buf=\(state.4)")
            }
            tickDebug += 1
            return
        }
        // 引擎启动（尤其蓝牙）可能要几百毫秒，这期间缓冲会堆积；
        // 起播前丢掉多余的旧数据，只留预缓冲，避免一上来就多几百毫秒延迟。
        lock.withLockUnchecked { st in
            let excess = (st.write - st.read) - prebufferFrames
            if excess > 0 {
                st.read += excess
                st.baseSample += Int64(excess)
            }
        }
        do {
            try engine.start()
            startFailures = 0
            print("音频引擎已启动")
            refreshLatency()
        } catch {
            startFailures += 1
            if startFailures <= 5 {
                print("音频引擎启动失败（第 \(startFailures) 次）：\(error)")
            }
        }
    }

    /// 每秒检查一次：该出声但引擎没跑（设备切换、启动失败）就重试；
    /// 缓冲因为系统卡顿长得太大时，丢一点旧数据把延迟拉回来。
    func watchdog() {
        startEngineOnMain()
        guard let engine, engine.isRunning else { return }
        refreshLatency()
        lock.withLockUnchecked { st in
            let buffered = st.write - st.read
            let limit = max(prebufferFrames * 3, rate / 4)   // 约 250~300ms
            if buffered > limit {
                let keep = max(prebufferFrames, rate / 10)
                // 每次只丢 40ms，慢慢收敛，避免一次跳一大段声音
                let drop = min(buffered - keep, rate / 25)
                if drop > 0 {
                    st.read += drop
                    st.baseSample += Int64(drop)
                    print("缓冲过长（\(buffered * 1000 / max(1, rate))ms），丢掉 \(drop * 1000 / max(1, rate))ms")
                }
            }
        }
    }

    private func rebuild(rate newRate: Int, channels newChannels: Int) {
        engine?.stop()
        engine = nil
        node = nil
        rate = newRate
        channels = newChannels
        prebufferFrames = newRate * 90 / 1000
        maxPadFrames = newRate / 2

        guard let format = AVAudioFormat(
            standardFormatWithSampleRate: Double(newRate),
            channels: AVAudioChannelCount(newChannels)
        ) else {
            FileHandle.standardError.write(Data("无法创建 \(newRate)Hz/\(newChannels)ch 的音频格式\n".utf8))
            return
        }
        let newEngine = AVAudioEngine()
        let newValue = volume
        let source = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, abl -> OSStatus in
            guard let self else { return noErr }
            self.render(frames: Int(frameCount), abl: abl)
            return noErr
        }
        newEngine.attach(source)
        newEngine.connect(source, to: newEngine.mainMixerNode, format: format)
        newEngine.mainMixerNode.outputVolume = newValue
        newEngine.prepare()
        engine = newEngine
        node = source
        refreshLatency()
    }

    func setVolume(_ value: Float) {
        volume = max(0, min(1, value))
        engine?.mainMixerNode.outputVolume = volume
    }

    /// 新会话（起播/seek/换清晰度）：只清缓冲，不重启引擎。
    /// 引擎重启在蓝牙/老设备上可能要几百毫秒，期间写入的音频会全砸进缓冲。
    func reset(session: UInt32) {
        lock.withLockUnchecked { st in
            st.read = 0
            st.write = 0
            st.baseSample = -1
            st.started = false
            st.paused = false
            st.starving = true
            st.session = session
        }
    }

    /// 暂停：引擎继续跑（输出静音），播放头冻结；继续后由第一个新包重新定基。
    func pause() {
        lock.withLockUnchecked {
            $0.paused = true
            $0.starving = true
        }
    }

    func resume() {
        lock.withLockUnchecked { $0.paused = false }
        if engine?.isRunning == false { try? engine?.start() }
    }

    /// 追加一段 PCM（Float32 交织），按流采样序号对齐。
    func append(sampleIndex: Int64, rate newRate: Int, channels newChannels: Int, samples: [Float]) {
        if newRate != rate || newChannels != channels || engine == nil {
            rebuild(rate: newRate, channels: newChannels)
        }
        let frames = samples.count / max(1, newChannels)
        guard frames > 0 else { return }

        var shouldStart = false
        lock.withLockUnchecked { st in
            st.packets += 1
            if st.baseSample < 0 { st.baseSample = sampleIndex }
            if st.starving {
                // 欠载/暂停后：直接对齐到最新包，不补一大段静音
                st.read = st.write
                st.baseSample = sampleIndex
                st.starving = false
            }
            let expected = st.baseSample + Int64(st.write - st.read)
            var skip = 0
            if sampleIndex + Int64(frames) <= expected {
                return  // 迟到的旧包
            }
            if sampleIndex < expected {
                skip = Int(expected - sampleIndex)
            } else if sampleIndex > expected {
                let pad = Int(sampleIndex - expected)
                if pad > maxPadFrames {
                    // 落后太多（暂停/切换过）：直接跳到新位置
                    st.read = st.write
                    st.baseSample = sampleIndex
                } else {
                    appendSilence(pad, state: &st)
                }
            }
            let copyFrames = frames - skip
            guard copyFrames > 0 else { return }
            appendSamples(samples, fromFrame: skip, frames: copyFrames, state: &st)
            if !st.started && !st.paused && st.write - st.read >= prebufferFrames {
                st.started = true
                shouldStart = true
            }
        }
        if shouldStart {
            startEngine()
        }
    }

    private func appendSilence(_ frames: Int, state: inout State) {
        let available = capacityFrames - (state.write - state.read)
        let count = min(frames, available)
        guard count > 0 else { return }
        for ch in 0..<channels {
            let base = ch * capacityFrames
            var written = 0
            while written < count {
                let frame = (state.write + written) % capacityFrames
                let chunk = min(count - written, capacityFrames - frame)
                storage.advanced(by: base + frame).update(repeating: 0, count: chunk)
                written += chunk
            }
        }
        state.write += count
        if count < frames { state.droppedFrames += UInt64(frames - count) }
    }

    private func appendSamples(_ samples: [Float], fromFrame: Int, frames: Int, state: inout State) {
        let available = capacityFrames - (state.write - state.read)
        let count = min(frames, available)
        guard count > 0 else {
            state.droppedFrames += UInt64(frames)
            return
        }
        // 接收端内部按“每声道一段”存，输出格式是非交织 Float32
        for ch in 0..<channels {
            let base = ch * capacityFrames
            var written = 0
            while written < count {
                let frame = (state.write + written) % capacityFrames
                let chunk = min(count - written, capacityFrames - frame)
                for k in 0..<chunk {
                    storage[base + frame + k] = samples[(fromFrame + written + k) * channels + ch]
                }
                written += chunk
            }
        }
        state.write += count
        if count < frames { state.droppedFrames += UInt64(frames - count) }
    }

    private func render(frames: Int, abl: UnsafeMutablePointer<AudioBufferList>) {
        let list = UnsafeMutableAudioBufferListPointer(abl)
        let channelCount = min(channels, list.count)
        if !loggedRenderFrames {
            loggedRenderFrames = true
            print("音频回调：\(frames) 帧 × \(channelCount) 声道 @ \(rate)Hz")
        }

        var copied = 0
        lock.withLockUnchecked { st in
            guard st.baseSample >= 0 else { return }
            let available = st.write - st.read
            let take = min(available, frames)
            if take > 0 {
                for ch in 0..<channelCount {
                    guard let raw = list[ch].mData else { continue }
                    copyChannel(ch, from: st.read, frames: take, to: raw.assumingMemoryBound(to: Float.self))
                }
                st.read += take
                st.baseSample += Int64(take)
                copied = take
            }
            if take < frames {
                // 欠载：输出静音，并且**不推进**播放头（音频没真正播出去）。
                // 等下一个包到了直接重定基，避免时间轴越滑越远。
                st.underruns += 1
                st.starving = true
            }
        }
        if copied < frames {
            for ch in 0..<channelCount {
                guard let raw = list[ch].mData else { continue }
                memset(raw.assumingMemoryBound(to: Float.self).advanced(by: copied), 0,
                       (frames - copied) * MemoryLayout<Float>.size)
            }
        }
    }

    private func copyChannel(
        _ channel: Int, from frame: Int, frames: Int, to out: UnsafeMutablePointer<Float>
    ) {
        let base = channel * capacityFrames
        let start = frame % capacityFrames
        let first = min(frames, capacityFrames - start)
        out.update(from: storage.advanced(by: base + start), count: first)
        if frames > first {
            out.advanced(by: first).update(from: storage.advanced(by: base), count: frames - first)
        }
    }

    struct Position {
        var playedSamples: Int64
        var sampleRate: Int
        var playing: Bool
        var bufferMs: Int
        var underruns: UInt64
        var packets: UInt64
    }

    func position() -> Position {
        let playingNow = engine?.isRunning == true
        return lock.withLockUnchecked { st in
            guard st.baseSample >= 0 else {
                return Position(playedSamples: -1, sampleRate: rate, playing: false,
                                bufferMs: 0, underruns: st.underruns, packets: st.packets)
            }
            let played = st.baseSample - Int64(latencyFrames)
            return Position(
                playedSamples: max(0, played),
                sampleRate: rate,
                playing: st.started && !st.paused && !st.starving && playingNow,
                bufferMs: (st.write - st.read) * 1000 / max(1, rate),
                underruns: st.underruns,
                packets: st.packets
            )
        }
    }
}

// MARK: - 网络接收

final class Receiver {

    private let audio: AudioOut
    private let audioPort: UInt16
    private let discoveryPort: UInt16
    private let prebufferMs: Int
    private let verbose: Bool
    private let name: String

    private var audioFD: Int32 = -1
    private var discoveryFD: Int32 = -1
    private var running = true
    private var lastSession: UInt32 = 0
    private var lastPacketAt = Date.distantPast

    init(audio: AudioOut, audioPort: UInt16, discoveryPort: UInt16, prebufferMs: Int, verbose: Bool) {
        self.audio = audio
        self.audioPort = audioPort
        self.discoveryPort = discoveryPort
        self.prebufferMs = prebufferMs
        self.verbose = verbose
        self.name = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
    }

    func start() {
        audioFD = bindUDP(port: audioPort)
        discoveryFD = bindUDP(port: discoveryPort)
        guard audioFD >= 0 else {
            FileHandle.standardError.write(Data("无法监听 UDP \(audioPort)\n".utf8))
            exit(1)
        }
        if discoveryFD >= 0 {
            Thread.detachNewThread { [weak self] in self?.discoveryLoop() }
        }
        Thread.detachNewThread { [weak self] in self?.audioLoop() }
        if verbose {
            print("接收端就绪：\(name)  音频端口 \(audioPort)  发现端口 \(discoveryPort)")
        }
    }

    func stop() { running = false }

    // ---- socket ----

    private func bindUDP(port: UInt16) -> Int32 {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return -1 }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = INADDR_ANY
        let rc = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 {
            close(fd)
            return -1
        }
        return fd
    }

    private func send(_ bytes: [UInt8], to address: sockaddr_storage) {
        var addr = address
        let length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let sent = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(audioFD, bytes, bytes.count, 0, $0, length)
            }
        }
        if sent < 0, verbose {
            print("发送 PONG 失败：errno=\(errno)")
        }
    }

    // ---- 发现 ----

    private func discoveryLoop() {
        var buffer = [UInt8](repeating: 0, count: 512)
        while running {
            var peer = sockaddr_storage()
            var peerLength = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let count = withUnsafeMutablePointer(to: &peer) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(discoveryFD, &buffer, buffer.count, 0, $0, &peerLength)
                }
            }
            guard count > 0 else { continue }
            let text = String(decoding: buffer[0..<count], as: UTF8.self)
            guard text.hasPrefix("BBLL-AUDIO?") else { continue }
            let reply = "BBLL-AUDIO!\(audioPort)|\(name)"
            var addr = peer
            _ = withUnsafePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(discoveryFD, Array(reply.utf8), reply.utf8.count, 0, $0, peerLength)
                }
            }
            if verbose { print("收到发现请求：\(text)") }
        }
    }

    // ---- 音频 ----

    private func audioLoop() {
        var buffer = [UInt8](repeating: 0, count: 8192)
        while running {
            var peer = sockaddr_storage()
            var peerLength = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let count = withUnsafeMutablePointer(to: &peer) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(audioFD, &buffer, buffer.count, 0, $0, &peerLength)
                }
            }
            guard count >= 16 else { continue }
            handle(Array(buffer[0..<count]), from: peer)
        }
    }

    private func handle(_ packet: [UInt8], from peer: sockaddr_storage) {
        var reader = Reader(bytes: packet)
        guard reader.u16() == magic else { return }
        guard reader.u8() == version else { return }
        let type = reader.u8()
        let session = reader.u32()
        _ = reader.u32()  // seq
        _ = reader.u32()  // reserved

        switch type {
        case typeAudio:
            let sampleIndex = Int64(bitPattern: reader.u64())
            let rate = Int(reader.u32())
            let channels = Int(reader.u8())
            let format = reader.u8()
            _ = reader.u16()
            guard rate > 0, (1...8).contains(channels), format == 1 else { return }
            if session != lastSession {
                lastSession = session
                audio.reset(session: session)
                if verbose { print("新会话 \(session)") }
            }
            lastPacketAt = Date()
            let byteCount = packet.count - reader.i
            guard byteCount > 0 else { return }
            var floats = [Float](repeating: 0, count: byteCount / 2)
            for index in 0..<floats.count {
                let lo = UInt16(packet[reader.i + index * 2])
                let hi = UInt16(packet[reader.i + index * 2 + 1])
                floats[index] = Float(Int16(bitPattern: (hi << 8) | lo)) / 32768.0
            }
            audio.append(sampleIndex: sampleIndex, rate: rate, channels: channels, samples: floats)

        case typePing:
            let t0 = reader.u64()
            let t1 = nowMicros()
            let position = audio.position()
            let latencyUs = Int32(clamping: Int(audio.outputLatencyMs * 1000))
            let prebufferUs = Int32(clamping: prebufferMs * 1000)
            var reply: [UInt8] = []
            reply += be16(magic)
            reply += [version, typePong]
            reply += be32(session)
            reply += be32(0)
            reply += be32(0)
            reply += be64(t0)
            reply += be64(t1)
            reply += be64(nowMicros())
            reply += be64(UInt64(bitPattern: position.playedSamples))
            reply += be32(UInt32(clamping: position.sampleRate))
            reply += be32(UInt32(bitPattern: latencyUs))
            reply += be32(UInt32(bitPattern: prebufferUs))
            reply += [position.playing ? 1 : 0, 0, 0, 0]
            send(reply, to: peer)

        case typeControl:
            let command = reader.u8()
            switch command {
            case cmdFlush:
                if session != lastSession {
                    lastSession = session
                    audio.reset(session: session)
                }
            case cmdPause:
                audio.pause()
                if verbose { print("暂停") }
            case cmdPlay:
                audio.resume()
                if verbose { print("继续") }
            default:
                break
            }

        default:
            break
        }
    }
}

// MARK: - 入口

private struct Options {
    var audioPort: UInt16 = 54321
    var discoveryPort: UInt16 = 54320
    var prebufferMs: Int = 90
    var extraLatencyMs: Int = 0
    var volume: Float = 1
    var verbose = false
}

private func parseOptions() -> Options {
    var options = Options()
    var args = Array(CommandLine.arguments.dropFirst())
    while !args.isEmpty {
        let arg = args.removeFirst()
        func value() -> String? { args.isEmpty ? nil : args.removeFirst() }
        switch arg {
        case "--port": options.audioPort = UInt16(value() ?? "") ?? options.audioPort
        case "--discovery-port": options.discoveryPort = UInt16(value() ?? "") ?? options.discoveryPort
        case "--buffer-ms": options.prebufferMs = Int(value() ?? "") ?? options.prebufferMs
        case "--extra-latency-ms": options.extraLatencyMs = Int(value() ?? "") ?? 0
        case "--volume": options.volume = Float(value() ?? "") ?? 1
        case "--verbose", "-v": options.verbose = true
        case "--help", "-h":
            print("""
            tv-audio — 接收 BBLL TV 的音频并输出到本机（可在系统声音里选蓝牙耳机）

            用法：tv-audio [选项]
              --port <n>            音频端口，默认 54321
              --discovery-port <n>  发现端口，默认 54320
              --buffer-ms <n>       预缓冲，默认 90（越小延迟越低，越容易卡）
              --extra-latency-ms <n> 手动补/减输出延迟（可负数）
              --volume <0..1>       音量，默认 1
              --verbose, -v         打印细节
              --help, -h            显示帮助
            """)
            exit(0)
        default:
            break
        }
    }
    return options
}

setvbuf(stdout, nil, _IONBF, 0)
private let options = parseOptions()
if let device = defaultOutputDevice() {
    print("输出设备：\(device.name)")
} else {
    print("输出设备：系统默认（未取到名字）")
}
print("提示：把系统声音输出切到蓝牙耳机，耳机延迟会自动计入。")

let audioOut = AudioOut(prebufferMs: options.prebufferMs, volume: options.volume)
audioOut.setExtraLatency(ms: options.extraLatencyMs)
let receiver = Receiver(
    audio: audioOut,
    audioPort: options.audioPort,
    discoveryPort: options.discoveryPort,
    prebufferMs: options.prebufferMs,
    verbose: options.verbose
)
receiver.start()

// 每秒刷新一次设备延迟，并打印状态
var tick = 0
let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
    tick += 1
    audioOut.setExtraLatency(ms: options.extraLatencyMs)
    audioOut.watchdog()
    guard options.verbose || tick % 5 == 0 else { return }
    let position = audioOut.position()
    let latency = audioOut.outputLatencyMs
    print(String(
        format: "缓冲 %dms · 设备延迟 %.0fms · %@ · 收包 %llu · 欠载 %llu",
        position.bufferMs,
        latency,
        position.playing ? "播放中" : "等待",
        position.packets,
        position.underruns
    ))
}
RunLoop.current.add(timer, forMode: .common)
RunLoop.current.run()
