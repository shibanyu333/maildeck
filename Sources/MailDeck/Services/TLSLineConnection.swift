import Foundation
import Network

/// Minimal async TCP/TLS buffered byte stream built on Network.framework.
final class TLSLineConnection {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "com.shibanyu.maildeck.nw")
    private var buffer = Data()
    private var isClosed = false

    init(host: String, port: Int, useTLS: Bool) throws {
        guard !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw MailClientError.invalidHost
        }
        let params: NWParameters = useTLS ? .tls : .tcp
        self.connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
    }

    func connect(timeoutSeconds: Double = 15) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var resumed = false
            let lock = NSLock()
            func finish(_ result: Result<Void, Error>) {
                lock.lock()
                defer { lock.unlock() }
                guard !resumed else { return }
                resumed = true
                continuation.resume(with: result)
            }

            self.queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                finish(.failure(MailClientError.timeout))
            }

            self.connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(.success(()))
                case .failed(let err):
                    finish(.failure(MailClientError.connectionFailed(err.localizedDescription)))
                case .waiting(let err):
                    // Keep waiting briefly; timeout will trigger if unreachable
                    if case .posix(let code) = err, code == .ECONNREFUSED {
                        finish(.failure(MailClientError.connectionFailed(err.localizedDescription)))
                    }
                case .cancelled:
                    finish(.failure(MailClientError.connectionFailed("连接已取消")))
                default:
                    break
                }
            }
            self.connection.start(queue: self.queue)
        }
    }

    func send(_ string: String) async throws {
        try await send(Data(string.utf8))
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error = error {
                    continuation.resume(throwing: MailClientError.connectionFailed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private func receiveMore(minBytes: Int = 1, timeoutSeconds: Double = 20) async throws {
        let chunk: Data = try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let lock = NSLock()
            func finish(_ result: Result<Data, Error>) {
                lock.lock()
                defer { lock.unlock() }
                guard !resumed else { return }
                resumed = true
                continuation.resume(with: result)
            }
            self.queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                finish(.failure(MailClientError.timeout))
            }
            self.connection.receive(minimumIncompleteLength: minBytes, maximumLength: 65536) { data, _, isComplete, error in
                if let error = error {
                    finish(.failure(MailClientError.connectionFailed(error.localizedDescription)))
                    return
                }
                if let data = data, !data.isEmpty {
                    finish(.success(data))
                    return
                }
                if isComplete {
                    finish(.failure(MailClientError.connectionFailed("服务器已断开连接")))
                    return
                }
                finish(.failure(MailClientError.connectionFailed("读取到空数据")))
            }
        }
        buffer.append(chunk)
    }

    func readLine(timeoutSeconds: Double = 20) async throws -> String {
        while true {
            if let lfIndex = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex...lfIndex]
                buffer.removeSubrange(buffer.startIndex...lfIndex)
                var raw = Data(lineData)
                if raw.last == 0x0A { raw.removeLast() }
                if raw.last == 0x0D { raw.removeLast() }
                return String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) ?? ""
            }
            try await receiveMore(timeoutSeconds: timeoutSeconds)
        }
    }

    func readBytes(count: Int, timeoutSeconds: Double = 30) async throws -> Data {
        while buffer.count < count {
            try await receiveMore(timeoutSeconds: timeoutSeconds)
        }
        let endIdx = buffer.index(buffer.startIndex, offsetBy: count)
        let data = Data(buffer[buffer.startIndex..<endIdx])
        buffer.removeSubrange(buffer.startIndex..<endIdx)
        return data
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        connection.cancel()
    }
}
