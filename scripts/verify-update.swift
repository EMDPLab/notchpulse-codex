// Validate exactly the bytes to be published against the app's embedded public key.
// Usage: swift scripts/verify-update.swift <distribution directory> <built app>
import CryptoKit
import Foundation

func require(_ condition: Bool, _ message: String) {
    if !condition {
        FileHandle.standardError.write(Data("Release validation failed. \(message)\n".utf8))
        exit(1)
    }
}

require(CommandLine.arguments.count == 3, "Expected a distribution folder and an app.")
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let app = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let plist = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as! [String: Any]
let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: info["SUPublicEDKey"] as! String)!)
let version = info["CFBundleShortVersionString"] as! String
let build = info["CFBundleVersion"] as! String
let base = "https://github.com/EMDPLab/notchpulse-codex/releases"
require(info["SUFeedURL"] as? String == "\(base)/latest/download/appcast.xml", "Wrong feed URL.")
for setting in ["SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction", "SURequireFeedBundleIdentifier"] {
    require(info[setting] as? Bool == true, "Missing \(setting).")
}

let xml = try Data(contentsOf: folder.appendingPathComponent("appcast.xml"))
guard let trailer = xml.range(of: Data("<!-- sparkle-signatures:".utf8), options: .backwards) else {
    require(false, "Feed has no signature.")
    exit(1)
}
let lines = String(decoding: xml[trailer.lowerBound...], as: UTF8.self).split(separator: "\n")
func value(_ prefix: String) -> String {
    guard let line = lines.first(where: { $0.hasPrefix(prefix) }) else { return "" }
    return String(line.dropFirst(prefix.count))
}
let signed = xml[..<trailer.lowerBound]
require(Int(value("length: ")) == signed.count, "Wrong feed length.")
let signature = Data(base64Encoded: value("edSignature: ")) ?? Data()
require(key.isValidSignature(signature, for: signed), "Invalid feed signature.")

let document = try XMLDocument(data: xml)
func field(_ path: String) throws -> String? {
    let nodes = try document.nodes(forXPath: "/rss/channel/" + path)
    require(nodes.count == 1, "Expected exactly one \(path).")
    return nodes[0].stringValue
}
require(try field("sparkle:bundleIdentifier") == info["CFBundleIdentifier"] as? String, "Wrong bundle.")
require(try field("item/sparkle:version") == build, "Wrong build number.")
require(try field("item/sparkle:shortVersionString") == version, "Wrong version.")
let name = "NotchPulse-\(version)-macOS-arm64.zip"
require(try field("item/enclosure/@url") == "\(base)/download/v\(version)/\(name)", "Wrong archive URL.")
let archive = try Data(contentsOf: folder.appendingPathComponent(name))
require(try field("item/enclosure/@length") == String(archive.count), "Wrong archive length.")
let archiveSignature = Data(base64Encoded: try field("item/enclosure/@sparkle:edSignature") ?? "") ?? Data()
require(key.isValidSignature(archiveSignature, for: archive), "Invalid archive signature.")
print("Verified signed NotchPulse \(version) (\(build)) and feed.")
