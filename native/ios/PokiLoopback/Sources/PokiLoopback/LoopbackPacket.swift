import Foundation

public enum LoopbackPacket {
    /// Reflects only TCP between this tunnel's interface and its local developer endpoint.
    public static func reflect(_ packet: Data) -> Data? {
        guard packet.withUnsafeBytes(isLocalTCPPacket) else { return nil }
        var reflected = packet
        reflected.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            // Only the last octet differs between the two validated addresses.
            // Swapping them preserves the IPv4 and TCP checksum sums.
            bytes.swapAt(15, 19)
        }
        return reflected
    }

    private static func isLocalTCPPacket(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard bytes.count >= 40, bytes[0] >> 4 == 4 else { return false }
        let headerLength = Int(bytes[0] & 0x0f) * 4
        let totalLength = Int(bytes[2]) * 256 + Int(bytes[3])
        let fragments = UInt16(bytes[6]) * 256 + UInt16(bytes[7])
        guard headerLength >= 20, totalLength == bytes.count,
              headerLength + 20 <= totalLength, fragments & 0x3fff == 0,
              bytes[9] == 6,
              bytes[12..<16].elementsEqual([10, 7, 0, 2]),
              bytes[16..<20].elementsEqual([10, 7, 0, 1]) else { return false }
        let tcpHeaderLength = Int(bytes[headerLength + 12] >> 4) * 4
        return tcpHeaderLength >= 20 && headerLength + tcpHeaderLength <= totalLength
    }
}
