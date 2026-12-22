import Foundation
import Network

public enum Connectivity {
    public static func restorations() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let watching = Task {
                var satisfied = false
                for await path in NWPathMonitor() {
                    let nowSatisfied = path.status == .satisfied
                    if nowSatisfied && !satisfied { continuation.yield() }
                    satisfied = nowSatisfied
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in watching.cancel() }
        }
    }
}
