"""Compile the real home controls without the device-only iSH binaries."""
from pathlib import Path
import shutil
import sys

ios = Path("src/ios")
views = ios / "Views"
out = Path(sys.argv[1])
app = out / "App"
app.mkdir(parents=True, exist_ok=True)
tests = out / "Tests"
tests.mkdir(exist_ok=True)
shutil.copy(ios / "PsycheUITests/HomeInteractionTests.swift", tests)
for part in ["ContentView/HomeDockHost", "ContentView/HomeDockSurfaces",
             "ContentView/HomeRoster", "ContentView/HomeBotRows", "ContentView/HomeStarStrip",
             "ContentView/HomeTemple", "ContentView/HomeGold",
             "DesignSystem/PsycheEnvironment", "DesignSystem/PsycheArtworkData",
             "DesignSystem/ConversationViewport", "DesignSystem/ConversationArrival", "DesignSystem/PsycheSurfaces",
             "Chat/AIChatView/Composer/Media/FloatingMediaControls",
             "Chat/AIChatView/Composer/ComposerAttachmentPanel", "ContentView/Sheets/ThinkingGoldRail",
             "ContentView/Sheets/ThinkingGoldStream", "ContentView/Sheets/ThinkingGoldStone",
             "DesignSystem/PsycheSettingsRows", "DesignSystem/PsycheEdgeFade", "ContentView/HomeStatusResolver",
             "DesignSystem/PsycheSettingsComponents", "DesignSystem/Components/PsycheStructure", "DesignSystem/PsycheTokens", "DesignSystem/PsycheTypography",
             "Chat/AIChatView/Support/ViewWillDisappearHook", "Chat/AIChatView/Sheets/TokenUsageSheet",
             "ContentView/RoomReplyIndicator", "ContentView/RoomMemberPicker",
             "ContentView/RoomConversationStarters", "DesignSystem/SessionMenuSurfaces",
             "ContentView/RoomMention", "ContentView/RoomMentionField", "DesignSystem/ChatScrollIndicator",
             "ContentView/Sheets/BotThinkingControl", "ContentView/Sheets/ThinkingFlow", "DesignSystem/PsycheChatBubble",
             "DesignSystem/ConversationSendMotion", "DesignSystem/ConversationEdgeFade", "ContentView/RoomScrollPosition", "ContentView/RoomTranscript",
             "DesignSystem/PsycheColors", "DesignSystem/PsycheMotion", "DesignSystem/PsycheHaptics", "DesignSystem/PsycheIconMetrics",
             "DesignSystem/PsycheIcons", "DesignSystem/PsycheGlyphCatalog"]:
    shutil.copy(views / (part + ".swift"), app)

# Keep the real transcript, without presenting a browser in the isolated host.
peer = (views / "ContentView/BotPeerSummary.swift").read_text(encoding="utf-8")
peer = peer[:peer.index("    @State private var messageMenu")] + peer[peer.index("    var body:"):]
peer = peer[:peer.index(", onDismiss:")] + ") {\n" + peer[peer.index("            NavigationStack {"):]
peer = peer[:peer.index("                .modifier(PsycheOpenURLHandler")] + peer[peer.index("                .background(PsycheSettingsCanvas"):]
(app / "BotPeerSummary.swift").write_text(peer, encoding="utf-8", newline="\n")

shutil.copy(views / "ContentView/HomeTemple.metal", app)
for name in ["BotModels", "BotRoomModels", "BotRoomEngine", "BotPeerRoster", "BloubAvatar", "BloubFlatCore", "BloubMotionView", "BloubPortrait", "BloubStyle", "OlympusMotion"]:
    shutil.copy(ios / "Agent/Bots" / (name + ".swift"), app)
for source_file in sorted((views / "Chat/Markdown/IntelligentUI").glob("*.swift")):
    shutil.copy(source_file, app)
shutil.copyfile(Path(__file__).with_name("IntelligentUIFixture.swift.in"), app / "IntelligentUIFixture.swift")
shutil.copyfile(Path(__file__).with_name("RoomMarkdownAdapter.swift.in"), app / "RoomMarkdownAdapter.swift")
types = (ios / "Providers/LLMTypes.swift").read_text(encoding="utf-8")
levels = types[types.index("enum ThinkingLevel:"):types.index("extension LLMModel {", types.index("enum ThinkingLevel:"))]
chat = Path(__file__).with_name("ChatControls.swift.in").read_text(encoding="utf-8")
send = (views / "Chat/AIChatView/AIChatView+Send.swift").read_text(encoding="utf-8")
dots = (views / "Chat/AIChatView/Overlays/SessionLoadingCard.swift").read_text(encoding="utf-8")
composer = (views / "Chat/AIChatView/Composer/ComposerSurface.swift").read_text(encoding="utf-8")
editor = (views / "Chat/ChatInputBar+PastableUITextView.swift").read_text(encoding="utf-8")
support = (views / "Chat/ChatInputBar+Support.swift").read_text(encoding="utf-8")
pastable = (views / "Chat/ChatInputBar+PastableTextView.swift").read_text(encoding="utf-8")
chat += "\n" + support[support.index("extension UIView {"):support.index("extension ContextUsage.Tier")]
chat += "\n" + support[support.index("enum KeyboardDockRules {"):]
chat += "\nenum PastableTextView {\n" + pastable[pastable.index("    static func leavingTransition("):pastable.index("    class Coordinator:")] + "}\n"
voice = (views / "ContentView/RoomVoiceComposerView.swift").read_text(encoding="utf-8")
activity = (ios / "Agent/MessageList/MessageListLayoutSupport.swift").read_text(encoding="utf-8")
label = (views / "Chat/AssistantBlockView.swift").read_text(encoding="utf-8")
selection = (views / "Chat/Markdown/TextKit/SelectableMarkdownTextView+SelectionDismissal.swift").read_text(encoding="utf-8")
chat += "\n" + editor[editor.index("class ComposerEditorTextView"):editor.index("class PastableUITextView")]
chat += "\n" + voice[:voice.index("/// A short line")]
chat += "\n" + activity[activity.index("// BEGIN ChatScrollActivity"):activity.index("// END ChatScrollActivity")]
chat += "\n" + label[label.index("struct BotActivityLabel:"):]
# The fixture uses native Text instead of the Markdown text view.
chat += "\n" + selection[selection.index("final class ConversationSelectionTap"):selection.index("extension SelectableMarkdownTextView")].replace(
    "        (text as? SelectableMarkdownTextView)?.selectionAnchor = nil", "")
chat += "\n" + composer[composer.index("enum PsycheComposerGeometry"):composer.index("    @MainActor\n    static func outerInsets")] + "}\n"
chat += composer[composer.index("struct ComposerInputRowLayout:"):composer.index("struct FloatingCircleButtonSurface:")]
browser = (views / "Rootfs/FileBrowserView.swift").read_text(encoding="utf-8")
chat += "\n" + browser[browser.index("struct FileBrowserBreadcrumb:"):browser.index("struct FileBrowserLoadError:")]
chat += "\n" + dots[dots.index("struct LoadingDotsView:"):dots.index("/// Calm skeleton")]
chat = chat.replace("// SEND ACTION", send[send.index("func performSend("):send.rindex("}")])
(app / "ChatControls.swift").write_text(chat + "\n" + levels, encoding="utf-8", newline="\n")
shutil.copytree(ios / "Assets.xcassets", app / "Assets.xcassets", dirs_exist_ok=True)

home = (views / "ContentView/HomeBotListView.swift").read_text(encoding="utf-8")


def section(start, end):
    first = home.index(start)
    return home[first:home.index(end, first)]


source = Path(__file__).with_name("Fixture.swift.in").read_text(encoding="utf-8")
source = source.replace("// METRICS", section("enum HomeDockMetrics", "extension ContentView"))
overlays = section(".overlay(alignment: .top)", "        .onReceive(SessionActivityTracker")
overlays = overlays[:overlays.rindex("        .overlay(alignment: .top) {")] + overlays[overlays.index("        .ignoresSafeArea(.container"):]
source = source.replace("// OVERLAYS", overlays)
source = source.replace("// SETTINGS", section("private var homeProfileButton", "private func presentNewBot").rstrip().removesuffix("@ViewBuilder"))
source = source.replace("// PRESENT", section("func presentSettings()", "    #if DEBUG"))
layout = (views / "ContentView/ContentView+Layout.swift").read_text(encoding="utf-8")
source += layout[layout.index("enum HomeNavRoute"):layout.index("private let shareLog")]

# Keep the production dock, list, history view and status/filter algorithms.
# Substitute only the live data feeds and persistence in this test host.
source += section("private struct HomeListActions", "        .onReceive(NotificationCenter")
source += "\n    }\n"
source += section("    // MARK: - Rows", "    // MARK: - Persistence Banner")
source += "    func persistenceWarningBanner(_ text: String) -> some View { Text(verbatim: text) }\n}\n"
model = (views / "ContentView/HomeRosterModel.swift").read_text(encoding="utf-8")
# Keep production row updates, ordering and search. The fixture has one live
# session and no external tracker, pending requests, or preview database.
model = model[:model.index("        watch(SessionActivityTracker")] + model[model.index("        watch(BotRoomOrchestrator"):]
model = model[:model.index("        watch(BotStore.shared.homePreviews")] + model[model.index("        watch(SessionBadgeStore"):]
model = model[:model.index("        if sources.contains(.tracker)")] + """
        tracker.active = ["active"]
""" + model[model.index("        if sources.contains(.orchestrator)"):]
model = model.replace("BotStore.shared.homePreviews.entries", "[String: HomeSessionIndex.DirectPreview]()")
(app / "HomeRosterModel.swift").write_text(model, encoding="utf-8", newline="\n")
search = (ios / "Agent/Chat/ChatStore+Search.swift").read_text(encoding="utf-8")
source += search[search.index("enum SearchKeywords"):search.index("// END searchKeywords")]
source = source.replace("// HISTORY HIT", search[search.index("struct HomeHit:"):search.index("    /// The home screen displays")])
formatting = (views / "ContentView/HomeMessageFormatting.swift").read_text(encoding="utf-8")
source += formatting[formatting.index("enum HomeMessageFormatting"):formatting.index("    static func relativeDateImpl")] + "}\n"

# Exercise the actual group settings sheet, including its shared card layout.
room = (views / "ContentView/BotRoomChatView.swift").read_text(encoding="utf-8")
source += room[room.index("struct BotRoomSettingsSheet:"):]
settings = (views / "Settings/SettingsSheet.swift").read_text(encoding="utf-8")
source += settings[settings.index("extension View {\n    func settingsControlRow"):settings.index("struct SettingsRowMenu")]
network = (ios / "Shared/NetworkMonitor.swift").read_text(encoding="utf-8")
source += network[:network.index("// END ContainerDnsSettings")]
rootfs = (views / "Rootfs/RootfsManagementView.swift").read_text(encoding="utf-8")
source += rootfs[rootfs.index("struct ContainerNetworkSection"):rootfs.index("    private func apply()")]
source += """
    private func apply() {}
    private func refreshInUse() { inUse = ["198.18.0.4"] }
}
"""
source += home[home.index("private struct HomeBottomSearchDock"):]
(app / "Fixture.swift").write_text(source, encoding="utf-8", newline="\n")
shutil.copy(Path(__file__).with_name("project.yml"), out)
