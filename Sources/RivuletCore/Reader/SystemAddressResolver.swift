#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

import Foundation
import NIOPosix

// The C enum import differs between platforms: `SOCK_STREAM` is a struct with a `rawValue` on the
// glibc Linux this project builds against, and the plain `Int32` the musl C module exports, which
// is what the Static Linux SDK reads. Darwin exports the integer too. So the value is named once
// here, with the two shapes separated by which C module the platform has. This is checked by the
// static build in `Scripts/build-release.sh`, not by a pin: on the glibc CI the first branch is the
// only one the compiler can see, so no test here can show the musl half.
private let streamSocketType: Int32 = {
    #if canImport(Musl)
    return SOCK_STREAM
    #elseif os(Linux)
    return Int32(SOCK_STREAM.rawValue)
    #else
    return SOCK_STREAM
    #endif
}()
private let tcpProtocol: Int32 = Int32(IPPROTO_TCP)

/// The system resolver (`getaddrinfo`), the production end of the ``AddressResolver`` seam.
///
/// The blocking libc call runs on NIO's shared thread pool. A cancelled fetch stops
/// waiting immediately. A lookup already in libc finishes there and frees its own result.
///
/// Its answer is validated once and pinned, which is what keeps the HTTP client from resolving the
/// name again. The hermetic suite cannot call it against a network, so its test uses a numeric
/// host, which `getaddrinfo` answers from the string itself without contacting anything.
public struct SystemAddressResolver: AddressResolver, Sendable {
    /// Creates a resolver.
    public init() {}

    /// Resolves `host` without a service name; only addresses are returned.
    public func resolve(host: String) async throws -> [NetworkAddress] {
        let pending = PendingLookup()
        return try await withTaskCancellationHandler {
            try await NIOThreadPool.singleton.runIfActive(eventLoop: MultiThreadedEventLoopGroup.singleton.any()) {
                try pending.checkCancellation()
                return try lookup(host: host)
            }.get()
        } onCancel: {
            pending.cancel()
        }
    }

    // Keep cancellation local to this lookup. Cancelling the async thread-pool API
    // after a worker takes the job can leave its work ID in the pool's cancellation set.
    // The lock protects the flag only. It is never held across a blocking lookup.
    private final class PendingLookup: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        func cancel() { lock.withLock { cancelled = true } }

        func checkCancellation() throws {
            if lock.withLock({ cancelled }) { throw CancellationError() }
        }
    }

    private func lookup(host: String) throws -> [NetworkAddress] {
        var hints = addrinfo()
        hints.ai_flags = 0
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = streamSocketType
        hints.ai_protocol = tcpProtocol

        var answers: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &answers) == 0 else {
            throw FetchError.hostnameResolution(host)
        }
        defer {
            if let answers {
                freeaddrinfo(answers)
            }
        }

        var addresses: [NetworkAddress] = []
        var entry = answers
        while let current = entry {
            if let address = addressBytes(from: current) {
                addresses.append(address)
            }
            entry = current.pointee.ai_next
        }
        return addresses
    }

    /// Reads the address bytes. The raw layout of `in_addr` and `in6_addr` is the address in
    /// network order, which is the order the canonical text form needs. Copy inside the closure
    /// because the raw buffer is valid only for the duration of `withUnsafeBytes`.
    private func addressBytes(from info: UnsafeMutablePointer<addrinfo>) -> NetworkAddress? {
        guard let socket = info.pointee.ai_addr else {
            return nil
        }
        switch Int32(info.pointee.ai_family) {
        case Int32(AF_INET):
            let bytes = socket.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) }
            }
            return bytes.count == 4 ? .ipv4(bytes) : nil
        case Int32(AF_INET6):
            let bytes = socket.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }
            }
            return bytes.count == 16 ? .ipv6(bytes) : nil
        default:
            return nil
        }
    }
}
