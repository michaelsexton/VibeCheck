#if canImport(Darwin)
import Accelerate

enum AppleMath: VectorMath {
    static func mean(_ values: [Float]) -> Float { vDSP.mean(values) }
    static func mean(_ values: [Double]) -> Double { vDSP.mean(values) }
    static func rootMeanSquare(_ values: ArraySlice<Float>) -> Float { vDSP.rootMeanSquare(values) }
    static func rootMeanSquare(_ values: [Double]) -> Double { vDSP.rootMeanSquare(values) }
    static func maximum(_ values: ArraySlice<Float>) -> Float { vDSP.maximum(values) }
    static func dot(_ a: [Float], _ b: [Float]) -> Float { vDSP.dot(a, b) }

    static func add(_ a: [Float], _ b: [Float]) -> [Float] { vDSP.add(a, b) }
    static func add(_ values: [Float], to total: inout [Float]) { vDSP.add(total, values, result: &total) }
    static func add(_ offset: Double, _ values: [Double]) -> [Double] { vDSP.add(offset, values) }
    static func subtract(_ a: ArraySlice<Float>, _ b: ArraySlice<Float>) -> [Float] { vDSP.subtract(a, b) }
    static func multiply(_ factor: Float, _ values: [Float]) -> [Float] { vDSP.multiply(factor, values) }
    static func divide(_ values: [Float], _ divisor: Float) -> [Float] { vDSP.divide(values, divisor) }

    static func slidingSum(_ values: [Float], length: Int) -> [Float] { vDSP.slidingWindowSum(values, usingWindowLength: length) }

    static func sumOfRows(_ matrix: [Float], width: Int) -> [Float] {
        var sum = [Float](repeating: 0, count: width)
        guard width > 0 else { return sum }
        matrix.withUnsafeBufferPointer { all in
            for row in 0..<all.count / width { vDSP_vadd(sum, 1, all.baseAddress! + row * width, 1, &sum, 1, vDSP_Length(width)) }
        }
        return sum
    }

    static func product(_ a: [Float], _ b: [Float], rows: Int, columns: Int, shared: Int) -> [Float] {
        var result = [Float](repeating: 0, count: rows * columns)
        vDSP_mmul(a, 1, b, 1, &result, 1, vDSP_Length(rows), vDSP_Length(columns), vDSP_Length(shared))
        return result
    }

    static func doubles(_ values: [Float]) -> [Double] { vDSP.floatToDouble(values) }

    static func floats(halves: Data) -> [Float] {
        var numbers = [Float](repeating: 0, count: halves.count / 2)
        halves.withUnsafeBytes { from in
            numbers.withUnsafeMutableBytes { to in
                let count = vImagePixelCount(halves.count / 2)
                var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: from.baseAddress!), height: 1, width: count, rowBytes: halves.count)
                var target = vImage_Buffer(data: to.baseAddress!, height: 1, width: count, rowBytes: halves.count * 2)
                vImageConvert_Planar16FtoPlanarF(&source, &target, 0)
            }
        }
        return numbers
    }
}
#endif
