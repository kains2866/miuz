//
//  AVFilePCMProvider.swift
//  myPlayer2
//
//  RendererPCMProvider backed by AVAudioFile: serves PCM chunks in media
//  order and supports random seek. Mirrors how the existing playback service
//  reads files, so the renderer path reuses the same decode behavior.
//
//  Concurrency: all methods are called only from the pipeline's serial queue.
//  AVAudioFile is not thread-safe, but confinement makes this sound; the
//  @unchecked Sendable marker records that contract.
//

import AVFoundation
import Foundation

/// Provides canonical PCM from an AVAudioFile for the renderer pipeline.
/// `nonisolated`: all methods are called only from the pipeline's serial queue.
nonisolated final class AVFilePCMProvider: RendererPCMProvider, @unchecked Sendable {

    private let file: AVAudioFile
    private let processingFormat: AVAudioFormat
    private let dspFormat: DSPAudioFormat
    private let rangeStart: AVAudioFramePosition
    private let rangeLength: AVAudioFramePosition
    private let recoverTailEOF: Bool
    private var currentPosition: AVAudioFramePosition = 0
    private var furthestDecodedFrame: AVAudioFramePosition = 0
    private var recoveredTail: (startFrame: AVAudioFramePosition, pcm: CanonicalPCM)?
    private static let maximumPaddedTailSeconds = 0.1
    private var decodeBuffer: AVAudioPCMBuffer?
    private var lastDecodedChunk: (start: AVAudioFramePosition, pcm: CanonicalPCM)?
    /// Physically decoded past currentPosition, but not consumed by nextChunk.
    private var readAheadPCM: CanonicalPCM?
    private var dspReadAheadEnabled = false

    init(
        file: AVAudioFile,
        startingFrame: AVAudioFramePosition = 0,
        frameCount: AVAudioFrameCount? = nil,
        recoverTailEOF: Bool = false
    ) {
        self.file = file
        self.recoverTailEOF = recoverTailEOF
        self.processingFormat = file.processingFormat
        let processingDSPFormat = CMSampleBufferFactory.dspAudioFormat(from: file.processingFormat)
        let fileDSPFormat = CMSampleBufferFactory.dspAudioFormat(from: file.fileFormat)
        if file.processingFormat.channelLayout == nil,
           file.fileFormat.channelLayout != nil,
           fileDSPFormat.channelCount == Int(file.processingFormat.channelCount),
           let sourceLayout = fileDSPFormat.rawLayoutData {
            // Keep the file's declared channel identity when AVAudioFile's
            // processing format omitted it. The PCM is still decoded at the
            // processing rate, but its channels retain the source ordering.
            self.dspFormat = DSPAudioFormat(
                sampleRate: file.processingFormat.sampleRate,
                channelCount: Int(file.processingFormat.channelCount),
                rawLayoutData: sourceLayout,
                channelLabels: fileDSPFormat.channelLabels,
                layoutIsKnown: fileDSPFormat.layoutIsKnown
            )
        } else {
            self.dspFormat = processingDSPFormat
        }
        let clampedStart = max(0, min(startingFrame, file.length))
        let available = max(0, file.length - clampedStart)
        let requested = frameCount.map(AVAudioFramePosition.init) ?? available
        self.rangeStart = clampedStart
        self.rangeLength = max(0, min(requested, available))
    }

    var sourceChannelCount: Int {
        Int(processingFormat.channelCount)
    }

    var sourceSampleRate: Double {
        processingFormat.sampleRate
    }

    var sourceDSPFormat: DSPAudioFormat {
        dspFormat
    }

    var totalFrames: AVAudioFramePosition {
        rangeLength
    }

    func nextChunk(maxFrames: AVAudioFrameCount) throws -> CanonicalPCM? {
        guard currentPosition < rangeLength else { return nil }

        let remaining = rangeLength - currentPosition
        let frames = AVAudioFrameCount(min(Int64(maxFrames), remaining))
        guard frames > 0 else { return nil }

        let start = currentPosition
        var prefix: CanonicalPCM?
        if let cached = readAheadPCM {
            let count = min(Int(frames), cached.frames)
            prefix = cached.slice(frameOffset: 0, frameCount: count)
            readAheadPCM = count < cached.frames
                ? cached.slice(frameOffset: count, frameCount: cached.frames - count) : nil
        }
        let prefixCount = prefix?.frames ?? 0
        let decoded = prefixCount < Int(frames)
            ? try decode(frames: frames - AVAudioFrameCount(prefixCount), at: start + Int64(prefixCount)) : nil
        let canonical: CanonicalPCM
        if let prefix, let decoded {
            var data = prefix.data
            data.append(contentsOf: decoded.data)
            canonical = CanonicalPCM(frames: prefix.frames + decoded.frames,
                channelCount: sourceChannelCount, sampleRate: sourceSampleRate, data: data)
        } else if let prefix {
            canonical = prefix
        } else if let decoded {
            canonical = decoded
        } else { return nil }
        currentPosition += AVAudioFramePosition(canonical.frames)
        lastDecodedChunk = dspReadAheadEnabled ? (start, canonical) : nil
        return canonical
    }

    private func decode(frames: AVAudioFrameCount, at position: AVAudioFramePosition) throws -> CanonicalPCM {
        let absolutePosition = rangeStart + position
        var readCount = frames
        if let tail = recoveredTail {
            let offset = absolutePosition - tail.startFrame
            if offset >= 0 {
                return tail.pcm.slice(frameOffset: Int(offset), frameCount: Int(frames))
            }
            readCount = AVAudioFrameCount(min(Int64(frames), -offset))
        }

        let buffer: AVAudioPCMBuffer
        if let decodeBuffer, decodeBuffer.frameCapacity >= readCount {
            buffer = decodeBuffer
        } else {
            guard let allocated = AVAudioPCMBuffer(
                pcmFormat: processingFormat,
                frameCapacity: readCount
            ) else {
                throw RendererPipelineError.sourceError(
                    underlying: NSError(domain: "AVFilePCMProvider", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "failed to allocate PCM buffer",
                    ])
                )
            }
            decodeBuffer = allocated
            buffer = allocated
        }
        do {
            try file.read(into: buffer, frameCount: readCount)
        } catch {
            guard let tail = recoverPlaybackTail(at: absolutePosition, maxFrames: readCount, error: error as NSError)
            else { throw error }
            return tail
        }

        if buffer.frameLength == 0 {
            if let tail = recoverPlaybackTail(at: absolutePosition, maxFrames: readCount, error: nil) { return tail }
            throw RendererPipelineError.sourceError(underlying: NSError(
                domain: "AVFilePCMProvider", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "the decoder ended before the declared source range",
                ]
            ))
        }
        guard let canonical = CMSampleBufferFactory.canonicalize(
            buffer,
            channelCount: sourceChannelCount,
            sampleRate: sourceSampleRate
        ) else {
            throw RendererPipelineError.sourceError(
                underlying: NSError(domain: "AVFilePCMProvider", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "unsupported PCM format",
                ])
            )
        }
        furthestDecodedFrame = max(furthestDecodedFrame, absolutePosition + Int64(canonical.frames))
        return canonical
    }

    private func recoverPlaybackTail(
        at position: AVAudioFramePosition,
        maxFrames: AVAudioFrameCount,
        error: NSError?
    ) -> CanonicalPCM? {
        let rangeEnd = rangeStart + rangeLength
        guard recoverTailEOF, rangeEnd == file.length, file.framePosition == position else { return nil }
        let stream = file.fileFormat.streamDescription.pointee
        let packetFrames = Int64(stream.mFramesPerPacket)
        let remaining = rangeEnd - position
        guard remaining > 0, remaining <= packetFrames else { return nil }

        let reachedEOF = error == nil || (error?.domain == NSOSStatusErrorDomain
            && error?.code == Int(kAudioFileEndOfFileError))
        let isFLAC = stream.mFormatID == kAudioFormatFLAC
        // With a single FLAC block and trailing bytes, Core Audio can fail to
        // determine its packet size. In that case require a complete decode.
        let unknownFLACPacketSize = isFLAC && (error?.domain == "com.apple.coreaudio.avfaudio"
            || error?.domain == NSOSStatusErrorDomain) && error?.code == Int(kExtAudioFileError_MaxPacketSizeUnknown)
        guard reachedEOF || unknownFLACPacketSize else { return nil }

        let tail: CanonicalPCM
        if isFLAC {
            let decoded: CanonicalPCM?
            do {
                decoded = try readFLACTail(at: position, frames: AVAudioFrameCount(remaining),
                                           singlePacket: rangeEnd <= packetFrames)
            } catch {
                Log.warning("[RendererAudio] FLAC tail recovery failed: \(error.localizedDescription)", category: .audio)
                return nil
            }
            guard let decoded, decoded.frames == Int(remaining) else { return nil }
            tail = decoded
        } else {
            // A seek only changes the cursor. Real PCM must have reached this
            // point before a declared shortfall can be filled with silence.
            guard position > 0, position == furthestDecodedFrame,
                  Double(remaining) <= sourceSampleRate * Self.maximumPaddedTailSeconds else { return nil }
            tail = CanonicalPCM(frames: Int(remaining), channelCount: sourceChannelCount, sampleRate: sourceSampleRate,
                                data: Array(repeating: 0, count: Int(remaining) * sourceChannelCount))
            Log.warning("[RendererAudio] padded \(remaining) frames at decoder EOF", category: .audio)
        }
        // Keep reads, seeks and DSP lookahead on the declared timeline.
        recoveredTail = (position, tail)
        return tail.slice(frameOffset: 0, frameCount: Int(maxFrames))
    }

    private func readFLACTail(
        at position: AVAudioFramePosition,
        frames: AVAudioFrameCount,
        singlePacket: Bool
    ) throws -> CanonicalPCM? {
        // A container can carry several FLAC streams and the two decoders can
        // select different ones. A native FLAC file has one audio stream.
        let header = try FileHandle(forReadingFrom: file.url)
        defer { try? header.close() }
        guard try header.read(upToCount: 4) == Data("fLaC".utf8) else { return nil }
        let source = try NativeAudioPCMProvider(url: file.url, area: -1, track: 1)
        guard source.totalFrames == file.length, source.sourceSampleRate == sourceSampleRate,
              source.sourceChannelCount == sourceChannelCount else { return nil }
        if sourceChannelCount > 1 {
            let nativeFormat = source.sourceDSPFormat
            guard nativeFormat.hasIdentifiedChannelMap, dspFormat.hasIdentifiedChannelMap,
                  let nativeLabels = nativeFormat.channelLabels else { return nil }
            // The codec bridge uses WAVE labels for FLAC back and side pairs.
            // Core Audio can spell those same positions as rear and surround.
            let coreAudioLabels = nativeLabels.map { label in
                switch label {
                case kAudioChannelLabel_LeftSurround: kAudioChannelLabel_RearSurroundLeft
                case kAudioChannelLabel_RightSurround: kAudioChannelLabel_RearSurroundRight
                case kAudioChannelLabel_LeftSurroundDirect: kAudioChannelLabel_LeftSurround
                case kAudioChannelLabel_RightSurroundDirect: kAudioChannelLabel_RightSurround
                default: label
                }
            }
            guard dspFormat.channelLabels == nativeLabels || dspFormat.channelLabels == coreAudioLabels else { return nil }
        }
        // A one-packet FLAC need not have seek points. Decode it from the
        // beginning so a seek into that packet can still recover samples.
        let offset = singlePacket ? Int(position) : 0
        if !singlePacket { try source.seek(to: position) }
        return try source.nextChunk(maxFrames: frames + AVAudioFrameCount(offset))?
            .slice(frameOffset: offset, frameCount: Int(frames))
    }

    func peekChunk(
        at position: AVAudioFramePosition,
        maxFrames: AVAudioFrameCount,
        restoringTo restorePosition: AVAudioFramePosition
    ) throws -> CanonicalPCM? {
        dspReadAheadEnabled = true
        let start = max(0, min(position, rangeLength))
        let count = Int(min(Int64(maxFrames), rangeLength - start))
        guard count > 0 else { return nil }
        var data = [Float]()
        data.reserveCapacity(count * sourceChannelCount)
        var cursor = start
        if let last = lastDecodedChunk,
           cursor >= last.start, cursor < last.start + AVAudioFramePosition(last.pcm.frames) {
            let offset = Int(cursor - last.start)
            let prefixCount = min(count, last.pcm.frames - offset)
            data.append(contentsOf: last.pcm.data[
                (offset * sourceChannelCount)..<((offset + prefixCount) * sourceChannelCount)
            ])
            cursor += AVAudioFramePosition(prefixCount)
        }
        let received = data.count / sourceChannelCount
        if received == count {
            return CanonicalPCM(frames: count, channelCount: sourceChannelCount,
                                sampleRate: sourceSampleRate, data: data)
        }
        let cachedFrames = readAheadPCM?.frames ?? 0
        if cursor >= currentPosition,
           cursor <= currentPosition + AVAudioFramePosition(cachedFrames),
           Int(cursor - currentPosition) + count - received <= RendererDSPLookahead.maximumFrames {
            let offset = Int(cursor - currentPosition)
            let needed = offset + count - received
            while (readAheadPCM?.frames ?? 0) < needed {
                let existingCount = readAheadPCM?.frames ?? 0
                let extra = try decode(frames: AVAudioFrameCount(needed - existingCount),
                                       at: currentPosition + Int64(existingCount))
                var aheadData = readAheadPCM?.data ?? []
                aheadData.append(contentsOf: extra.data)
                readAheadPCM = CanonicalPCM(frames: existingCount + extra.frames,
                    channelCount: sourceChannelCount, sampleRate: sourceSampleRate, data: aheadData)
            }
            guard let ahead = readAheadPCM else { return nil }
            data.append(contentsOf: ahead.data[
                (offset * sourceChannelCount)..<((offset + count - received) * sourceChannelCount)
            ])
            return CanonicalPCM(frames: count, channelCount: sourceChannelCount,
                                sampleRate: sourceSampleRate, data: data)
        }
        // Random replay is uncommon and cannot use the most recent decode
        // window. Preserve both the physical file cursor and unconsumed prefix.
        let savedPosition = currentPosition
        let savedPhysicalPosition = file.framePosition
        let savedLast = lastDecodedChunk
        let savedAhead = readAheadPCM
        defer {
            setDecoderPosition(savedPhysicalPosition)
            currentPosition = savedPosition
            lastDecodedChunk = savedLast
            readAheadPCM = savedAhead
        }
        try seek(to: start)
        return try nextChunk(maxFrames: AVAudioFrameCount(count))
    }

    func seek(to position: AVAudioFramePosition) throws {
        let clamped = max(0, min(position, rangeLength))
        setDecoderPosition(rangeStart + clamped)
        currentPosition = clamped
        lastDecodedChunk = nil
        readAheadPCM = nil
    }

    private func setDecoderPosition(_ position: AVAudioFramePosition) {
        file.framePosition = min(position, recoveredTail?.startFrame ?? position)
    }

    func setDSPReadAheadEnabled(_ enabled: Bool) {
        guard dspReadAheadEnabled != enabled else { return }
        dspReadAheadEnabled = enabled
        if !enabled {
            if readAheadPCM != nil { setDecoderPosition(rangeStart + currentPosition) }
            lastDecodedChunk = nil
            readAheadPCM = nil
        }
    }
}
