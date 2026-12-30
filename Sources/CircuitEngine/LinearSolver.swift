import Foundation

enum LinearSolver {
    struct Solution {
        var values: [Double]
        /// Unknowns with no usable pivot: the matrix is singular in these columns.
        var singular: [Int]
    }

    /// Solves `A x = b` in-place on a flat contiguous row-major `n × n` matrix by Gaussian
    /// elimination with partial pivoting, reusing `x` and `singular` buffers to avoid heap
    /// allocations inside Newton-Raphson loops.
    /// A column without a pivot is reported rather than silently treated as solved.
    static func solve(
        _ a: inout [Double],
        _ b: inout [Double],
        size n: Int,
        into x: inout [Double],
        singular: inout [Int]
    ) {
        singular.removeAll(keepingCapacity: true)
        if x.count != n {
            x = [Double](repeating: 0, count: n)
        }
        guard n > 0 else { return }

        a.withUnsafeMutableBufferPointer { aBuf in
            b.withUnsafeMutableBufferPointer { bBuf in
                x.withUnsafeMutableBufferPointer { xBuf in
                    let ap = aBuf.baseAddress!
                    let bp = bBuf.baseAddress!
                    let xp = xBuf.baseAddress!

                    for col in 0..<n {
                        var pivot = col
                        var maxVal = abs(ap[col * n + col])
                        if col + 1 < n {
                            for row in (col + 1)..<n {
                                let v = abs(ap[row * n + col])
                                if v > maxVal {
                                    maxVal = v
                                    pivot = row
                                }
                            }
                        }

                        let colBase = col * n
                        if pivot != col {
                            let pivBase = pivot * n
                            for k in col..<n {
                                let tmp = ap[pivBase + k]
                                ap[pivBase + k] = ap[colBase + k]
                                ap[colBase + k] = tmp
                            }
                            let tmpB = bp[pivot]
                            bp[pivot] = bp[col]
                            bp[col] = tmpB
                        }

                        let p = ap[colBase + col]
                        guard abs(p) > 1e-15, p.isFinite else {
                            singular.append(col)
                            continue
                        }

                        if col + 1 < n {
                            for row in (col + 1)..<n {
                                let rowBase = row * n
                                let factor = ap[rowBase + col] / p
                                if factor == 0 {
                                    continue
                                }
                                ap[rowBase + col] = 0
                                for k in (col + 1)..<n {
                                    ap[rowBase + k] -= factor * ap[colBase + k]
                                }
                                bp[row] -= factor * bp[col]
                            }
                        }
                    }

                    for row in stride(from: n - 1, through: 0, by: -1) {
                        let rowBase = row * n
                        var sum = bp[row]
                        if row + 1 < n {
                            for k in (row + 1)..<n {
                                sum -= ap[rowBase + k] * xp[k]
                            }
                        }
                        let diag = ap[rowBase + row]
                        let value = abs(diag) > 1e-15 ? sum / diag : 0
                        xp[row] = value.isFinite ? value : 0
                    }
                }
            }
        }
    }

    /// Convenience wrapper for solving a flat row-major `n × n` matrix and returning a `Solution`.
    static func solve(_ a: inout [Double], _ b: inout [Double], size n: Int) -> Solution {
        var x = [Double](repeating: 0, count: n)
        var singular: [Int] = []
        solve(&a, &b, size: n, into: &x, singular: &singular)
        return Solution(values: x, singular: singular)
    }

    /// Compatibility wrapper accepting a 2D array by flattening into a contiguous row-major buffer.
    static func solve(_ a: inout [[Double]], _ b: inout [Double]) -> Solution {
        let n = b.count
        var flat = [Double](repeating: 0, count: n * n)
        for row in 0..<n {
            let base = row * n
            for col in 0..<min(n, a[row].count) {
                flat[base + col] = a[row][col]
            }
        }
        return solve(&flat, &b, size: n)
    }
}
