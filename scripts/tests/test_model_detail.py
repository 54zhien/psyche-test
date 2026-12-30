"""Exercise the actual settings sheet's save path with an in-memory provider store."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

if __package__:
    from .test_chat_review import method, sqlite_flags, src
else:
    from test_chat_review import method, sqlite_flags, src


SHEET = "Views/Providers/ProviderInstanceDetailSheets.swift"


def scheduler_fixture():
    # Use the shipping job types, archive and atomic writer. Substitute only
    # the registry, UIKit launch state and archive location.
    registry = src("Agent/Jobs/AgentJobRegistry.swift")
    jobs = registry[registry.index("enum AgentJobOrigin:"):registry.index("@MainActor\nfinal class AgentJobRegistry")]
    path = "Agent/Jobs/ScheduledJobPersistence.swift"
    persistence = src(path)
    archive = persistence[persistence.index("    private struct Archive:"):persistence.index("    private let logger")]
    save = method(path, "func saveNow()").replace("guard restored", "writes += 1\n        guard restored")
    return jobs + r'''
struct HelperModelIdentity {}
struct CancellationFlag { func cancel() {} }
struct ScheduledPresetToolCall: Codable {}
@MainActor final class AgentJobRegistry {
    static let shared = AgentJobRegistry()
    static let stuckAfter: TimeInterval = 60
    var jobs: [AgentJob] = []
    func list() -> [AgentJob] { jobs }
}
@MainActor final class ScheduledJobPersistence {
    static let shared = ScheduledJobPersistence()
    let url = URL(fileURLWithPath: CommandLine.arguments[1])
    var restored = false
    var writes = 0
    var saveTask: Task<Void, Never>?
    struct Logger { func error(_ message: String) { print(message) } }
    let logger = Logger()
    var persisted: [String?] {
        let archive = try! JSONDecoder().decode(Archive.self, from: Data(contentsOf: url))
        return archive.jobs.map(\.modelEntryId)
    }
''' + archive + "    @discardableResult\n" + save + "}\n"


def harness():
    # Keep production Codable models and the input binding. Replace SwiftUI
    # storage and the persistent store, which require the iOS runtime.
    sheet = src(SHEET).split("struct ModelEntryDetailSheet:", 1)[1]
    fields = sheet[sheet.index("    @State private var displayName"):sheet.index("    var body:")]
    fields = fields.replace("private var", "var")
    methods = "".join(method(SHEET, "private func " + n + "()")
                      for n in ("loadFromEntry", "resetToDefault", "save"))
    types = src("Providers/LLMTypes.swift")
    llm = types.split("    // [T-anthropic-context-window]", 1)[0]
    models = src("Providers/ModelEntry.swift").split("\nextension ModelEntry {", 1)[0]
    entries = src("Providers/ProviderConfigStore+Entries.swift")
    migration = entries[entries.index("private extension ChatStore {"):entries.index("extension ProviderConfigStore {")]
    update = entries[entries.index("    @discardableResult\n    func updateEntry("):entries.index("    func removeEntry(")]
    bindings = types[types.index("enum SessionModelSource:"):types.index("// MARK: - Session Inference Config")]
    selections = src("Providers/ProviderConfigStore+Selections.swift")
    source = selections[selections.index("extension ModelEntry {"):selections.index("extension ProviderConfigStore {")]
    return llm + r'''
    var capabilities: ModelCapabilities {
        ModelCapabilities(supportedModalities: .textOnly, supportedAuth: [.apiKey])
    }
}
enum ThinkingLevel: String, Codable {
    case low, high
    static func decoded(_ text: String) -> Self? { Self(rawValue: text) }
}
''' + models + r'''
struct Binding<T> {
    var get: () -> T
    var set: (T) -> Void
}
@propertyWrapper final class State<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    init() where Value: ExpressibleByNilLiteral { wrappedValue = nil }
}
func AppLocalized(_ text: String) -> String { text }
''' + bindings + source + r'''
struct Tombstone { let id: String }
struct Config {
    var modelEntries: [ModelEntry]
    var defaultPrimaryEntryId: String?
    var defaultSubEntryId: String?
    var visionEntryId: String?
    var agentLoopModelEntryIds: [String] = []
    var sessionBindings: [String: SessionModelBinding] = [:]
    var deletedModelEntries: [Tombstone] = []
}
final class VoiceSelectionStore {
    static let shared = VoiceSelectionStore()
    var inputEntryId: String?
    var outputEntryId: String?
}
final class SubAgentStore {
    struct Agent { var modelEntryId: String? }
    static let shared = SubAgentStore()
    var subAgents: [Agent] = []
    func upsertSubAgent(_ agent: Agent) { subAgents = [agent] }
}
import SQLite3
actor ChatStore {
    static let shared = ChatStore()
    nonisolated(unsafe) var db: OpaquePointer?
    nonisolated static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    init() {
        precondition(sqlite3_open(":memory:", &db) == SQLITE_OK)
        let sql = """
            CREATE TABLE bots(id TEXT PRIMARY KEY, model_id_override TEXT, updated_at REAL, name TEXT);
            INSERT INTO bots VALUES ('1','local/audio',0,'First'), ('2','local:audio',0,'Second'),
                ('3','other/audio',0,'Other'), ('4',NULL,0,'Inherited');
            """
        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
    deinit { sqlite3_close(db) }
    func rejectBotWrites(_ reject: Bool) {
        let sql = reject
            ? "CREATE TEMP TRIGGER reject BEFORE UPDATE ON bots BEGIN SELECT RAISE(ABORT, 'test'); END"
            : "DROP TRIGGER reject"
        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }
    func overrides() -> [String?] {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        precondition(sqlite3_prepare_v2(db, "SELECT model_id_override FROM bots ORDER BY id", -1, &stmt, nil) == SQLITE_OK)
        var ids: [String?] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            ids.append(sqlite3_column_text(stmt, 0).map { String(cString: $0) })
        }
        return ids
    }
}
@MainActor final class BotStore {
    static let shared = BotStore()
    var overrides: [String?] = []
    var reloads = 0
    func reload() async {
        overrides = await ChatStore.shared.overrides()
        reloads += 1
    }
}
''' + scheduler_fixture() + migration + r'''
@MainActor final class Store {
    var config: Config
    var legacyUuidToCompositeKey: [String: String] = [:]
    var entries: [ModelEntry] {
        get { config.modelEntries }
        set { config.modelEntries = newValue }
    }
    var writes = 0
    init(_ e: ModelEntry) { config = Config(modelEntries: [e]) }
    static func recordTombstone(in list: inout [Tombstone], ids: [String]) {
        list += ids.map(Tombstone.init)
    }
    func entry(for key: String) -> ModelEntry? { entries.first { $0.uuid == key || $0.id == key } }
    func save() { writes += 1 }
''' + update + r'''
}
@MainActor struct Sheet {
    let entry: ModelEntry
    let store: Store
    @State var dismissed = false
    func dismiss() { dismissed = true }
    init(_ entry: ModelEntry) {
        self.entry = entry
        store = Store(entry)
        loadFromEntry()
    }
''' + fields + methods.replace("private func", "func") + r'''
}
let model = LLMModel(id: "demo", displayName: "Demo", provider: "local", contextWindow: 128000)
let entry = ModelEntry(providerInstanceId: "local", model: model, absentSince: Date(timeIntervalSince1970: 123))
let unchanged = Sheet(entry)
await unchanged.save()
precondition(unchanged.dismissed && unchanged.store.writes == 0)

let typed = Sheet(entry)
typed.contextWindowInput.set("128000")
await typed.save()
precondition(typed.store.writes == 1 && typed.store.entries[0].overrides.contextWindow == 128000)
precondition(typed.store.entries[0].absentSince == entry.absentSince)
let cleared = Sheet(typed.store.entries[0])
cleared.contextWindowInput.set("  ")
await cleared.save()
precondition(cleared.store.entries[0].overrides.contextWindow == nil)

var edited = entry
edited.overrides = ModelOverrides(displayName: "Old", maxOutputTokens: 500, contextWindow: 70000,
                                  supportsReasoning: true, temperature: 0.4)
let reset = Sheet(edited)
reset.contextWindowInput.set("9999")
reset.resetToDefault()
await reset.save()
precondition(reset.store.entries[0].overrides.isEmpty)
let respecified = Sheet(edited)
respecified.resetToDefault()
respecified.contextWindowInput.set("128000")
await respecified.save()
precondition(respecified.store.entries[0].overrides == ModelOverrides(contextWindow: 128000))

let refreshed = Sheet(edited)
refreshed.store.entries[0].overrides = ModelOverrides(displayName: "New", maxOutputTokens: 800, temperature: 0.6)
refreshed.store.entries[0].isHidden = true
refreshed.contextWindowInput.set("64000")
refreshed.loadFromEntry()   // Quick Test returns to the same sheet.
await refreshed.save()
precondition(refreshed.store.entries[0].overrides == ModelOverrides(
    displayName: "New", maxOutputTokens: 800, contextWindow: 64000, temperature: 0.6))
precondition(refreshed.store.entries[0].isHidden)

let voice = LLMModel(id: "audio", displayName: "Audio", provider: "local",
                     modalityOverride: [.audioInput, .videoOutput])
let media = ModelEntry(providerInstanceId: "local", model: voice, isCustom: true)
let uneditedVoice = Sheet(media)
await uneditedVoice.save()
precondition(uneditedVoice.store.writes == 0)
let toggles = Sheet(media)
toggles.store.entries[0].overrides.modalityOverride = [.audioInput, .audioOutput, .videoOutput]
toggles.imageInput = true
await toggles.save()
precondition(toggles.store.entries[0].overrides.modalityOverride == [.audioInput, .audioOutput, .videoOutput, .imageInput])
let refs: [String?] = [media.id, media.legacyColonCompositeKey, "other/audio", nil, media.id, media.id, media.id]
let jobs = refs.enumerated().map { i, ref in
    let job = AgentJob(id: String(i), label: nil, title: "Job", origin: i == 5 ? .tool : .cli,
                       trigger: i == 4 ? .immediate : .loop(interval: 60, count: nil),
                       target: .new, prompt: "test", then: .none)
    job.modelEntryId = ref
    return job
}
jobs[0].isEnabled = false
jobs[1].markRunning(sessionId: nil)
jobs[6].markFinished(.done, result: nil)
AgentJobRegistry.shared.jobs = jobs
let schedules = ScheduledJobPersistence.shared
let originalJobs = jobs.map(\.modelEntryId)
let originalBots = await ChatStore.shared.overrides()
let rename = Sheet(media)
rename.store.config.defaultPrimaryEntryId = media.id
rename.store.config.defaultSubEntryId = entry.id
rename.store.config.visionEntryId = media.legacyColonCompositeKey
rename.store.config.agentLoopModelEntryIds = [media.id, entry.id]
rename.store.config.sessionBindings["chat"] = SessionModelBinding(
    sessionId: "chat", primarySource: media.sessionSource, subModelSource: media.sessionSource)
rename.store.config.deletedModelEntries = [Tombstone(id: "local/audio-v2")]
VoiceSelectionStore.shared.inputEntryId = media.id
SubAgentStore.shared.subAgents = [.init(modelEntryId: media.id)]
rename.modelId = "  audio-v2  "
rename.displayName = "Voice v2"
rename.contextWindowInput.set("64000")
rename.isHidden = true
await rename.save()
precondition(!rename.dismissed && rename.duplicateError == "Could not save scheduled task")
precondition(rename.store.entries == [media] && rename.store.writes == 0 && jobs.map(\.modelEntryId) == originalJobs)
let afterFailure = await ChatStore.shared.overrides()
precondition(afterFailure == originalBots && BotStore.shared.reloads == 0)
schedules.restored = true
await ChatStore.shared.rejectBotWrites(true)
await rename.save()
precondition(!rename.dismissed && rename.duplicateError == "Unable to save Bot data to local database.")
precondition(rename.store.entries == [media] && rename.store.writes == 0)
precondition(jobs.map(\.modelEntryId) == originalJobs && schedules.persisted == Array(originalJobs.prefix(4)))
let afterRejectedWrite = await ChatStore.shared.overrides()
precondition(afterRejectedWrite == originalBots && BotStore.shared.reloads == 0)
await ChatStore.shared.rejectBotWrites(false)
let priorWrites = schedules.writes
await rename.save()
precondition(rename.dismissed && rename.store.writes == 1)
let saved = rename.store.entries[0]
precondition(saved.id == "local/audio-v2" && saved.uuid == media.uuid && saved.isCustom)
precondition(saved.isHidden && saved.userModifiedAt != nil)
precondition(saved.overrides.displayName == "Voice v2" && saved.overrides.contextWindow == 64000)
precondition(saved.baseModel.modalityOverride == media.baseModel.modalityOverride)
precondition(rename.store.entry(for: media.id) == nil)
precondition(rename.store.legacyUuidToCompositeKey[media.uuid] == saved.id)
precondition(rename.store.updateEntry(saved) && rename.store.writes == 1)
let missing = try await rename.store.updateEntry(media, replacing: media.id)
precondition(!missing && rename.store.writes == 1)
let expectedJobs: [String?] = [saved.id, saved.id, "other/audio", nil, media.id, media.id, media.id]
precondition(jobs.map(\.modelEntryId) == expectedJobs, "scheduled job still points at the old model")
precondition(schedules.writes == priorWrites + 1 && schedules.persisted == Array(expectedJobs.prefix(4)) && !jobs[0].isEnabled)
let expectedBots: [String?] = [saved.id, saved.id, "other/audio", nil]
let dbBots = await ChatStore.shared.overrides()
precondition(dbBots == expectedBots, "persisted Bot overrides still point at the old model")
precondition(BotStore.shared.overrides == expectedBots && BotStore.shared.reloads == 1)
let config = rename.store.config
precondition(config.defaultPrimaryEntryId == saved.id && config.defaultSubEntryId == entry.id)
precondition(config.visionEntryId == saved.id && config.agentLoopModelEntryIds == [saved.id, entry.id])
precondition(config.sessionBindings["chat"]?.primarySource == saved.sessionSource)
precondition(config.sessionBindings["chat"]?.subModelSource == saved.sessionSource)
precondition(config.deletedModelEntries.map(\.id) == [media.id])
precondition(VoiceSelectionStore.shared.inputEntryId == saved.id)
precondition(SubAgentStore.shared.subAgents.first?.modelEntryId == saved.id)
let stale = Sheet(media)
stale.store.entries = []
stale.modelId = "changed"
await stale.save()
precondition(!stale.dismissed && stale.duplicateError != nil && stale.store.writes == 0)
let conflict = Sheet(media)
conflict.store.entries.append(entry)
conflict.modelId = " demo "
await conflict.save()
precondition(!conflict.dismissed && conflict.duplicateError != nil && conflict.store.writes == 0)
let collision = ModelEntry(uuid: media.uuid, providerInstanceId: "local", model: model, isCustom: true)
let overwritten = try await conflict.store.updateEntry(collision, replacing: media.id)
precondition(!overwritten)
precondition(conflict.store.entries == [media, entry] && conflict.store.writes == 0)
precondition(schedules.writes == priorWrites + 1 && BotStore.shared.reloads == 1)
'''


@unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
class ModelDetailTests(unittest.TestCase):
    def test_unchanged_and_explicit_model_overrides(self):
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            swift = tmp / "main.swift"
            swift.write_text(harness(), encoding="utf-8")
            imports, linker = sqlite_flags(tmp)
            subprocess.run(["swiftc", *imports, *linker, swift, "-o", tmp / "sheet"], check=True, timeout=100)
            subprocess.run([tmp / "sheet", tmp / "scheduled-jobs-v1.json"], check=True, timeout=15)
