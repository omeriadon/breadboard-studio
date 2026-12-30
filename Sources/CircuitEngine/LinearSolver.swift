import Foundation

enum LinearSolver {
    struct Solution {
        var values: [Double]
        /// Unknowns with no usable pivot: the matrix is singular in these columns.
        var singular: [Int]
    }

    /// Solves `A x = b` by Gaussian elimination with partial pivoting.
    /// A column without a pivot is reported rather than silently treated as solved.
    static func solve(_ a: inout [[Double]], _ b: inout [Double]) -> Solution {
        let n = b.count
        var singular: [Int] = []
        for col in 0..<n {
            var pivot = col
            for row in (col + 1)..<max(n, col + 1) where abs(a[row][col]) > abs(a[pivot][col]) {
                pivot = row
            }
            if pivot != col {
                a.swapAt(pivot, col)
                b.swapAt(pivot, col)
            }
            let p = a[col][col]
            guard abs(p) > 1e-15, p.isFinite else {
                singular.append(col)
                continue
            }
            let pivotRow = a[col]
            for row in (col + 1)..<max(n, col + 1) {
                let factor = a[row][col] / p
                if factor == 0 {
                    continue
                }
                for k in col..<n {
                    a[row][k] -= factor * pivotRow[k]
                }
                b[row] -= factor * b[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for row in stride(from: n - 1, through: 0, by: -1) {
            var sum = b[row]
            for k in (row + 1)..<max(n, row + 1) {
                sum -= a[row][k] * x[k]
            }
            let value = abs(a[row][row]) > 1e-15 ? sum / a[row][row] : 0
            x[row] = value.isFinite ? value : 0
        }
        return Solution(values: x, singular: singular)
    }
}
