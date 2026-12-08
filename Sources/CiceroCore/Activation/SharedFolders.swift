import Foundation

extension ActivationEngine {
    public static func inSharedAppFolders(_ faces: [LibraryFace], records: ActivationRecords) -> Set<String> {
        var shared: [String: Bool] = [:]
        var paths: Set<String> = []
        for face in faces where face.app != nil && !face.isAdobeFonts && records.appFolderOrigins[face.face.path] == nil {
            let folder = (face.face.path as NSString).deletingLastPathComponent
            let isShared = shared[folder] ?? isSharedFolder(folder)
            shared[folder] = isShared
            if isShared { paths.insert(face.face.path) }
        }
        return paths
    }

    public static func isSharedFolder(_ folder: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        if cloudService(syncing: url) != nil { return true }
        let paths = [url.standardizedFileURL.path, url.resolvingSymlinksInPath().path].map { $0 + "/" }
        if dropboxFolders(home: home).contains(where: { root in paths.contains { $0.hasPrefix(root + "/") } }) { return true }
        if let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey]), values.volumeIsLocal == false { return true }
        return false
    }

    private static func dropboxFolders(home: URL) -> [String] {
        let info = home.appendingPathComponent(".dropbox/info.json")
        guard let data = try? Data(contentsOf: info),
              let accounts = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return [] }
        return accounts.values.compactMap { ($0 as? [String: Any])?["path"] as? String }.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
    }
}
