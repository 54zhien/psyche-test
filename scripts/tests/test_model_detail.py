"""Exercise the actual settings sheet's save path with an in-memory provider store."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from test_chat_review import method, src


SHEET = "Views/Providers/ProviderInstanceDetailSheets.swift"


def harness():
    # Keep production Codable models and the input binding. Replace SwiftUI
    # storage and the persistent store, which require the iOS runtime.
    sheet = src(SHEET).split("struct ModelEntryDetailSheet:", 1)[1]
    fields = sheet[sheet.index("    @State private var displayName"):sheet.index("    var body:")]
    fields = fields.replace("private var", "var")
    methods = "".join(method(SHEET, "private func " + n + "()")
                      for n in ("loadFromEntry", "resetToDefault", "save"))
    llm = src("Providers/LLMTypes.swift").split("    // [T-anthropic-context-window]", 1)[0]
    models = src("Providers/ModelEntry.swift").split("\nextension ModelEntry {", 1)[0]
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
final class Store {
    var entries: [ModelEntry]
    var writes = 0
    init(_ e: ModelEntry) { entries = [e] }
    func entry(for key: String) -> ModelEntry? { entries.first { $0.uuid == key || $0.id == key } }
    func updateEntry(_ updated: ModelEntry) {
        writes += 1
        entries[entries.firstIndex { $0.id == updated.id }!] = updated
    }
}
struct Sheet {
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
unchanged.save()
precondition(unchanged.dismissed && unchanged.store.writes == 0)

let typed = Sheet(entry)
typed.contextWindowInput.set("128000")
typed.save()
precondition(typed.store.writes == 1 && typed.store.entries[0].overrides.contextWindow == 128000)
precondition(typed.store.entries[0].absentSince == entry.absentSince)
let cleared = Sheet(typed.store.entries[0])
cleared.contextWindowInput.set("  ")
cleared.save()
precondition(cleared.store.entries[0].overrides.contextWindow == nil)

var edited = entry
edited.overrides = ModelOverrides(displayName: "Old", maxOutputTokens: 500, contextWindow: 70000,
                                  supportsReasoning: true, temperature: 0.4)
let reset = Sheet(edited)
reset.contextWindowInput.set("9999")
reset.resetToDefault()
reset.save()
precondition(reset.store.entries[0].overrides.isEmpty)
let respecified = Sheet(edited)
respecified.resetToDefault()
respecified.contextWindowInput.set("128000")
respecified.save()
precondition(respecified.store.entries[0].overrides == ModelOverrides(contextWindow: 128000))

let refreshed = Sheet(edited)
refreshed.store.entries[0].overrides = ModelOverrides(displayName: "New", maxOutputTokens: 800, temperature: 0.6)
refreshed.store.entries[0].isHidden = true
refreshed.contextWindowInput.set("64000")
refreshed.loadFromEntry()   // Quick Test returns to the same sheet.
refreshed.save()
precondition(refreshed.store.entries[0].overrides == ModelOverrides(
    displayName: "New", maxOutputTokens: 800, contextWindow: 64000, temperature: 0.6))
precondition(refreshed.store.entries[0].isHidden)

let voice = LLMModel(id: "audio", displayName: "Audio", provider: "local",
                     modalityOverride: [.audioInput, .videoOutput])
let media = ModelEntry(providerInstanceId: "local", model: voice, isCustom: true)
let uneditedVoice = Sheet(media)
uneditedVoice.save()
precondition(uneditedVoice.store.writes == 0)
let toggles = Sheet(media)
toggles.store.entries[0].overrides.modalityOverride = [.audioInput, .audioOutput, .videoOutput]
toggles.imageInput = true
toggles.save()
precondition(toggles.store.entries[0].overrides.modalityOverride == [.audioInput, .audioOutput, .videoOutput, .imageInput])
let conflict = Sheet(media)
conflict.store.entries.append(entry)
conflict.modelId = " demo "
conflict.save()
precondition(!conflict.dismissed && conflict.duplicateError != nil && conflict.store.writes == 0)
'''


@unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
class ModelDetailTests(unittest.TestCase):
    def test_unchanged_and_explicit_model_overrides(self):
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            swift = tmp / "main.swift"
            swift.write_text(harness(), encoding="utf-8")
            subprocess.run(["swiftc", swift, "-o", tmp / "sheet"], check=True, timeout=100)
            subprocess.run([tmp / "sheet"], check=True, timeout=15)
