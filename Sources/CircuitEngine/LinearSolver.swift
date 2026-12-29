import Foundation

enum LinearSolver {
    /// Solves `A x = b` by Gaussian elimination with partial pivoting.
    static func solve(_ a: inout [[Double]], _ b: inout [Double]) -> [Double] {
        let n = b.count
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
            guard abs(p) > 1e-18 else { continue }
            let pivotRow = a[col]
            for row in (col + 1)..<max(n, col + 1) {
                let factor = a[row][col] / p
                if factor == 0 { continue }
                for k in col..<n { a[row][k] -= factor * pivotRow[k] }
                b[row] -= factor * b[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for row in stride(from: n - 1, through: 0, by: -1) {
            var sum = b[row]
            for k in (row + 1)..<max(n, row + 1) { sum -= a[row][k] * x[k] }
            x[row] = abs(a[row][row]) > 1e-18 ? sum / a[row][row] : 0
        }
        return x
    }
}
