import CoreGraphics
import Foundation

/// BlurHash: a couple of dozen characters that stand for a blurred version of an image. Matrix
/// clients send one with each picture so there is something to show while the real one loads.
///
/// The format is a handful of cosine-wave strengths (how much of each broad stripe of colour the
/// image has), written in base 83.
enum BlurHash {
    // MARK: Decoding

    /// The blur a hash stands for, as a small image to be scaled up. Nil if the hash is malformed.
    static func image(from hash: String, width: Int = 32, height: Int = 32) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let characters = Array(hash)
        guard characters.count >= 6, let sizeFlag = decode(characters[0..<1]),
              let quantisedMaximum = decode(characters[1..<2]) else { return nil }
        let componentsX = sizeFlag % 9 + 1
        let componentsY = sizeFlag / 9 + 1
        guard characters.count == 4 + 2 * componentsX * componentsY else { return nil }
        let maximum = Float(quantisedMaximum + 1) / 166

        var colours: [(Float, Float, Float)] = []
        colours.reserveCapacity(componentsX * componentsY)
        for index in 0..<componentsX * componentsY {
            if index == 0 {
                guard let value = decode(characters[2..<6]) else { return nil }
                colours.append((linear(value >> 16), linear((value >> 8) & 255), linear(value & 255)))
            } else {
                guard let value = decode(characters[4 + index * 2..<6 + index * 2]) else { return nil }
                func strength(_ quantised: Int) -> Float { signedPower((Float(quantised) - 9) / 9, 2) * maximum }
                colours.append((strength(value / 361), strength(value / 19 % 19), strength(value % 19)))
            }
        }

        // Separable 2-pass transform: sum along x once for each (x, j), then combine along y.
        let cosX = (0..<width * componentsX).map { index in
            cos(.pi * Float(index / componentsX) * Float(index % componentsX) / Float(width))
        }
        let cosY = (0..<height * componentsY).map { index in
            cos(.pi * Float(index / componentsY) * Float(index % componentsY) / Float(height))
        }

        var horizontal = [(Float, Float, Float)](repeating: (0, 0, 0), count: width * componentsY)
        horizontal.withUnsafeMutableBufferPointer { hBuf in
            cosX.withUnsafeBufferPointer { cxBuf in
                colours.withUnsafeBufferPointer { cBuf in
                    var x = 0
                    while x < width {
                        let xBase = x * componentsX
                        let hRow = x * componentsY
                        var j = 0
                        while j < componentsY {
                            let colourRow = j * componentsX
                            var (r, g, b): (Float, Float, Float) = (0, 0, 0)
                            var i = 0
                            while i < componentsX {
                                let cx = cxBuf[xBase + i]
                                let colour = cBuf[colourRow + i]
                                r += colour.0 * cx
                                g += colour.1 * cx
                                b += colour.2 * cx
                                i += 1
                            }
                            hBuf[hRow + j] = (r, g, b)
                            j += 1
                        }
                        x += 1
                    }
                }
            }
        }

        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        pixels.withUnsafeMutableBufferPointer { pBuf in
            horizontal.withUnsafeBufferPointer { hBuf in
                cosY.withUnsafeBufferPointer { cyBuf in
                    sRGBTable.withUnsafeBufferPointer { lut in
                        @inline(__always) func toByte(_ value: Float) -> UInt8 {
                            if value <= 0 { return 0 }
                            if value >= 1 { return 255 }
                            return lut[Int(value * 4095 + 0.5)]
                        }
                        var y = 0
                        while y < height {
                            let yBase = y * componentsY
                            let rowPixels = y * width * 4
                            var x = 0
                            while x < width {
                                let hRow = x * componentsY
                                var (r, g, b): (Float, Float, Float) = (0, 0, 0)
                                var j = 0
                                while j < componentsY {
                                    let cy = cyBuf[yBase + j]
                                    let stripe = hBuf[hRow + j]
                                    r += stripe.0 * cy
                                    g += stripe.1 * cy
                                    b += stripe.2 * cy
                                    j += 1
                                }
                                let offset = rowPixels + x * 4
                                pBuf[offset] = toByte(r)
                                pBuf[offset + 1] = toByte(g)
                                pBuf[offset + 2] = toByte(b)
                                x += 1
                            }
                            y += 1
                        }
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: Encoding

    /// The hash for an image. Give it a small one (a few dozen pixels across): the result barely
    /// changes with more, and the work grows with every pixel.
    static func hash(for image: CGImage, componentsX: Int = 4, componentsY: Int = 3) -> String? {
        let (width, height) = (image.width, image.height)
        guard width > 0, height > 0, (1...9).contains(componentsX), (1...9).contains(componentsY) else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let cosX = (0..<componentsX * width).map { index in
            cos(.pi * Float(index / width) * Float(index % width) / Float(width))
        }
        let cosY = (0..<componentsY * height).map { index in
            cos(.pi * Float(index / height) * Float(index % height) / Float(height))
        }
        var linearPixels = [(Float, Float, Float)]()
        linearPixels.reserveCapacity(width * height)
        for index in 0..<width * height {
            let offset = index * 4
            linearPixels.append((linear(Int(pixels[offset])),
                                 linear(Int(pixels[offset + 1])),
                                 linear(Int(pixels[offset + 2]))))
        }

        var factors: [(Float, Float, Float)] = []
        factors.reserveCapacity(componentsX * componentsY)
        for j in 0..<componentsY {
            let yBase = j * height
            for i in 0..<componentsX {
                let xBase = i * width
                var (r, g, b): (Float, Float, Float) = (0, 0, 0)
                for y in 0..<height {
                    let cy = cosY[yBase + y]
                    let pixelRow = y * width
                    for x in 0..<width {
                        let basis = cosX[xBase + x] * cy
                        let pixel = linearPixels[pixelRow + x]
                        r += basis * pixel.0
                        g += basis * pixel.1
                        b += basis * pixel.2
                    }
                }
                let scale = (i == 0 && j == 0 ? 1 : 2) / Float(width * height)
                factors.append((r * scale, g * scale, b * scale))
            }
        }

        var hash = encode(componentsX - 1 + (componentsY - 1) * 9, length: 1)
        let waves = factors.dropFirst()
        let maximum: Float
        if let largest = waves.map({ max(abs($0.0), abs($0.1), abs($0.2)) }).max() {
            let quantised = max(0, min(82, Int((largest * 166 - 0.5).rounded(.down))))
            maximum = Float(quantised + 1) / 166
            hash += encode(quantised, length: 1)
        } else {
            maximum = 1
            hash += encode(0, length: 1)
        }
        let average = factors[0]
        hash += encode(sRGB(average.0) << 16 + sRGB(average.1) << 8 + sRGB(average.2), length: 4)
        for wave in waves {
            func quantise(_ value: Float) -> Int {
                max(0, min(18, Int((signedPower(value / maximum, 0.5) * 9 + 9.5).rounded(.down))))
            }
            hash += encode(quantise(wave.0) * 361 + quantise(wave.1) * 19 + quantise(wave.2), length: 2)
        }
        return hash
    }

    // MARK: Pieces

    private static let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~")
    private static let values: [Character: Int] = Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($1, $0) })

    private static func decode(_ characters: ArraySlice<Character>) -> Int? {
        var value = 0
        for character in characters {
            guard let digit = values[character] else { return nil }
            value = value * 83 + digit
        }
        return value
    }

    private static func encode(_ value: Int, length: Int) -> String {
        var (remaining, result) = (value, "")
        for _ in 0..<length {
            result = String(alphabet[remaining % 83]) + result
            remaining /= 83
        }
        return result
    }

    private static let linearTable: [Float] = (0..<256).map { value in
        let v = Float(value) / 255
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    /// A stored colour value (0…255) as an amount of light (0…1).
    private static func linear(_ value: Int) -> Float {
        linearTable[max(0, min(255, value))]
    }

    private static let sRGBTable: [UInt8] = (0..<4096).map { index in
        UInt8(sRGB(Float(index) / 4095))
    }

    private static func sRGBByte(_ value: Float) -> UInt8 {
        if value <= 0 { return 0 }
        if value >= 1 { return 255 }
        return sRGBTable[Int(value * 4095 + 0.5)]
    }

    /// An amount of light as a stored colour value.
    private static func sRGB(_ value: Float) -> Int {
        let v = max(0, min(1, value))
        return Int((v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055) * 255 + 0.5)
    }

    private static func signedPower(_ value: Float, _ exponent: Float) -> Float {
        copysign(pow(abs(value), exponent), value)
    }
}
