// Run on the build host. Keep each project's app and saved data separate
// from the generic Meridian player used for standalone scenes.
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

private struct Project: Decodable { let name: String }

do {
    let input = URL(fileURLWithPath: CommandLine.arguments[1])
    let output = URL(fileURLWithPath: CommandLine.arguments[2])
    let name = try JSONDecoder().decode(Project.self, from: Data(contentsOf: input)).name
    let folded = name.folding(options: .diacriticInsensitive, locale: nil).lowercased()
    let words = folded.split { !$0.isASCII || !($0.isLetter || $0.isNumber) }
    let slug = words.joined(separator: "_")
    let suffix = slug.first?.isNumber == true ? "game_" + slug : slug
    let id = ProcessInfo.processInfo.environment["MERIDIAN_ANDROID_APP_ID"] ?? "org.meridian.games." + suffix
    guard id.wholeMatch(of: #/[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+/#) != nil else {
        FileHandle.standardError.write(Data("Set MERIDIAN_ANDROID_APP_ID to a valid Android application ID.\n".utf8))
        exit(2)
    }

    let template = URL(fileURLWithPath: "Android/AndroidManifest.xml")
    let manifest = try XMLDocument(contentsOf: template)
    guard let root = manifest.rootElement(), let package = root.attribute(forName: "package"),
          let label = root.elements(forName: "application").first?.attribute(forName: "android:label")
    else { throw CocoaError(.fileReadCorruptFile) }
    package.stringValue = id
    let icon = input.deletingLastPathComponent().appendingPathComponent("Icon.png")
    if FileManager.default.fileExists(atPath: icon.path),
       let attribute = XMLNode.attribute(withName: "android:icon", stringValue: "@drawable/game_icon") as? XMLNode {
        root.elements(forName: "application").first?.addAttribute(attribute)
    }
    // AAPT2 interprets escapes and Android resource references after parsing XML.
    label.stringValue = name.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "@", with: "\\@").replacingOccurrences(of: "?", with: "\\?")
    try manifest.xmlData.write(to: output)
    print(id)
} catch {
    FileHandle.standardError.write(Data("Cannot prepare Android manifest: \(error)\n".utf8))
    exit(1)
}
