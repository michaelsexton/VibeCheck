#if canImport(Darwin)
import CryptoKit
import Foundation

enum AppleHash: Hashing {
    static func md5(_ data: Data) -> Data { Data(Insecure.MD5.hash(data: data)) }
    static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
}
#endif
