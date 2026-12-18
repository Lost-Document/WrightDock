import Foundation

runAll()
if failures == 0 {
    print("All \(checks) checks passed.")
} else {
    print("\(failures) of \(checks) checks failed.")
    exit(1)
}
