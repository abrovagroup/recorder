import Foundation

/// Spojení s Macem. Hodnoty se do aplikace vkládají až při podpisu na Macu (RecorderConfig.plist),
/// v repozitáři ani v sestavení z GitHubu nejsou.
struct AppConfig: Sendable {
    let hosts: [String]
    let port: Int
    let token: String
    let pin: String
    let name: String

    static func load(bundle: Bundle = .main) -> AppConfig? {
        guard let url = bundle.url(forResource: "RecorderConfig", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let token = plist["token"] as? String,
              let pin = plist["pin"] as? String,
              let port = plist["port"] as? Int,
              let hosts = plist["hosts"] as? [String], !hosts.isEmpty
        else { return nil }
        return AppConfig(hosts: hosts, port: port, token: token, pin: pin.lowercased(),
                         name: plist["name"] as? String ?? "Mac")
    }
}
