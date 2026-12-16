// Puente mínimo para comprobar firmas Ed25519 desde Objective-C (CryptoKit solo existe en Swift).
// Se compila como objeto estático y se enlaza dentro del ejecutable (ver build.sh).
import Foundation
import CryptoKit

@_cdecl("bc_ed25519_verify")
public func bc_ed25519_verify(_ pub: UnsafePointer<UInt8>, _ msg: UnsafePointer<UInt8>?, _ len: Int, _ sig: UnsafePointer<UInt8>) -> Int32 {
    guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: Data(bytes: pub, count: 32)) else { return 0 }
    let message = (msg != nil && len > 0) ? Data(bytes: msg!, count: len) : Data()
    return key.isValidSignature(Data(bytes: sig, count: 64), for: message) ? 1 : 0
}
