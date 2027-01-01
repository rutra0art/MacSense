import Foundation
import CryptoKit
import Darwin

// Run on the release Mac. Only the public key belongs in application sources.
umask(0o077)
let fm = FileManager.default
let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MacSenseRelease")
let url = dir.appendingPathComponent("release.key")
let args = CommandLine.arguments
let key: Curve25519.Signing.PrivateKey
if args.count == 2 && args[1] == "--init" && !fm.fileExists(atPath:url.path) {
    try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    guard dir.resolvingSymlinksInPath().path == dir.path else { exit(2) }
    key = Curve25519.Signing.PrivateKey()
    try key.rawRepresentation.write(to:url,options:.withoutOverwriting)
    guard chmod(url.path,0o600)==0 else {exit(3)}
} else {
    guard url.resolvingSymlinksInPath().path == url.path else {exit(4)}
    key = try Curve25519.Signing.PrivateKey(rawRepresentation:Data(contentsOf:url))
}
let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
if args.count == 2 && args[1] == "--init" { print(publicKey); exit(0) }
guard args.count == 5, args[4] == publicKey, args[1].wholeMatch(of:/[0-9]+\.[0-9]+\.[0-9]+/) != nil else {exit(5)}
let payload = try Data(contentsOf:URL(fileURLWithPath:args[2]))
let signed = Data(("MacSense update "+args[1]+"\n").utf8) + payload
let sig = try key.signature(for:signed)
guard key.publicKey.isValidSignature(sig,for:signed) else { exit(6) }
try (sig+payload).write(to:URL(fileURLWithPath:args[3]),options:.atomic)
