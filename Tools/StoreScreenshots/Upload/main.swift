// Uploads the rendered App Store screenshots to App Store Connect (STORE-04, docs/store-screenshots.md).
// Usage: upload --layouts <layouts.json> --images <rendered folder> --bundle-id <id>
//               [--device mac] (repeatable) [--dry-run] [--check]
// --check only checks the images (no network). --dry-run reads App Store Connect and prints what
// would be replaced, without changing anything. Otherwise every planned screenshot set of the
// editable version is replaced: old screenshots deleted, the new ones uploaded in App Store order.
import CryptoKit
import Foundation

let editableStates: Set<String> = ["PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY"]

/// A planned set with the App Store Connect IDs it goes into.
struct Target {
    var plan: SetPlan
    var localizationID: String
    var setID: String?
    var existing: [String]
}

func run() async throws {
    setvbuf(stdout, nil, _IOLBF, 0)
    var options: [String: [String]] = [:], flags: Set<String> = []
    var args = CommandLine.arguments.dropFirst()
    while let key = args.popFirst() {
        guard key.hasPrefix("--") else { throw UploadError("bad argument \(key)") }
        let name = String(key.dropFirst(2))
        if ["dry-run", "check"].contains(name) { flags.insert(name); continue }
        guard let value = args.popFirst() else { throw UploadError("missing value for \(key)") }
        options[name, default: []].append(value)
    }
    func value(_ key: String) throws -> String {
        guard let v = options[key]?.last else { throw UploadError("missing --\(key)") }
        return v
    }

    let layoutsURL = URL(fileURLWithPath: try value("layouts"))
    let layouts = try JSONDecoder().decode(UploadLayouts.self, from: Data(contentsOf: layoutsURL))
    let images = URL(fileURLWithPath: try value("images")).standardizedFileURL
    let (sets, skipped) = try makePlan(layouts: layouts, images: images, devices: options["device"])
    guard !sets.isEmpty else { throw UploadError("no images to upload in \(images.path)") }
    print("\(sets.count) screenshot sets, \(sets.reduce(0) { $0 + $1.images.count }) images checked in \(images.path)")
    for name in skipped { print("  left untouched: \(name)") }
    if flags.contains("check") { return }

    let api = try AppStoreConnect(environment: ProcessInfo.processInfo.environment)
    let bundleID = try value("bundle-id")
    let dryRun = flags.contains("dry-run")

    // 1. Resolve everything before changing anything, so a missing version or locale stops the run early.
    let apps = try await api.list("v1/apps", query: ["filter[bundleId]": bundleID])
    guard let app = apps.first(where: { attributes($0)["bundleId"] as? String == bundleID }), let appID = app["id"] as? String else {
        throw UploadError("no app with bundle ID \(bundleID) in App Store Connect")
    }
    var targets: [Target] = []
    for platform in Set(sets.map(\.platform)).sorted() {
        let versions = try await api.list("v1/apps/\(appID)/appStoreVersions", query: ["filter[platform]": platform])
        let editable = versions.filter {
            let a = attributes($0)
            return editableStates.contains(a["appVersionState"] as? String ?? a["appStoreState"] as? String ?? "")
        }
        guard editable.count == 1, let version = editable.first, let versionID = version["id"] as? String else {
            throw UploadError("\(platform): expected one editable version, found \(editable.count). Create the version in App Store Connect first.")
        }
        print("\(platform): version \(attributes(version)["versionString"] ?? "?")")
        let localizations = try await api.list("v1/appStoreVersions/\(versionID)/appStoreVersionLocalizations")
        for plan in sets where plan.platform == platform {
            guard let localization = localizations.first(where: { attributes($0)["locale"] as? String == plan.locale }),
                  let localizationID = localization["id"] as? String
            else {
                let known = localizations.compactMap { attributes($0)["locale"] as? String }.sorted()
                throw UploadError("\(platform): no localization \(plan.locale) (has \(known.joined(separator: ", ")))")
            }
            let existingSets = try await api.list("v1/appStoreVersionLocalizations/\(localizationID)/appScreenshotSets")
            let set = existingSets.first { attributes($0)["screenshotDisplayType"] as? String == plan.displayType }
            let setID = set?["id"] as? String
            var existing: [String] = []
            if let setID {
                existing = try await api.list("v1/appScreenshotSets/\(setID)/appScreenshots").compactMap { $0["id"] as? String }
            }
            targets.append(Target(plan: plan, localizationID: localizationID, setID: setID, existing: existing))
            print("  \(plan.name) → \(plan.locale) \(plan.displayType): replace \(existing.count) with \(plan.images.count)")
        }
    }
    if dryRun {
        print("Dry run: nothing changed.")
        return
    }

    // 2. Replace set by set. A failed run can simply be started again: it replaces everything anew.
    for target in targets {
        try await replace(target, api: api)
    }
    print("Done: \(targets.count) screenshot sets replaced.")
}

func replace(_ target: Target, api: AppStoreConnect) async throws {
    let plan = target.plan
    let setID: String
    if let id = target.setID {
        setID = id
    } else {
        let created = try await api.call("POST", "v1/appScreenshotSets", body: ["data": [
            "type": "appScreenshotSets",
            "attributes": ["screenshotDisplayType": plan.displayType],
            "relationships": ["appStoreVersionLocalization": ["data": ["type": "appStoreVersionLocalizations", "id": target.localizationID]]],
        ]])
        guard let id = (created["data"] as? JSON)?["id"] as? String else { throw UploadError("\(plan.name): set not created") }
        setID = id
    }
    // Delete first: a set holds at most 10 screenshots, so old and new together may not fit.
    for id in target.existing {
        try await api.call("DELETE", "v1/appScreenshots/\(id)")
    }
    var uploaded: [String] = []
    for url in plan.images {
        let file = try Data(contentsOf: url)
        let reserved = try await api.call("POST", "v1/appScreenshots", body: ["data": [
            "type": "appScreenshots",
            "attributes": ["fileName": url.lastPathComponent, "fileSize": file.count],
            "relationships": ["appScreenshotSet": ["data": ["type": "appScreenshotSets", "id": setID]]],
        ]])
        guard let data = reserved["data"] as? JSON, let id = data["id"] as? String else {
            throw UploadError("\(url.lastPathComponent): no screenshot reserved")
        }
        try await api.upload(file, operations: attributes(data)["uploadOperations"] as? [JSON] ?? [])
        let checksum = Insecure.MD5.hash(data: file).map { String(format: "%02x", $0) }.joined()
        try await api.call("PATCH", "v1/appScreenshots/\(id)", body: ["data": [
            "type": "appScreenshots", "id": id,
            "attributes": ["uploaded": true, "sourceFileChecksum": checksum],
        ]])
        uploaded.append(id)
    }
    try await waitForProcessing(uploaded, of: plan, api: api)
    // Uploads append in order already; setting the order makes it explicit.
    try await api.call("PATCH", "v1/appScreenshotSets/\(setID)/relationships/appScreenshots",
                       body: ["data": uploaded.map { ["type": "appScreenshots", "id": $0] }])
    print("replaced \(plan.name) (\(plan.locale) \(plan.displayType)): \(uploaded.count) images")
}

/// App Store Connect checks each image after the upload; wait until all are COMPLETE, or report why one failed.
func waitForProcessing(_ ids: [String], of plan: SetPlan, api: AppStoreConnect) async throws {
    var pending = Set(ids)
    for _ in 0..<90 where !pending.isEmpty {
        for id in pending.sorted() {
            let shot = try await api.call("GET", "v1/appScreenshots/\(id)")
            let delivery = attributes(shot["data"] as? JSON ?? [:])["assetDeliveryState"] as? JSON ?? [:]
            switch delivery["state"] as? String {
            case "COMPLETE":
                pending.remove(id)
            case "FAILED":
                let errors = (delivery["errors"] as? [JSON] ?? []).map { "\($0["code"] ?? ""): \($0["description"] ?? "")" }
                let name = plan.images[ids.firstIndex(of: id)!].lastPathComponent
                throw UploadError("\(name) was rejected: \(errors.joined(separator: "; "))")
            default:
                break
            }
        }
        if !pending.isEmpty { try await Task.sleep(for: .seconds(2)) }
    }
    guard pending.isEmpty else { throw UploadError("\(plan.name): \(pending.count) images still processing after 3 minutes") }
}

func attributes(_ resource: JSON) -> JSON {
    resource["attributes"] as? JSON ?? [:]
}

do {
    try await run()
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}
