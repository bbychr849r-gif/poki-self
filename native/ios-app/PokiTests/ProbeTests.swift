import Darwin
import XCTest
@testable import Poki

final class ProbeTests: XCTestCase {
    func testConnectedSilentPortReturnsWithin300Milliseconds() async throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { throw POSIXError(.init(rawValue: errno)!) }
        defer { close(listener) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        var length = socklen_t(address.sin_len)
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                guard Darwin.bind(listener, socketAddress, length) == 0,
                      listen(listener, 1) == 0,
                      getsockname(listener, socketAddress, &length) == 0,
                      fcntl(listener, F_SETFL, O_NONBLOCK) == 0 else {
                    throw POSIXError(.init(rawValue: errno)!)
                }
            }
        }

        let port = UInt16(bigEndian: address.sin_port)
        let clock = ContinuousClock()
        let start = clock.now
        let result = await probe(label: "silent listener", host: "127.0.0.1", port: port)
        let elapsed = start.duration(to: clock.now)

        XCTAssertEqual(result.outcome, "connected", result.detail)
        let peer = accept(listener, nil, nil)
        guard peer >= 0 else { return XCTFail("No connection reached the listener") }
        close(peer)
        XCTAssertLessThan(elapsed, .milliseconds(300))
    }
}
