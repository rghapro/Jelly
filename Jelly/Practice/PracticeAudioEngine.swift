import AVFoundation
import Foundation
import JellyChartKit
import QuartzCore
import os

public final class PracticeStereoMeter: ObservableObject {
    public private(set) var left: Float = 0.0
    public private(set) var right: Float = 0.0

    // Ballistic attack/decay clamping per display frame (60 Hz), matching PeanutButter's StereoMeterModel
    private let maxAscentDelta: Float = 0.25
    private let maxDecayDelta: Float = 0.045

    public init() {}

    @MainActor
    public func update(left newL: Float, right newR: Float, dt: TimeInterval = 1.0 / 60.0) {
        let frames60 = Float(max(0.25, min(4.0, dt * 60.0)))
        let stepAscent = min(1.0, maxAscentDelta * frames60)
        let stepDecay = min(1.0, maxDecayDelta * frames60)
        let clampedL = newL < 0.006 ? 0.0 : newL
        let clampedR = newR < 0.006 ? 0.0 : newR
        let nextL = clampedL > left ? min(clampedL, left + stepAscent) : max(clampedL, left - stepDecay)
        let nextR = clampedR > right ? min(clampedR, right + stepAscent) : max(clampedR, right - stepDecay)
        let finalL: Float = nextL < 0.006 ? 0.0 : nextL
        let finalR: Float = nextR < 0.006 ? 0.0 : nextR
        let changedL = abs(finalL - left) > 0.004 || (finalL == 0 && left != 0)
        let changedR = abs(finalR - right) > 0.004 || (finalR == 0 && right != 0)
        if changedL || changedR {
            objectWillChange.send()
            left = finalL
            right = finalR
        }
    }

    @MainActor
    public func reset() {
        if left != 0 || right != 0 {
            objectWillChange.send()
            left = 0
            right = 0
        }
    }
}

public final class PracticePlayheadClock: ObservableObject {
    @Published public var currentTime: TimeInterval = 0
}

// MARK: - Heap-Allocated Unfair Lock (Swift-Safe for Real-Time Audio)

private final class UnfairLock: @unchecked Sendable {
    private let ptr: UnsafeMutablePointer<os_unfair_lock_s>

    init() {
        ptr = .allocate(capacity: 1)
        ptr.initialize(to: os_unfair_lock_s())
    }

    deinit {
        ptr.deinitialize(count: 1)
        ptr.deallocate()
    }

    @inline(__always) func lock() { os_unfair_lock_lock(ptr) }
    @inline(__always) func unlock() { os_unfair_lock_unlock(ptr) }
    @inline(__always) func tryLock() -> Bool { os_unfair_lock_trylock(ptr) }

    @inline(__always)
    func withLock<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(ptr)
        defer { os_unfair_lock_unlock(ptr) }
        return body()
    }
}

// MARK: - Streaming Ring Buffer (Decoder -> Audio Render Callback)

private final class StreamingStemBuffer: @unchecked Sendable {
    private let file: AVAudioFile
    private let targetFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private let capacity: Int
    private var ringL: [Float]
    private var ringR: [Float]
    private var readIndex: Int = 0
    private var writeIndex: Int = 0
    private var availableFrames: Int = 0
    private var bufferStartFrame: Int64 = 0
    private var loopHeadStartFrame: Int64 = -1
    private var loopHeadCount: Int = 0
    private var loopHeadL: [Float] = []
    private var loopHeadR: [Float] = []
    private let lock = UnfairLock()
    private var isEOF: Bool = false

    let sourceSampleRate: Double
    let targetSampleRate: Double
    let sourceLengthFrames: AVAudioFramePosition

    init(file: AVAudioFile, targetFormat: AVAudioFormat, capacitySeconds: Double = 4.0) {
        self.file = file
        self.targetFormat = targetFormat
        self.sourceSampleRate = file.processingFormat.sampleRate
        self.targetSampleRate = targetFormat.sampleRate
        self.sourceLengthFrames = file.length
        self.capacity = max(8192, Int(targetSampleRate * capacitySeconds))
        self.ringL = [Float](repeating: 0, count: self.capacity)
        self.ringR = [Float](repeating: 0, count: self.capacity)

        if file.processingFormat.sampleRate != targetFormat.sampleRate
            || file.processingFormat.channelCount != targetFormat.channelCount
            || file.processingFormat.isInterleaved != targetFormat.isInterleaved {
            self.converter = AVAudioConverter(from: file.processingFormat, to: targetFormat)
        } else {
            self.converter = nil
        }
    }

    func seekAndPrefill(toTargetFrame targetFrame: Int64, prefillFrames: Int) {
        let ratio = sourceSampleRate / targetSampleRate
        let srcFrame = max(0, min(sourceLengthFrames, AVAudioFramePosition(Double(targetFrame) * ratio)))

        lock.withLock {
            readIndex = 0
            writeIndex = 0
            availableFrames = 0
            bufferStartFrame = targetFrame
            isEOF = (srcFrame >= sourceLengthFrames)
        }

        file.framePosition = srcFrame
        converter?.reset()
        refill(upToFrames: min(capacity - 1024, prefillFrames))
    }

    func refillIfNeeded(currentSongFrame: Int64, lowWaterFrames: Int, targetFillFrames: Int) {
        let (currentAvail, eof, bufEndFrame) = lock.withLock {
            (availableFrames, isEOF, bufferStartFrame + Int64(availableFrames))
        }
        if currentSongFrame > bufEndFrame + Int64(lowWaterFrames / 4) && !eof {
            seekAndPrefill(toTargetFrame: currentSongFrame, prefillFrames: targetFillFrames)
            return
        }
        guard !eof, currentAvail < lowWaterFrames else { return }
        refill(upToFrames: min(capacity - 1024, targetFillFrames))
    }

    private func refill(upToFrames desiredFrames: Int) {
        let chunkSize: AVAudioFrameCount = 4096
        guard let decodeBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkSize) else { return }

        var iterations = 0
        while iterations < 64 {
            iterations += 1
            let (space, currentAvail, eof) = lock.withLock {
                (capacity - availableFrames, availableFrames, isEOF)
            }
            if eof || currentAvail >= desiredFrames || space < Int(chunkSize * 2) {
                break
            }

            decodeBuf.frameLength = 0
            do {
                try file.read(into: decodeBuf, frameCount: chunkSize)
            } catch {
                lock.withLock { isEOF = true }
                break
            }

            if decodeBuf.frameLength == 0 {
                lock.withLock { isEOF = true }
                break
            }

            let outBuffer: AVAudioPCMBuffer
            if let converter {
                let ratio = targetSampleRate / max(1.0, sourceSampleRate)
                let outCap = AVAudioFrameCount(Double(decodeBuf.frameLength) * ratio + 64)
                guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap) else { break }
                var provided = false
                var convError: NSError?
                converter.convert(to: converted, error: &convError) { _, outStatus in
                    if !provided {
                        provided = true
                        outStatus.pointee = .haveData
                        return decodeBuf
                    }
                    outStatus.pointee = .noDataNow
                    return nil
                }
                if convError != nil || converted.frameLength == 0 {
                    lock.withLock { isEOF = true }
                    break
                }
                outBuffer = converted
            } else {
                outBuffer = decodeBuf
            }

            guard let channels = outBuffer.floatChannelData else { break }
            let count = Int(outBuffer.frameLength)
            let chCount = Int(outBuffer.format.channelCount)
            let srcL = channels[0]
            let srcR = chCount > 1 ? channels[1] : channels[0]

            lock.withLock {
                let writable = min(count, capacity - availableFrames)
                for i in 0..<writable {
                    ringL[writeIndex] = srcL[i]
                    ringR[writeIndex] = srcR[i]
                    writeIndex += 1
                    if writeIndex >= capacity { writeIndex = 0 }
                }
                availableFrames += writable
            }
        }
    }

    func clearLoopHead() {
        lock.withLock {
            loopHeadStartFrame = -1
            loopHeadCount = 0
            loopHeadL = []
            loopHeadR = []
        }
    }

    func hasLoopHead(forStartFrame startFrame: Int64) -> Bool {
        lock.withLock {
            loopHeadStartFrame == startFrame && loopHeadCount > 0
        }
    }

    func prepareLoopHead(startFrame: Int64, lengthFrames: Int) {
        guard lengthFrames > 0,
              let tempFile = try? AVAudioFile(forReading: file.url) else {
            clearLoopHead()
            return
        }
        let tempRate = tempFile.processingFormat.sampleRate
        let ratio = tempRate / targetSampleRate
        let srcFrame = max(0, min(tempFile.length, AVAudioFramePosition(Double(startFrame) * ratio)))
        tempFile.framePosition = srcFrame

        let tempConverter: AVAudioConverter?
        if tempFile.processingFormat.sampleRate != targetFormat.sampleRate
            || tempFile.processingFormat.channelCount != targetFormat.channelCount
            || tempFile.processingFormat.isInterleaved != targetFormat.isInterleaved {
            tempConverter = AVAudioConverter(from: tempFile.processingFormat, to: targetFormat)
        } else {
            tempConverter = nil
        }

        var headL: [Float] = []
        var headR: [Float] = []
        headL.reserveCapacity(lengthFrames)
        headR.reserveCapacity(lengthFrames)

        let chunkSize: AVAudioFrameCount = 4096
        guard let decodeBuf = AVAudioPCMBuffer(pcmFormat: tempFile.processingFormat, frameCapacity: chunkSize) else {
            clearLoopHead()
            return
        }

        while headL.count < lengthFrames {
            decodeBuf.frameLength = 0
            do {
                try tempFile.read(into: decodeBuf, frameCount: chunkSize)
            } catch {
                break
            }
            if decodeBuf.frameLength == 0 { break }

            let outBuffer: AVAudioPCMBuffer
            if let tempConverter {
                let convRatio = targetSampleRate / max(1.0, tempRate)
                let outCap = AVAudioFrameCount(Double(decodeBuf.frameLength) * convRatio + 64)
                guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap) else { break }
                var provided = false
                var convError: NSError?
                tempConverter.convert(to: converted, error: &convError) { _, outStatus in
                    if !provided {
                        provided = true
                        outStatus.pointee = .haveData
                        return decodeBuf
                    }
                    outStatus.pointee = .noDataNow
                    return nil
                }
                if convError != nil || converted.frameLength == 0 { break }
                outBuffer = converted
            } else {
                outBuffer = decodeBuf
            }

            guard let channels = outBuffer.floatChannelData else { break }
            let count = min(lengthFrames - headL.count, Int(outBuffer.frameLength))
            let chCount = Int(outBuffer.format.channelCount)
            let srcL = channels[0]
            let srcR = chCount > 1 ? channels[1] : channels[0]
            for i in 0..<count {
                headL.append(srcL[i])
                headR.append(srcR[i])
            }
        }

        lock.withLock {
            loopHeadStartFrame = startFrame
            loopHeadCount = headL.count
            loopHeadL = headL
            loopHeadR = headR
        }
    }

    /// Reads `count` stereo frames aligned to `songFrame` so stems can never drift relative to each other.
    func readFrames(atSongFrame songFrame: Int64, into outL: UnsafeMutablePointer<Float>, outR: UnsafeMutablePointer<Float>, count: Int) {
        for i in 0..<count {
            outL[i] = 0
            outR[i] = 0
        }

        lock.withLock {
            let inHead = loopHeadStartFrame >= 0
                && loopHeadCount > 0
                && songFrame >= loopHeadStartFrame
                && songFrame < loopHeadStartFrame + Int64(loopHeadCount)
            let ringCovers = availableFrames > 0
                && songFrame >= bufferStartFrame
                && songFrame < bufferStartFrame + Int64(availableFrames)

            if inHead && !ringCovers {
                let headOffset = Int(songFrame - loopHeadStartFrame)
                let fromHead = min(count, loopHeadCount - headOffset)
                for i in 0..<fromHead {
                    outL[i] = loopHeadL[headOffset + i]
                    outR[i] = loopHeadR[headOffset + i]
                }
                if fromHead == count {
                    return
                }
                readFromRingLocked(
                    atSongFrame: songFrame + Int64(fromHead),
                    into: outL + fromHead,
                    outR: outR + fromHead,
                    count: count - fromHead
                )
                return
            }

            readFromRingLocked(atSongFrame: songFrame, into: outL, outR: outR, count: count)
        }
    }

    private func readFromRingLocked(atSongFrame songFrame: Int64, into outL: UnsafeMutablePointer<Float>, outR: UnsafeMutablePointer<Float>, count: Int) {
        if songFrame > bufferStartFrame {
            let skip = Int(songFrame - bufferStartFrame)
            if skip >= availableFrames {
                readIndex = writeIndex
                availableFrames = 0
                bufferStartFrame = songFrame
                return
            }
            readIndex = (readIndex + skip) % capacity
            availableFrames -= skip
            bufferStartFrame = songFrame
        }

        let dstOffset: Int
        if songFrame < bufferStartFrame {
            let lead = Int(bufferStartFrame - songFrame)
            if lead >= count { return }
            dstOffset = lead
        } else {
            dstOffset = 0
        }

        let avail = min(count - dstOffset, availableFrames)
        for i in 0..<avail {
            outL[dstOffset + i] = ringL[readIndex]
            outR[dstOffset + i] = ringR[readIndex]
            readIndex += 1
            if readIndex >= capacity { readIndex = 0 }
        }
        availableFrames -= avail
        bufferStartFrame += Int64(avail)
    }
}

// MARK: - Shared Audio Render State

private final class MixerRenderState: @unchecked Sendable {
    let lock = UnfairLock()
    var stems: [StreamingStemBuffer] = []
    var gainL: [Float] = []
    var gainR: [Float] = []
    var currentGainL: [Float] = []
    var currentGainR: [Float] = []
    var peakL: [Float] = []
    var peakR: [Float] = []
    var localPeaksL: [Float] = []
    var localPeaksR: [Float] = []
    var masterGain: Float = 1.0
    var currentMasterGain: Float = 1.0
    var masterPeakL: Float = 0
    var masterPeakR: Float = 0

    var isPlaying: Bool = false
    var currentFrame: Int64 = 0
    var totalFrames: Int64 = 0
    var loopEnabled: Bool = false
    var loopStartFrame: Int64 = 0
    var loopEndFrame: Int64 = 0
    var loopHeadFrames: Int = 0
    var pendingLoopSeekFrame: Int64? = nil
    var resumeAfterLoopSeek: Bool = false
    var reachedSongEnd: Bool = false

    var scratchL = [Float](repeating: 0, count: 4096)
    var scratchR = [Float](repeating: 0, count: 4096)

    func render(frameCount: Int, outL: UnsafeMutablePointer<Float>, outR: UnsafeMutablePointer<Float>) {
        if frameCount > scratchL.count {
            scratchL = [Float](repeating: 0, count: frameCount)
            scratchR = [Float](repeating: 0, count: frameCount)
        }

        for i in 0..<frameCount {
            outL[i] = 0
            outR[i] = 0
        }

        // Lock only for nanosecond scalar/pointer reads; never drop a buffer to silence.
        lock.lock()
        let playing = isPlaying
        let stemCount = stems.count
        let mTargetGain = masterGain
        let curFrame = currentFrame
        let totFrames = totalFrames
        let loopOn = loopEnabled
        let lStart = loopStartFrame
        let lEnd = loopEndFrame
        let lHeadFrames = loopHeadFrames

        if !playing || stemCount == 0 {
            lock.unlock()
            return
        }

        let effectiveLoopEnd = (totFrames > 0) ? min(lEnd, totFrames) : lEnd
        let isLoopValid = loopOn && effectiveLoopEnd > lStart + 100

        enum RenderMode {
            case full(startFrame: Int64, nextFrame: Int64, scheduleHeadTailSeek: Int64?)
            case split(firstStart: Int64, firstCount: Int, secondStart: Int64, secondCount: Int, nextFrame: Int64, scheduleHeadTailSeek: Int64?)
            case partialAndPause(startFrame: Int64, renderCount: Int)
        }

        let mode: RenderMode
        if isLoopValid && curFrame >= effectiveLoopEnd {
            let allReady = stems.allSatisfy { $0.hasLoopHead(forStartFrame: lStart) }
            if allReady {
                let tailFrame = lStart + Int64(min(lHeadFrames, Int(effectiveLoopEnd - lStart)))
                mode = .full(
                    startFrame: lStart,
                    nextFrame: lStart + Int64(frameCount),
                    scheduleHeadTailSeek: (pendingLoopSeekFrame == nil) ? tailFrame : nil
                )
            } else {
                isPlaying = false
                currentFrame = lStart
                pendingLoopSeekFrame = lStart
                resumeAfterLoopSeek = true
                lock.unlock()
                return
            }
        } else if isLoopValid && curFrame < effectiveLoopEnd && curFrame + Int64(frameCount) > effectiveLoopEnd {
            let firstPart = Int(effectiveLoopEnd - curFrame)
            let secondPart = frameCount - firstPart
            let allReady = stems.allSatisfy { $0.hasLoopHead(forStartFrame: lStart) }
            if allReady {
                let tailFrame = lStart + Int64(min(lHeadFrames, Int(effectiveLoopEnd - lStart)))
                mode = .split(
                    firstStart: curFrame,
                    firstCount: firstPart,
                    secondStart: lStart,
                    secondCount: secondPart,
                    nextFrame: lStart + Int64(secondPart),
                    scheduleHeadTailSeek: (pendingLoopSeekFrame == nil) ? tailFrame : nil
                )
            } else {
                mode = .partialAndPause(startFrame: curFrame, renderCount: firstPart)
            }
        } else {
            if totFrames > 0, curFrame >= totFrames {
                isPlaying = false
                reachedSongEnd = true
                lock.unlock()
                return
            }
            mode = .full(startFrame: curFrame, nextFrame: curFrame + Int64(frameCount), scheduleHeadTailSeek: nil)
        }
        lock.unlock()

        let activeFrames: Int
        switch mode {
        case .full, .split:
            activeFrames = frameCount
        case .partialAndPause(_, let renderCount):
            activeFrames = renderCount
        }
        let invCount = activeFrames > 0 ? (1.0 / Float(activeFrames)) : 1.0

        scratchL.withUnsafeMutableBufferPointer { bufLPtr in
            scratchR.withUnsafeMutableBufferPointer { bufRPtr in
                guard let sL = bufLPtr.baseAddress, let sR = bufRPtr.baseAddress else { return }

                for idx in 0..<stemCount {
                    switch mode {
                    case .full(let startFrame, _, _):
                        stems[idx].readFrames(atSongFrame: startFrame, into: sL, outR: sR, count: frameCount)
                    case .split(let firstStart, let firstCount, let secondStart, let secondCount, _, _):
                        stems[idx].readFrames(atSongFrame: firstStart, into: sL, outR: sR, count: firstCount)
                        stems[idx].readFrames(atSongFrame: secondStart, into: sL + firstCount, outR: sR + firstCount, count: secondCount)
                    case .partialAndPause(let startFrame, let renderCount):
                        stems[idx].readFrames(atSongFrame: startFrame, into: sL, outR: sR, count: renderCount)
                    }

                    let startGL = currentGainL[idx]
                    let startGR = currentGainR[idx]
                    let endGL = gainL[idx]
                    let endGR = gainR[idx]
                    if startGL <= 0.0001 && endGL <= 0.0001 && startGR <= 0.0001 && endGR <= 0.0001 {
                        localPeaksL[idx] = 0
                        localPeaksR[idx] = 0
                        currentGainL[idx] = endGL
                        currentGainR[idx] = endGR
                        continue
                    }

                    let stepGL = (endGL - startGL) * invCount
                    let stepGR = (endGR - startGR) * invCount
                    var gL = startGL
                    var gR = startGR
                    var pL: Float = 0
                    var pR: Float = 0
                    for i in 0..<activeFrames {
                        gL += stepGL
                        gR += stepGR
                        let vL = sL[i] * gL
                        let vR = sR[i] * gR
                        outL[i] += vL
                        outR[i] += vR
                        let aL = vL < 0 ? -vL : vL
                        let aR = vR < 0 ? -vR : vR
                        if aL > pL { pL = aL }
                        if aR > pR { pR = aR }
                    }
                    currentGainL[idx] = endGL
                    currentGainR[idx] = endGR
                    localPeaksL[idx] = min(1, pL)
                    localPeaksR[idx] = min(1, pR)
                }
            }
        }

        if case .split(_, let firstCount, _, let secondCount, _, _) = mode {
            let fadeOut = min(32, firstCount)
            if fadeOut > 0 {
                let denom = Float(fadeOut)
                for k in 0..<fadeOut {
                    let idx = firstCount - fadeOut + k
                    let w = Float(fadeOut - 1 - k) / denom
                    outL[idx] *= w
                    outR[idx] *= w
                }
            }
            let fadeIn = min(32, secondCount)
            if fadeIn > 0 {
                let denom = Float(fadeIn)
                for k in 0..<fadeIn {
                    let idx = firstCount + k
                    let w = Float(k + 1) / denom
                    outL[idx] *= w
                    outR[idx] *= w
                }
            }
        }

        let startMG = currentMasterGain
        let stepMG = (mTargetGain - startMG) * invCount
        var mG = startMG
        var mPeakL: Float = 0
        var mPeakR: Float = 0
        for i in 0..<frameCount {
            mG += stepMG
            var l = outL[i] * mG
            var r = outR[i] * mG
            if l > 0.95 { l = 0.95 + 0.05 * tanhf((l - 0.95) / 0.05) } else if l < -0.95 { l = -0.95 - 0.05 * tanhf((-l - 0.95) / 0.05) }
            if r > 0.95 { r = 0.95 + 0.05 * tanhf((r - 0.95) / 0.05) } else if r < -0.95 { r = -0.95 - 0.05 * tanhf((-r - 0.95) / 0.05) }
            outL[i] = l
            outR[i] = r
            let aL = l < 0 ? -l : l
            let aR = r < 0 ? -r : r
            if aL > mPeakL { mPeakL = aL }
            if aR > mPeakR { mPeakR = aR }
        }
        currentMasterGain = mTargetGain

        lock.lock()
        for idx in 0..<min(stemCount, peakL.count) {
            if localPeaksL[idx] > peakL[idx] { peakL[idx] = localPeaksL[idx] }
            if localPeaksR[idx] > peakR[idx] { peakR[idx] = localPeaksR[idx] }
        }
        let clampedML = min(1, mPeakL)
        let clampedMR = min(1, mPeakR)
        if clampedML > masterPeakL { masterPeakL = clampedML }
        if clampedMR > masterPeakR { masterPeakR = clampedMR }
        switch mode {
        case .full(_, let nextFrame, let tailSeek):
            if isPlaying {
                currentFrame = nextFrame
            }
            if let tailSeek, pendingLoopSeekFrame == nil {
                pendingLoopSeekFrame = tailSeek
            }
        case .split(_, _, _, _, let nextFrame, let tailSeek):
            if isPlaying {
                currentFrame = nextFrame
            }
            if let tailSeek, pendingLoopSeekFrame == nil {
                pendingLoopSeekFrame = tailSeek
            }
        case .partialAndPause:
            isPlaying = false
            currentFrame = lStart
            pendingLoopSeekFrame = lStart
            resumeAfterLoopSeek = true
        }
        lock.unlock()
    }
}

// MARK: - PracticeAudioEngine

@MainActor
public final class PracticeAudioEngine: ObservableObject {
    public struct LoadedStem: Identifiable {
        public let descriptor: PracticeStemDescriptor
        public var id: String { descriptor.id }
        fileprivate let buffer: StreamingStemBuffer
        public let meter = PracticeStereoMeter()
    }

    @Published public private(set) var stems: [LoadedStem] = []
    @Published public private(set) var mixState = PracticeSongMixState()
    @Published public private(set) var isPlaying: Bool = false
    public private(set) var currentTime: TimeInterval = 0 {
        didSet {
            if abs(playhead.currentTime - currentTime) > 0.03 || (currentTime == 0 && playhead.currentTime != 0) {
                playhead.currentTime = currentTime
            }
        }
    }
    public let playhead = PracticePlayheadClock()
    @Published public private(set) var duration: TimeInterval = 0
    @Published public private(set) var isLoopingSection: Bool = false
    @Published public private(set) var activeLoopSection: ArrangementSectionRef? = nil
    @Published public private(set) var loadedSongManifest: PracticeSongManifest? = nil
    @Published public private(set) var loadedSetlistId: UUID? = nil

    public let masterMeter = PracticeStereoMeter()

    /// Callback invoked on playback / seek updates: `(currentTime, isPlaying)`.
    public var onPlaybackUpdate: ((TimeInterval, Bool) -> Void)?

    private let engine = AVAudioEngine()
    private let timePitch = AVAudioUnitTimePitch()
    private var sourceNode: AVAudioSourceNode?
    private let renderState = MixerRenderState()
    private let decoderQueue = DispatchQueue(label: "jelly.practice.decoder", qos: .userInitiated)
    private var decoderTimer: DispatchSourceTimer?
    private var displayLink: CADisplayLink?
    private var lastDisplayTimestamp: CFTimeInterval = 0
    private var displayTickCount: Int = 0
    private var audioSessionConfigured = false
    private let seekGenLock = UnfairLock()
    private var seekGeneration: Int = 0
    private var loopGeneration: Int = 0

    private var sampleRate: Double = 44100.0
    private var renderFormat: AVAudioFormat = AVAudioFormat(standardFormatWithSampleRate: 44100.0, channels: 2)!
    private var sections: [ArrangementSectionRef] = []
    private var smoothedStemPeakL: [Float] = []
    private var smoothedStemPeakR: [Float] = []
    private var smoothedMasterPeakL: Float = 0
    private var smoothedMasterPeakR: Float = 0

    public init() {
        configureGraph()
    }

    deinit {
        displayLink?.invalidate()
        decoderTimer?.cancel()
        engine.stop()
    }

    private func configureGraph() {
        let hwRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        self.sampleRate = hwRate > 0 ? hwRate : 44100.0
        self.renderFormat = AVAudioFormat(standardFormatWithSampleRate: self.sampleRate, channels: 2)!

        let state = self.renderState
        let src = AVAudioSourceNode(format: renderFormat) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2,
                  let outL = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let outR = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            state.render(frameCount: Int(frameCount), outL: outL, outR: outR)
            return noErr
        }
        self.sourceNode = src
        engine.attach(src)
        engine.attach(timePitch)
        engine.connect(src, to: timePitch, format: renderFormat)
        engine.connect(timePitch, to: engine.mainMixerNode, format: renderFormat)
    }

    // MARK: - Load / Unload

    public func loadSong(
        setlistId: UUID,
        manifest: PracticeSongManifest,
        sections: [ArrangementSectionRef]
    ) {
        stopAndUnload()

        self.loadedSetlistId = setlistId
        self.loadedSongManifest = manifest
        self.sections = sections
        self.duration = max(1.0, manifest.duration)
        self.currentTime = 0
        self.isLoopingSection = false
        self.activeLoopSection = nil

        var savedMix = PracticeAudioStore.shared.loadMixState(setlistId: setlistId, songId: manifest.songId)
        let speed = Float(max(0.5, min(1.0, savedMix.playbackSpeed)))
        timePitch.rate = speed
        timePitch.pitch = 0
        timePitch.bypass = abs(speed - 1.0) < 0.001

        var loadedStems: [LoadedStem] = []
        var stemBuffers: [StreamingStemBuffer] = []

        for desc in PracticeStemNaming.sortStems(manifest.stems) {
            let url = PracticeAudioStore.shared.stemFileURL(setlistId: setlistId, songId: manifest.songId, stemId: desc.id)
            guard let file = try? AVAudioFile(forReading: url) else { continue }
            let buf = StreamingStemBuffer(file: file, targetFormat: renderFormat)
            if savedMix.stemsById[desc.id] == nil {
                savedMix.stemsById[desc.id] = PracticeStemMixState(
                    volume: desc.defaultVolume,
                    pan: desc.defaultPan,
                    isMuted: false,
                    isSoloed: false
                )
            }
            loadedStems.append(LoadedStem(descriptor: desc, buffer: buf))
            stemBuffers.append(buf)
        }

        renderState.lock.withLock {
            renderState.stems = stemBuffers
            renderState.gainL = [Float](repeating: 1, count: stemBuffers.count)
            renderState.gainR = [Float](repeating: 1, count: stemBuffers.count)
            renderState.currentGainL = [Float](repeating: 1, count: stemBuffers.count)
            renderState.currentGainR = [Float](repeating: 1, count: stemBuffers.count)
            renderState.peakL = [Float](repeating: 0, count: stemBuffers.count)
            renderState.peakR = [Float](repeating: 0, count: stemBuffers.count)
            renderState.localPeaksL = [Float](repeating: 0, count: stemBuffers.count)
            renderState.localPeaksR = [Float](repeating: 0, count: stemBuffers.count)
            renderState.isPlaying = false
            renderState.currentFrame = 0
            renderState.totalFrames = Int64(self.duration * sampleRate)
            renderState.loopEnabled = false
            renderState.loopStartFrame = 0
            renderState.loopEndFrame = 0
            renderState.loopHeadFrames = 0
            renderState.pendingLoopSeekFrame = nil
            renderState.resumeAfterLoopSeek = false
            renderState.reachedSongEnd = false
            let mGain = Self.faderToGain(savedMix.masterVolume)
            renderState.masterGain = mGain
            renderState.currentMasterGain = mGain
        }

        let myGen = seekGenLock.withLock {
            seekGeneration += 1
            return seekGeneration
        }
        let genLock = seekGenLock
        let prefillFrames = Int(sampleRate * 1.5)
        decoderQueue.async { [weak self] in
            for buf in stemBuffers {
                let latest = genLock.withLock { self?.seekGeneration ?? myGen }
                if latest != myGen { return }
                buf.seekAndPrefill(toTargetFrame: 0, prefillFrames: prefillFrames)
            }
        }

        self.mixState = savedMix
        self.stems = loadedStems
        self.smoothedStemPeakL = [Float](repeating: 0, count: loadedStems.count)
        self.smoothedStemPeakR = [Float](repeating: 0, count: loadedStems.count)
        self.smoothedMasterPeakL = 0
        self.smoothedMasterPeakR = 0
        applyAllStemMixStates()
        onPlaybackUpdate?(0, false)
    }

    public func stopAndUnload() {
        pause()
        seekGenLock.withLock {
            seekGeneration += 1
            loopGeneration += 1
        }
        renderState.lock.withLock {
            renderState.stems = []
            renderState.gainL = []
            renderState.gainR = []
            renderState.peakL = []
            renderState.peakR = []
            renderState.isPlaying = false
            renderState.currentFrame = 0
            renderState.totalFrames = 0
            renderState.loopEnabled = false
            renderState.loopStartFrame = 0
            renderState.loopEndFrame = 0
            renderState.loopHeadFrames = 0
            renderState.pendingLoopSeekFrame = nil
            renderState.resumeAfterLoopSeek = false
        }

        stems = []
        loadedSongManifest = nil
        loadedSetlistId = nil
        sections = []
        currentTime = 0
        duration = 0
        isLoopingSection = false
        activeLoopSection = nil
        zeroAllMeters()
    }

    // MARK: - Transport

    public func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    public func play() {
        guard !stems.isEmpty, !isPlaying else { return }
        configureAudioSessionIfNeeded()
        do {
            if !engine.isRunning {
                try engine.start()
            }
        } catch {
            return
        }

        renderState.lock.withLock {
            renderState.isPlaying = true
            renderState.reachedSongEnd = false
        }

        isPlaying = true
        startDecoderLoop()
        startDisplayLink()
        onPlaybackUpdate?(currentTime, true)
    }

    public func pause() {
        let frame = renderState.lock.withLock { () -> Int64 in
            renderState.isPlaying = false
            return renderState.currentFrame
        }

        let wasPlaying = isPlaying
        isPlaying = false
        stopDecoderLoop()
        stopDisplayLink()
        currentTime = Double(frame) / sampleRate
        zeroAllMeters()
        if wasPlaying {
            onPlaybackUpdate?(currentTime, false)
        }
    }

    public func seek(to time: TimeInterval) {
        let clamped = max(0, min(duration, time))
        let targetFrame = Int64(clamped * sampleRate)

        let (wasPlaying, bufs) = renderState.lock.withLock { () -> (Bool, [StreamingStemBuffer]) in
            let was = renderState.isPlaying
            renderState.isPlaying = false
            renderState.currentFrame = targetFrame
            renderState.pendingLoopSeekFrame = nil
            renderState.resumeAfterLoopSeek = false
            renderState.reachedSongEnd = false
            return (was, renderState.stems)
        }

        let myGen = seekGenLock.withLock {
            seekGeneration += 1
            return seekGeneration
        }
        let genLock = seekGenLock
        let state = renderState
        let prefillFrames = Int(sampleRate * 1.5)

        decoderQueue.async { [weak self] in
            for buf in bufs {
                let latest = genLock.withLock { self?.seekGeneration ?? myGen }
                if latest != myGen { return }
                buf.seekAndPrefill(toTargetFrame: targetFrame, prefillFrames: prefillFrames)
            }
            if wasPlaying {
                let latest = genLock.withLock { self?.seekGeneration ?? myGen }
                if latest == myGen {
                    state.lock.withLock { state.isPlaying = true }
                }
            }
        }

        currentTime = clamped
        if isLoopingSection,
           let targetSec = nearestSection(at: clamped),
           targetSec.id != activeLoopSection?.id {
            setLoopSection(targetSec)
        }
        onPlaybackUpdate?(currentTime, isPlaying)
    }

    public func jumpToSection(_ section: ArrangementSectionRef) {
        if isLoopingSection {
            setLoopSection(section)
        }
        seek(to: section.startTime ?? 0)
    }

    public func toggleLoopSection() {
        isLoopingSection.toggle()
        if isLoopingSection {
            let exactFrame = renderState.lock.withLock { renderState.currentFrame }
            let exactTime = Double(exactFrame) / sampleRate
            let sec = nearestSection(at: exactTime) ?? sections.first
            setLoopSection(sec)
        } else {
            setLoopSection(nil)
        }
        onPlaybackUpdate?(currentTime, isPlaying)
    }

    private func setLoopSection(_ section: ArrangementSectionRef?) {
        activeLoopSection = section
        let myLoopGen = seekGenLock.withLock {
            loopGeneration += 1
            return loopGeneration
        }
        let genLock = seekGenLock

        if let section, let start = section.startTime, let rawEnd = section.endTime, rawEnd > start + 0.1 {
            let (totFrames, bufs) = renderState.lock.withLock { () -> (Int64, [StreamingStemBuffer]) in
                (renderState.totalFrames, renderState.stems)
            }
            let startFrame = max(0, Int64(start * sampleRate))
            let rawEndFrame = Int64(rawEnd * sampleRate)
            let endFrame = (totFrames > 0) ? min(rawEndFrame, totFrames) : rawEndFrame
            guard endFrame > startFrame + 100 else {
                setLoopSection(nil)
                return
            }
            let headLen = min(Int(sampleRate * 1.5), Int(endFrame - startFrame))

            renderState.lock.withLock {
                renderState.loopEnabled = true
                renderState.loopStartFrame = startFrame
                renderState.loopEndFrame = endFrame
                renderState.loopHeadFrames = headLen
                renderState.pendingLoopSeekFrame = nil
                renderState.resumeAfterLoopSeek = false
            }

            decoderQueue.async { [weak self] in
                for buf in bufs {
                    let latest = genLock.withLock { self?.loopGeneration ?? myLoopGen }
                    if latest != myLoopGen { return }
                    buf.prepareLoopHead(startFrame: startFrame, lengthFrames: headLen)
                }
            }
        } else {
            let bufs = renderState.lock.withLock { () -> [StreamingStemBuffer] in
                renderState.loopEnabled = false
                renderState.loopStartFrame = 0
                renderState.loopEndFrame = 0
                renderState.loopHeadFrames = 0
                renderState.pendingLoopSeekFrame = nil
                renderState.resumeAfterLoopSeek = false
                return renderState.stems
            }
            decoderQueue.async {
                for buf in bufs {
                    buf.clearLoopHead()
                }
            }
        }
    }

    private func nearestSection(at time: TimeInterval) -> ArrangementSectionRef? {
        if let exact = currentSection(at: time) { return exact }
        if let nudgedForward = currentSection(at: time + 0.05) { return nudgedForward }
        if let nudgedBack = currentSection(at: max(0, time - 0.05)) { return nudgedBack }
        return sections.min(by: {
            abs(($0.startTime ?? 0) - time) < abs(($1.startTime ?? 0) - time)
        })
    }

    // MARK: - Mixer & Speed Controls

    public func setPlaybackSpeed(_ speed: Double) {
        let clamped = max(0.5, min(1.0, speed))
        mixState.playbackSpeed = clamped
        timePitch.rate = Float(clamped)
        timePitch.bypass = abs(clamped - 1.0) < 0.001
        persistMixState()
        onPlaybackUpdate?(currentTime, isPlaying)
    }

    public func applyAutoMix(_ preset: PracticeAutoMixPreset) {
        mixState.autoMixPreset = preset
        for stem in stems {
            var s = mixState.stemsById[stem.id] ?? PracticeStemMixState(volume: stem.descriptor.defaultVolume, pan: stem.descriptor.defaultPan)
            s.isSoloed = false
            s.isMuted = preset.shouldMuteStem(stem.descriptor)
            if preset == .full {
                s.volume = stem.descriptor.defaultVolume
            }
            mixState.stemsById[stem.id] = s
        }
        applyAllStemMixStates()
        persistMixState()
    }

    public func setMasterVolume(_ volume: Float) {
        let clamped = max(0, min(1, volume))
        mixState.masterVolume = clamped
        let gain = Self.faderToGain(clamped)
        renderState.lock.withLock {
            renderState.masterGain = gain
        }
        persistMixState()
    }

    public func setStemVolume(_ stemId: String, volume: Float, commit: Bool) {
        var s = mixState.stemsById[stemId] ?? PracticeStemMixState()
        s.volume = max(0, min(1, volume))
        mixState.stemsById[stemId] = s
        mixState.autoMixPreset = .custom
        applyAllStemMixStates()
        if commit { persistMixState() }
    }

    public func setStemPan(_ stemId: String, pan: Float, commit: Bool) {
        var s = mixState.stemsById[stemId] ?? PracticeStemMixState()
        s.pan = max(-1, min(1, pan))
        mixState.stemsById[stemId] = s
        applyAllStemMixStates()
        if commit { persistMixState() }
    }

    public func toggleStemMute(_ stemId: String) {
        var s = mixState.stemsById[stemId] ?? PracticeStemMixState()
        s.isMuted.toggle()
        mixState.stemsById[stemId] = s
        mixState.autoMixPreset = .custom
        applyAllStemMixStates()
        persistMixState()
    }

    public func toggleStemSolo(_ stemId: String) {
        var s = mixState.stemsById[stemId] ?? PracticeStemMixState()
        s.isSoloed.toggle()
        mixState.stemsById[stemId] = s
        mixState.autoMixPreset = .custom
        applyAllStemMixStates()
        persistMixState()
    }

    public func isStemEffectivelyDimmed(_ stemId: String) -> Bool {
        let anySolo = mixState.stemsById.values.contains(where: { $0.isSoloed })
        let s = mixState.stemsById[stemId] ?? PracticeStemMixState()
        let isSoloSafe = stems.first(where: { $0.id == stemId }).map { $0.descriptor.isClick || $0.descriptor.isGuide } ?? false
        if anySolo {
            return !(s.isSoloed || (isSoloSafe && !s.isMuted))
        }
        return s.isMuted
    }

    // MARK: - Private Loops & Helpers

    private func applyAllStemMixStates() {
        let anySolo = mixState.stemsById.values.contains(where: { $0.isSoloed })
        var gL = [Float](repeating: 0, count: stems.count)
        var gR = [Float](repeating: 0, count: stems.count)

        for (idx, stem) in stems.enumerated() {
            let s = mixState.stemsById[stem.id] ?? PracticeStemMixState()
            let isSoloSafe = stem.descriptor.isClick || stem.descriptor.isGuide
            let audible = anySolo ? (s.isSoloed || (isSoloSafe && !s.isMuted)) : !s.isMuted
            guard audible else { continue }
            let baseGain = Self.faderToGain(s.volume)
            let p = max(-1, min(1, s.pan))
            gL[idx] = baseGain * (p > 0 ? (1.0 - p) : 1.0)
            gR[idx] = baseGain * (p < 0 ? (1.0 + p) : 1.0)
        }

        renderState.lock.withLock {
            renderState.gainL = gL
            renderState.gainR = gR
        }
    }

    private func persistMixState() {
        guard let setlistId = loadedSetlistId, let songId = loadedSongManifest?.songId else { return }
        PracticeAudioStore.shared.saveMixState(mixState, setlistId: setlistId, songId: songId)
    }

    private func currentSection(at time: TimeInterval) -> ArrangementSectionRef? {
        sections.first(where: { sec in
            guard let start = sec.startTime, let end = sec.endTime else { return false }
            return time >= start && time < end
        })
    }

    private func startDecoderLoop() {
        stopDecoderLoop()
        let timer = DispatchSource.makeTimerSource(queue: decoderQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(40))
        let state = renderState
        let lowWater = Int(sampleRate * 1.5)
        let targetFill = Int(sampleRate * 3.0)
        timer.setEventHandler {
            let (bufs, loopSeek, resumeAfter, curFrame) = state.lock.withLock { () -> ([StreamingStemBuffer], Int64?, Bool, Int64) in
                let seek = state.pendingLoopSeekFrame
                let resume = state.resumeAfterLoopSeek
                state.pendingLoopSeekFrame = nil
                state.resumeAfterLoopSeek = false
                return (state.stems, seek, resume, state.currentFrame)
            }

            if let seekFrame = loopSeek {
                for buf in bufs {
                    buf.seekAndPrefill(toTargetFrame: seekFrame, prefillFrames: targetFill)
                }
                if resumeAfter {
                    state.lock.withLock { state.isPlaying = true }
                }
            } else {
                for buf in bufs {
                    buf.refillIfNeeded(currentSongFrame: curFrame, lowWaterFrames: lowWater, targetFillFrames: targetFill)
                }
            }
        }
        timer.resume()
        decoderTimer = timer
    }

    private func stopDecoderLoop() {
        decoderTimer?.cancel()
        decoderTimer = nil
    }

    private func startDisplayLink() {
        stopDisplayLink()
        lastDisplayTimestamp = CACurrentMediaTime()
        displayTickCount = 0
        let link = CADisplayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = max(0.001, min(0.1, now - lastDisplayTimestamp))
        lastDisplayTimestamp = now

        let (frame, ended, rawPeaksL, rawPeaksR, rawML, rawMR) = renderState.lock.withLock {
            () -> (Int64, Bool, [Float], [Float], Float, Float) in
            let f = renderState.currentFrame
            let e = renderState.reachedSongEnd
            renderState.reachedSongEnd = false
            let pL = renderState.peakL
            let pR = renderState.peakR
            for i in 0..<renderState.peakL.count { renderState.peakL[i] = 0 }
            for i in 0..<renderState.peakR.count { renderState.peakR[i] = 0 }
            let mL = renderState.masterPeakL
            let mR = renderState.masterPeakR
            renderState.masterPeakL = 0
            renderState.masterPeakR = 0
            return (f, e, pL, pR, mL, mR)
        }

        if ended {
            pause()
            seek(to: 0)
            return
        }

        // PeanutButter 2-stage meter smoothing:
        // Stage 1: Perceptual pow(0.62) scaling + exponential attack/decay
        // Stage 2: PracticeStereoMeter ballistic slew-rate clamp
        let frames60 = Float(max(0.25, min(4.0, dt * 60.0)))
        let trackAttack = 1.0 - powf(0.20, frames60)
        let trackDecay = powf(0.82, frames60)
        let masterAttack = 1.0 - powf(0.22, frames60)
        let masterDecay = powf(0.86, frames60)

        for (idx, stem) in stems.enumerated() {
            let rawL = idx < rawPeaksL.count ? rawPeaksL[idx] : 0
            let rawR = idx < rawPeaksR.count ? rawPeaksR[idx] : 0
            let prevL = idx < smoothedStemPeakL.count ? smoothedStemPeakL[idx] : 0
            let prevR = idx < smoothedStemPeakR.count ? smoothedStemPeakR[idx] : 0

            if rawL == 0 && rawR == 0 && prevL == 0 && prevR == 0 && stem.meter.left == 0 && stem.meter.right == 0 {
                continue
            }

            let targetL: Float = rawL > 0.0005 ? min(1.0, powf(rawL, 0.62)) : 0.0
            let targetR: Float = (rawR == rawL) ? targetL : (rawR > 0.0005 ? min(1.0, powf(rawR, 0.62)) : 0.0)

            let nextL: Float = targetL >= prevL ? (prevL + (targetL - prevL) * trackAttack) : (prevL * trackDecay)
            let nextR: Float = targetR >= prevR ? (prevR + (targetR - prevR) * trackAttack) : (prevR * trackDecay)
            let cleanL: Float = nextL < 0.004 ? 0.0 : nextL
            let cleanR: Float = nextR < 0.004 ? 0.0 : nextR

            if idx < smoothedStemPeakL.count { smoothedStemPeakL[idx] = cleanL }
            if idx < smoothedStemPeakR.count { smoothedStemPeakR[idx] = cleanR }
            stem.meter.update(left: cleanL, right: cleanR, dt: dt)
        }

        let targetML: Float = rawML > 0.0005 ? min(1.0, powf(rawML, 0.62)) : 0.0
        let targetMR: Float = rawMR > 0.0005 ? min(1.0, powf(rawMR, 0.62)) : 0.0
        let nextML: Float = targetML >= smoothedMasterPeakL ? (smoothedMasterPeakL + (targetML - smoothedMasterPeakL) * masterAttack) : (smoothedMasterPeakL * masterDecay)
        let nextMR: Float = targetMR >= smoothedMasterPeakR ? (smoothedMasterPeakR + (targetMR - smoothedMasterPeakR) * masterAttack) : (smoothedMasterPeakR * masterDecay)
        smoothedMasterPeakL = nextML < 0.004 ? 0.0 : nextML
        smoothedMasterPeakR = nextMR < 0.004 ? 0.0 : nextMR
        masterMeter.update(left: smoothedMasterPeakL, right: smoothedMasterPeakR, dt: dt)

        displayTickCount += 1
        if displayTickCount % 2 == 0 {
            let t = Double(frame) / sampleRate
            currentTime = t
            onPlaybackUpdate?(t, isPlaying)
        }
    }

    private func configureAudioSessionIfNeeded() {
        guard !audioSessionConfigured else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
        audioSessionConfigured = true
    }

    private func zeroAllMeters() {
        smoothedMasterPeakL = 0
        smoothedMasterPeakR = 0
        for i in 0..<smoothedStemPeakL.count { smoothedStemPeakL[i] = 0 }
        for i in 0..<smoothedStemPeakR.count { smoothedStemPeakR[i] = 0 }
        masterMeter.reset()
        for stem in stems {
            stem.meter.reset()
        }
    }

    /// PeanutButter fader calibration: 0.0 = -inf, 0.80 = 0.0 dB (1.0x gain), 1.0 = +6.0 dB (2.0x gain).
    public static func faderToGain(_ norm: Float) -> Float {
        let clamped = max(0, min(1, norm))
        if clamped <= 0.005 { return 0 }
        if clamped <= 0.80 {
            let t = clamped / 0.80
            return powf(t, 2.0)
        }
        let extra = (clamped - 0.80) / 0.20
        return 1.0 + extra
    }
}
