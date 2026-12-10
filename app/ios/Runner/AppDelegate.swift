import CloudKit
import Flutter
import UIKit

#if canImport(FoundationModels)
import FoundationModels
#endif

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PurlnoteStepReader") {
      StepReader.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PurlnoteCloudSync") {
      CloudSync.register(with: registrar)
    }
  }
}

/// Turns a page of pattern text into steps with Apple's on-device model,
/// for the Steps view. Only the on-device model is used, never Apple's cloud,
/// so the pattern's text stays on the phone.
///
/// Dart side: lib/steps/step_builder.dart (OnDeviceModel), on the channel
/// "purlnote/steps":
///   isAvailable -> Bool
///   readPage(text, section?) -> [[section, label, side, text]]
final class StepReader {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "purlnote/steps", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "isAvailable":
        result(isAvailable())
      case "readPage":
        guard let arguments = call.arguments as? [String: Any], let text = arguments["text"] as? String else {
          result(FlutterError(code: "bad_arguments", message: "readPage needs text", details: nil))
          return
        }
        let section = arguments["section"] as? String
        Task {
          let reply: Any
          do {
            reply = try await readPage(text: text, section: section)
          } catch {
            reply = FlutterError(code: "model_failed", message: error.localizedDescription, details: nil)
          }
          // Flutter expects replies on the main thread.
          DispatchQueue.main.async { result(reply) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  static func isAvailable() -> Bool {
    #if canImport(FoundationModels)
    if #available(iOS 26.0, *) {
      if case .available = SystemLanguageModel.default.availability {
        return true
      }
    }
    #endif
    return false
  }

  static func readPage(text: String, section: String?) async throws -> [[String: String]] {
    #if canImport(FoundationModels)
    if #available(iOS 26.0, *) {
      let session = LanguageModelSession(instructions: instructions)
      let prompt = """
        The pattern so far was in this section: \(section ?? "none").

        Pattern text:
        \(text)
        """
      let response = try await session.respond(to: prompt, generating: PageSteps.self)
      return response.content.steps.map { step in
        ["section": step.section, "label": step.label, "side": step.side, "text": step.text]
      }
    }
    #endif
    throw StepReaderError.unavailable
  }

  static let instructions = """
    You split knitting and crochet pattern text into steps a knitter follows one at a time.
    Each row or round is its own step. Each separate written instruction is its own step.
    Copy the pattern's words and numbers exactly. Never change, add up or leave out a number.
    Keep every size number exactly as written, with all its brackets, for example "88 (96, 104) [112, 120]". Never shorten a size list.
    Keep "repeat" instructions as their own step, worded as in the pattern.
    Leave out page headers, footers, copyright lines, abbreviation lists and photo captions.
    """
}

enum StepReaderError: Error {
  case unavailable
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
struct PageSteps {
  @Guide(description: "Every instruction on the page, in order: one per row, round or separate instruction.")
  var steps: [ModelStep]
}

@available(iOS 26.0, *)
@Generable
struct ModelStep {
  @Guide(description: "The section heading this step belongs to, such as Body or Sleeves. Empty if none.")
  var section: String

  @Guide(description: "The row or round label as written, such as Row 14, Rnd 3 or Rows 3-4. Empty if not a row.")
  var label: String

  @Guide(description: "RS or WS if the pattern says which side. Otherwise empty.")
  var side: String

  @Guide(description: "The instruction itself, copied exactly, without the row label.")
  var text: String
}
#endif


/// The knitter's private iCloud storage for Purlnote, through CloudKit. Only
/// they can read it; Purlnote has no server and can't see it.
///
/// Each synced document is one record of type "Doc" in the zone "Purlnote",
/// named like "project_r123". Its JSON is in "payload" (or in the file
/// "payloadFile" when it's large), and an imported PDF is in the file "file".
///
/// Dart side: lib/cloud/cloud_store.dart (ChannelCloudStore), on the channel
/// "purlnote/cloud":
///   status -> "available" | "noAccount" | "restricted" | "unknown"
///   fetchChanges(token?) -> {records: [{name, payload}], deleted: [name], token}
///   save(records: [{name, payload, filePath?}])
///   delete(names: [name])
///   downloadFile(name) -> path?
final class CloudSync {
  static let container = CKContainer(identifier: "iCloud.com.danaadylova.purlnote")
  static var database: CKDatabase { container.privateCloudDatabase }
  static let zoneID = CKRecordZone.ID(zoneName: "Purlnote", ownerName: CKCurrentUserDefaultName)
  static let recordType = "Doc"

  /// Payloads larger than this go in a file, under CloudKit's record limit.
  static let largePayload = 700_000

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "purlnote/cloud", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      let arguments = call.arguments as? [String: Any] ?? [:]
      Task {
        let reply: Any?
        do {
          switch call.method {
          case "status":
            reply = await status()
          case "fetchChanges":
            reply = try await fetchChanges(token: arguments["token"] as? String)
          case "save":
            try await save(arguments["records"] as? [[String: Any]] ?? [])
            reply = nil
          case "delete":
            try await delete(arguments["names"] as? [String] ?? [])
            reply = nil
          case "downloadFile":
            reply = try await downloadFile(name: arguments["name"] as? String ?? "")
          default:
            reply = FlutterMethodNotImplemented
          }
        } catch let error as CKError where error.code == .changeTokenExpired {
          reply = FlutterError(code: "token_expired", message: error.localizedDescription, details: nil)
        } catch {
          reply = FlutterError(code: "cloud_failed", message: error.localizedDescription, details: nil)
        }
        DispatchQueue.main.async { result(reply) }
      }
    }
  }

  static func status() async -> String {
    do {
      switch try await container.accountStatus() {
      case .available: return "available"
      case .noAccount: return "noAccount"
      case .restricted: return "restricted"
      default: return "unknown"
      }
    } catch {
      return "unknown"
    }
  }

  /// Creates the "Purlnote" zone the first time; afterwards it's already there.
  static func ensureZone() async throws {
    if UserDefaults.standard.bool(forKey: "purlnote_cloud_zone_ready") { return }
    _ = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
    UserDefaults.standard.set(true, forKey: "purlnote_cloud_zone_ready")
  }

  static func fetchChanges(token encoded: String?) async throws -> [String: Any] {
    try await ensureZone()
    var token: CKServerChangeToken? = nil
    if let encoded, let data = Data(base64Encoded: encoded) {
      token = try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
    }
    var records: [[String: Any]] = []
    var deleted: [String] = []
    var moreComing = true
    while moreComing {
      let page = try await fetchPage(since: token)
      records += page.records
      deleted += page.deleted
      token = page.token
      moreComing = page.moreComing
    }
    var reply: [String: Any] = ["records": records, "deleted": deleted]
    if let token, let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true) {
      reply["token"] = data.base64EncodedString()
    }
    return reply
  }

  /// Collects one page of changes. A class, so the operation's callbacks
  /// can add to it from CloudKit's queue.
  private final class Page: @unchecked Sendable {
    var records: [[String: Any]] = []
    var deleted: [String] = []
    var token: CKServerChangeToken?
    var moreComing = false
    init(token: CKServerChangeToken?) { self.token = token }
  }

  private static func fetchPage(since token: CKServerChangeToken?) async throws -> Page {
    let page = Page(token: token)
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      let configuration = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
      configuration.previousServerChangeToken = token
      // PDFs ("file") are left in iCloud until they're opened.
      configuration.desiredKeys = ["payload", "payloadFile"]
      let operation = CKFetchRecordZoneChangesOperation(
        recordZoneIDs: [zoneID],
        configurationsByRecordZoneID: [zoneID: configuration]
      )
      operation.recordWasChangedBlock = { _, result in
        if case .success(let record) = result {
          page.records.append(["name": record.recordID.recordName, "payload": payload(of: record)])
        }
      }
      operation.recordWithIDWasDeletedBlock = { recordID, _ in
        page.deleted.append(recordID.recordName)
      }
      operation.recordZoneChangeTokensUpdatedBlock = { _, token, _ in
        if let token { page.token = token }
      }
      operation.recordZoneFetchResultBlock = { _, result in
        if case .success(let done) = result {
          page.token = done.serverChangeToken
          page.moreComing = done.moreComing
        }
      }
      operation.fetchRecordZoneChangesResultBlock = { result in
        switch result {
        case .success:
          continuation.resume()
        case .failure(let error):
          continuation.resume(throwing: error)
        }
      }
      operation.qualityOfService = .userInitiated
      database.add(operation)
    }
    return page
  }

  private static func payload(of record: CKRecord) -> String {
    if let asset = record["payloadFile"] as? CKAsset, let url = asset.fileURL,
      let text = try? String(contentsOf: url, encoding: .utf8)
    {
      return text
    }
    return record["payload"] as? String ?? ""
  }

  static func save(_ items: [[String: Any]]) async throws {
    if items.isEmpty { return }
    try await ensureZone()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("purlnote-cloud", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var records: [CKRecord] = []
    for item in items {
      guard let name = item["name"] as? String, let text = item["payload"] as? String else { continue }
      let record = CKRecord(recordType: recordType, recordID: CKRecord.ID(recordName: name, zoneID: zoneID))
      if text.utf8.count > largePayload {
        let url = folder.appendingPathComponent("\(name).json")
        try text.write(to: url, atomically: true, encoding: .utf8)
        record["payloadFile"] = CKAsset(fileURL: url)
        record["payload"] = ""
      } else {
        record["payload"] = text
      }
      if let path = item["filePath"] as? String, FileManager.default.fileExists(atPath: path) {
        record["file"] = CKAsset(fileURL: URL(fileURLWithPath: path))
      }
      records.append(record)
    }
    // Only the fields set above change, so a PDF already in iCloud stays.
    let (saved, _) = try await database.modifyRecords(saving: records, deleting: [], savePolicy: .changedKeys)
    for (_, result) in saved {
      if case .failure(let error) = result { throw error }
    }
  }

  static func delete(_ names: [String]) async throws {
    if names.isEmpty { return }
    let ids = names.map { CKRecord.ID(recordName: $0, zoneID: zoneID) }
    let (_, deleted) = try await database.modifyRecords(saving: [], deleting: ids)
    for (_, result) in deleted {
      if case .failure(let error) = result, (error as? CKError)?.code != .unknownItem { throw error }
    }
  }

  /// Copies the record's PDF to a temporary file and returns its path.
  static func downloadFile(name: String) async throws -> String? {
    let id = CKRecord.ID(recordName: name, zoneID: zoneID)
    let results = try await database.records(for: [id], desiredKeys: ["file"])
    guard case .success(let record)? = results[id], let asset = record["file"] as? CKAsset,
      let source = asset.fileURL
    else { return nil }
    let target = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).pdf")
    try? FileManager.default.removeItem(at: target)
    try FileManager.default.copyItem(at: source, to: target)
    return target.path
  }
}
