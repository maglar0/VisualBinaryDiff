import Foundation
import VBDCore

/// Background worker for the expensive byte-level renders. Requests are
/// coalesced: while one render is running, only the most recent pending request
/// is kept. Results are delivered on the main thread.
final class DetailEngine {
    private let lock = NSLock()
    private var pending: DetailRequest?
    private var running = false
    private let queue = DispatchQueue(label: "vbd.detail.render", qos: .userInitiated)
    private let completion: (DetailResult) -> Void

    init(completion: @escaping (DetailResult) -> Void) {
        self.completion = completion
    }

    func submit(_ request: DetailRequest) {
        lock.lock()
        pending = request
        let shouldStart = !running
        if shouldStart { running = true }
        lock.unlock()
        if shouldStart {
            queue.async { [weak self] in
                self?.workLoop()
            }
        }
    }

    private func workLoop() {
        while true {
            lock.lock()
            guard let request = pending else {
                running = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()

            let result = renderDetail(request)
            DispatchQueue.main.async { [weak self] in
                self?.completion(result)
            }
        }
    }
}
