import Foundation

extension DeckLocation {
    /// iCloud Drive's own container.
    public static let iCloudDriveStorage = "com~apple~CloudDocs"

    /// The place of the PDF at `url` as every device names it (ADR 0025). Paths under
    /// "Library/Mobile Documents" name their container. A Mac that keeps Desktop and Documents in
    /// iCloud shows those folders under the home folder, while iPad and iPhone see them in iCloud
    /// Drive as the folders "Desktop" and "Documents": such a file gets that place. Any other
    /// place is local.
    /// - Parameters:
    ///   - isICloudItem: The URL's resource values say it is an iCloud item.
    ///   - homeDirectory: The user's home folder (not the app's container).
    public init(url: URL, isICloudItem: Bool, homeDirectory: URL?) {
        let parsed = DeckLocation(url: url)
        guard parsed.storage == nil, isICloudItem, let homeDirectory,
              let folders = Self.folders(of: url, below: homeDirectory),
              let top = folders.first, Self.desktopAndDocuments.contains(top)
        else {
            self = parsed
            return
        }
        self.init(fileName: url.lastPathComponent, storage: Self.iCloudDriveStorage, folderNames: folders)
    }

    private static let desktopAndDocuments: Set<String> = ["Desktop", "Documents"]

    /// The folders from `home` down to the file, or `nil` if the file is not below `home`.
    private static func folders(of url: URL, below home: URL) -> [String]? {
        let homeComponents = home.standardizedFileURL.pathComponents
        let folders = url.standardizedFileURL.deletingLastPathComponent().pathComponents
        guard folders.count > homeComponents.count, Array(folders.prefix(homeComponents.count)) == homeComponents else {
            return nil
        }
        return Array(folders.dropFirst(homeComponents.count))
    }
}
