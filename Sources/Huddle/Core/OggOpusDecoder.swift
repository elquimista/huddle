import AVFoundation

/// Decodes Ogg Opus, the format of Matrix voice messages, to WAV.
///
/// macOS has an Opus decoder but, before 15.4, nothing that reads the Ogg container around it,
/// and even on later versions `AVAudioPlayer` will not play such a file. So this unpacks the
/// container itself, hands the Opus packets to the system decoder, and returns audio that
/// `AVAudioPlayer` plays everywhere.
enum OggOpusDecoder {
    enum Failure: Error {
        case notOggOpus
        case tooLong
        case decodingFailed
    }

    /// Longest recording to decode: the whole of it is held in memory as 16-bit audio.
    static let maximumDuration: TimeInterval = 45 * 60
    /// Most samples, over all its channels, decoded for one recording: 45 minutes of mono at
    /// 48 kHz, or 22½ of stereo. Held once, as 16-bit audio, that is 259 MB at most.
    static let maximumSamples = Int(maximumDuration * 48_000)

    static func isOgg(_ data: Data) -> Bool {
        data.count >= 4 && data.prefix(4).elementsEqual("OggS".utf8)
    }

    /// The recording as a WAV file in memory, decoded straight into it: the audio is held once,
    /// never copied.
    static func wav(from data: Data) throws -> Data {
        let stream = try Stream(data: data)
        guard stream.duration * Double(stream.channels) <= maximumDuration else { throw Failure.tooLong }
        var wav = WAVFile.header(dataSize: 0, channels: stream.channels, sampleRate: sampleRate)
        let alreadySkipped = try decode(stream, appendingTo: &wav)
        // Drop the decoder's warm-up at the start and any padding after the true end. The stream
        // counts its warm-up from the first sample; the system decoder has already removed some.
        let samples = (wav.count - WAVFile.headerSize) / 2
        let skip = max(stream.preSkip - alreadySkipped, 0)
        let start = min(skip * stream.channels, samples)
        var end = samples
        if let count = stream.sampleCount { end = min(end, start + count * stream.channels) }
        guard end > start else { throw Failure.decodingFailed }
        wav.removeSubrange(WAVFile.headerSize + end * 2 ..< wav.count)
        wav.removeSubrange(WAVFile.headerSize ..< WAVFile.headerSize + start * 2)
        WAVFile.setDataSize(of: &wav, channels: stream.channels, sampleRate: sampleRate)
        return wav
    }

    // MARK: Container

    /// A reference to one Opus packet: a zero-copy slice of the input Ogg `Data` for ordinary
    /// in-page packets, or an owned `Data` only when a packet spans multiple Ogg pages.
    enum PacketRef {
        case slice(Range<Int>)
        case owned(Data)

        var count: Int {
            switch self {
            case .slice(let range): range.count
            case .owned(let data): data.count
            }
        }
    }

    /// The Opus packets of the first Opus stream in an Ogg file, with what its header says.
    struct Stream {
        let sourceData: Data
        var channels = 0
        /// Samples at the start that are decoder warm-up, to be thrown away.
        var preSkip = 0
        /// Samples to play, after `preSkip`, per channel. Nil if the file doesn't say.
        var sampleCount: Int?
        var packetRefs: [PacketRef] = []

        var duration: TimeInterval {
            let samples = sampleCount ?? sourceData.withUnsafeBytes { raw in
                let base = raw.bindMemory(to: UInt8.self)
                return packetRefs.reduce(0) { $0 + OggOpusDecoder.sampleCount(of: $1, in: base) }
            }
            return TimeInterval(samples) / OggOpusDecoder.sampleRate
        }

        init(data: Data) throws {
            self.sourceData = data
            var parsedChannels = 0
            var parsedPreSkip = 0
            var parsedSampleCount: Int?
            var parsedPackets: [PacketRef] = []

            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    throw Failure.notOggOpus
                }
                let total = raw.count
                var offset = 0
                var serial: UInt32?
                var pending = Data()        // only used when a packet spans multiple segments/pages
                var hasPending = false
                var sawHead = false
                var sawTags = false
                var lastGranule: Int64 = -1

                // Each page: a 27-byte header, a table of segment lengths, then the segments. A packet
                // is a run of segments ending with one shorter than 255 bytes.
                while offset + 27 <= total {
                    guard base[offset] == 0x4F, base[offset + 1] == 0x67,
                          base[offset + 2] == 0x67, base[offset + 3] == 0x53 else {
                        throw Failure.notOggOpus
                    }
                    let granule = Int64(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 6, as: Int64.self))
                    let pageSerial = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 14, as: UInt32.self))
                    let segmentCount = Int(base[offset + 26])
                    let tableStart = offset + 27
                    guard tableStart + segmentCount <= total else { break }
                    var cursor = tableStart + segmentCount
                    var pageDataBytes = 0
                    for i in 0..<segmentCount { pageDataBytes += Int(base[tableStart + i]) }
                    let pageEnd = cursor + pageDataBytes
                    guard pageEnd <= total else { break }      // truncated file: keep what we have
                    offset = pageEnd

                    // A file can carry several streams; follow the one that turns out to be Opus.
                    if let serial, serial != pageSerial { continue }

                    var segStart = cursor
                    for i in 0..<segmentCount {
                        let length = Int(base[tableStart + i])
                        if length == 255 {
                            if !hasPending {
                                pending.removeAll(keepingCapacity: true)
                                pending.append(base + segStart, count: cursor - segStart)
                                hasPending = true
                            }
                            pending.append(base + cursor, count: length)
                            cursor += length
                            segStart = cursor
                            continue
                        }
                        cursor += length
                        let ref: PacketRef
                        if hasPending {
                            if length > 0 { pending.append(base + segStart, count: length) }
                            ref = .owned(pending)
                            pending = Data()
                            hasPending = false
                        } else {
                            ref = .slice(segStart..<cursor)
                        }
                        segStart = cursor

                        if !sawHead {
                            let headCount = ref.count
                            let matchesHead: Bool
                            switch ref {
                            case .slice(let r):
                                matchesHead = headCount >= 19
                                    && base[r.lowerBound] == 0x4F && base[r.lowerBound + 1] == 0x70
                                    && base[r.lowerBound + 2] == 0x75 && base[r.lowerBound + 3] == 0x73
                                    && base[r.lowerBound + 4] == 0x48 && base[r.lowerBound + 5] == 0x65
                                    && base[r.lowerBound + 6] == 0x61 && base[r.lowerBound + 7] == 0x64
                                if matchesHead {
                                    parsedChannels = Int(base[r.lowerBound + 9])
                                    parsedPreSkip = Int(base[r.lowerBound + 10]) | Int(base[r.lowerBound + 11]) << 8
                                }
                            case .owned(let pkt):
                                matchesHead = headCount >= 19 && pkt.prefix(8).elementsEqual("OpusHead".utf8)
                                if matchesHead {
                                    parsedChannels = Int(pkt[pkt.startIndex + 9])
                                    parsedPreSkip = Int(pkt[pkt.startIndex + 10]) | Int(pkt[pkt.startIndex + 11]) << 8
                                }
                            }
                            guard matchesHead else {
                                if serial == nil { break }      // some other stream's first page
                                throw Failure.notOggOpus
                            }
                            serial = pageSerial
                            sawHead = true
                        } else if !sawTags {
                            sawTags = true      // "OpusTags": title, artist and so on
                        } else if ref.count > 0 {
                            parsedPackets.append(ref)
                        }
                    }
                    if sawHead, serial == pageSerial, granule > 0 { lastGranule = granule }
                }

                guard sawHead, (1...2).contains(parsedChannels), !parsedPackets.isEmpty else {
                    throw Failure.notOggOpus
                }
                if lastGranule > Int64(parsedPreSkip) {
                    parsedSampleCount = Int(lastGranule) - parsedPreSkip
                }
            }

            channels = parsedChannels
            preSkip = parsedPreSkip
            sampleCount = parsedSampleCount
            packetRefs = parsedPackets
        }
    }

    // MARK: Decoding

    private static let sampleRate: Double = 48_000

    /// How many samples (at 48 kHz) an Opus packet decodes to, read from its first two bytes.
    static func sampleCount(ofPacket packet: Data) -> Int {
        guard let toc = packet.first else { return 0 }
        let second = packet.count > 1 ? packet[packet.startIndex + 1] : 0
        return sampleCount(toc: toc, secondByte: second, hasSecondByte: packet.count > 1)
    }

    private static func sampleCount(of ref: PacketRef, in source: UnsafeBufferPointer<UInt8>) -> Int {
        switch ref {
        case .slice(let range):
            guard !range.isEmpty else { return 0 }
            let toc = source[range.lowerBound]
            let hasSecond = range.count > 1
            return sampleCount(toc: toc, secondByte: hasSecond ? source[range.lowerBound + 1] : 0, hasSecondByte: hasSecond)
        case .owned(let data):
            return sampleCount(ofPacket: data)
        }
    }

    @inline(__always)
    private static func sampleCount(toc: UInt8, secondByte: UInt8, hasSecondByte: Bool) -> Int {
        let config = Int(toc >> 3)
        let frameSize: Int        // in samples at 48 kHz
        switch config {
        case 0..<12: frameSize = [480, 960, 1920, 2880][config % 4]      // SILK: 10, 20, 40, 60 ms
        case 12..<16: frameSize = [480, 960][config % 2]                 // hybrid: 10, 20 ms
        default: frameSize = [120, 240, 480, 960][config % 4]            // CELT: 2.5, 5, 10, 20 ms
        }
        let frames: Int
        switch toc & 0x03 {
        case 0: frames = 1
        case 1, 2: frames = 2
        default: frames = hasSecondByte ? Int(secondByte & 0x3F) : 0
        }
        return frameSize * frames
    }

    /// Appends everything the packets decode to, as interleaved 16-bit samples, to `output`.
    /// Returns how many samples per channel of warm-up the system decoder left out of it.
    static func decode(_ stream: Stream, appendingTo output: inout Data) throws -> Int {
        let sizes: [Int] = stream.sourceData.withUnsafeBytes { raw in
            let base = raw.bindMemory(to: UInt8.self)
            return stream.packetRefs.map { sampleCount(of: $0, in: base) }
        }
        // The length the packets themselves claim, not only the one the stream states at its end:
        // a crafted file can state a short one and claim hours, packet by packet.
        let limit = maximumSamples / stream.channels
        let claimed = sizes.reduce(0, +)
        guard claimed <= limit else { throw Failure.tooLong }
        // Nearly every encoder uses one packet size throughout; tell the decoder which.
        let framesPerPacket = sizes.first ?? 960
        let isUniform = sizes.dropLast().allSatisfy { $0 == framesPerPacket }

        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: isUniform ? UInt32(framesPerPacket) : 0, mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(stream.channels), mBitsPerChannel: 0, mReserved: 0)
        guard let input = AVAudioFormat(streamDescription: &description),
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate,
                                         channels: AVAudioChannelCount(stream.channels), interleaved: true),
              let converter = AVAudioConverter(from: input, to: format) else { throw Failure.decodingFailed }

        let largestPacket = stream.packetRefs.map(\.count).max() ?? 0
        // One reusable compressed input buffer across the whole stream (instead of allocating a
        // fresh AVAudioCompressedBuffer on every 20 ms packet).
        let inputBuffer = AVAudioCompressedBuffer(format: input, packetCapacity: 1,
                                                  maximumPacketSize: max(largestPacket, 1))
        var next = 0
        let start = output.count
        output.reserveCapacity(start + claimed * stream.channels * 2)
        guard let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 5760 * 8) else { throw Failure.decodingFailed }

        try stream.sourceData.withUnsafeBytes { raw in
            let sourceBase = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            let destBytes = inputBuffer.data.assumingMemoryBound(to: UInt8.self)

            while true {
                var failure: NSError?
                let status = converter.convert(to: chunk, error: &failure) { _, inputStatus in
                    guard next < stream.packetRefs.count else {
                        inputStatus.pointee = .endOfStream
                        return nil
                    }
                    let ref = stream.packetRefs[next]
                    let packetSize = ref.count
                    switch ref {
                    case .slice(let range):
                        if let sourceBase { memcpy(destBytes, sourceBase + range.lowerBound, packetSize) }
                    case .owned(let packet):
                        packet.copyBytes(to: destBytes, count: packetSize)
                    }
                    inputBuffer.byteLength = UInt32(packetSize)
                    inputBuffer.packetCount = 1
                    inputBuffer.packetDescriptions?.pointee = AudioStreamPacketDescription(
                        mStartOffset: 0, mVariableFramesInPacket: isUniform ? 0 : UInt32(sizes[next]),
                        mDataByteSize: UInt32(packetSize))
                    next += 1
                    inputStatus.pointee = .haveData
                    return inputBuffer
                }
                if status == .error || failure != nil { throw Failure.decodingFailed }
                if chunk.frameLength > 0, let channel = chunk.int16ChannelData {
                    let bytes = Int(chunk.frameLength) * stream.channels * 2
                    channel[0].withMemoryRebound(to: UInt8.self, capacity: bytes) { output.append($0, count: bytes) }
                    // Whatever the packets claimed, no more than the longest recording played.
                    if output.count - start > (limit + 5760) * stream.channels * 2 { throw Failure.tooLong }
                }
                if status == .endOfStream || (status == .inputRanDry && next >= stream.packetRefs.count) { break }
                if chunk.frameLength == 0, status != .haveData { break }
            }
        }

        // The system decoder leaves a little of its own warm-up out of what it returns (120
        // samples, unannounced). Measure it: it is whatever the packets hold that didn't come out.
        let missing = claimed - (output.count - start) / 2 / stream.channels
        return (0...stream.preSkip).contains(missing) ? missing : 0
    }
}

/// Builds an uncompressed 16-bit WAV file in memory: a header, then the samples, interleaved,
/// one value per channel per moment.
enum WAVFile {
    static let headerSize = 44

    /// The header for `dataSize` bytes of samples, for the samples to be appended to.
    static func header(dataSize: Int, channels: Int, sampleRate: Double) -> Data {
        var file = Data(capacity: headerSize)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        file.append(contentsOf: "RIFF".utf8)
        // Clamped, not converted: a value out of range would stop the app, where a wrong header
        // only makes a file that doesn't play. (Callers keep them in range already.)
        let rate = sampleRate.isFinite ? Int(min(max(sampleRate, 0), 1_000_000)) : 0
        append(UInt32(clamping: 36 + dataSize))
        file.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))                               // size of the format block
        append(UInt16(1))                                // PCM
        append(UInt16(clamping: channels))
        append(UInt32(clamping: rate))
        append(UInt32(clamping: rate * channels * 2))    // bytes per second
        append(UInt16(clamping: channels * 2))           // bytes per sample frame
        append(UInt16(16))                               // bits per sample
        file.append(contentsOf: "data".utf8)
        append(UInt32(clamping: dataSize))
        return file
    }

    /// Rewrites the header of a file whose samples have been appended, for their number.
    static func setDataSize(of file: inout Data, channels: Int, sampleRate: Double) {
        let header = header(dataSize: file.count - headerSize, channels: channels, sampleRate: sampleRate)
        file.replaceSubrange(0..<headerSize, with: header)
    }
}
