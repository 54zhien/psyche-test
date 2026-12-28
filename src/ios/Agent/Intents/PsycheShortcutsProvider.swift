import AppIntents

// Keep this provider available from iOS 16 so Swift selects the compatible
// AppShortcut initializer. Localize phrases in each AppShortcuts.strings.
struct PsycheShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskPsycheIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Ask \(.applicationName) a question",
                "Talk to \(.applicationName)",
                "New \(.applicationName) chat",
            ],
            shortTitle: "Ask Psyche",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: QuickTaskIntent(),
            phrases: [
                "Run a \(.applicationName) quick task",
                "Use \(.applicationName) quick task",
            ],
            shortTitle: "Quick Task",
            systemImageName: "bolt.fill"
        )
        AppShortcut(
            intent: SendPromptIntent(),
            phrases: [
                "Send a prompt to \(.applicationName)",
                "Ask \(.applicationName) something",
                "Start a \(.applicationName) task",
            ],
            shortTitle: "Send Prompt",
            systemImageName: "message.fill"
        )
        AppShortcut(
            intent: GetSessionStatusIntent(),
            phrases: [
                "Get \(.applicationName) session status",
                "Check \(.applicationName) task",
            ],
            shortTitle: "Session Status",
            systemImageName: "info.circle.fill"
        )
        AppShortcut(
            intent: ListSessionsIntent(),
            phrases: [
                "List \(.applicationName) sessions",
                "Show \(.applicationName) chats",
            ],
            shortTitle: "List Sessions",
            systemImageName: "list.bullet"
        )
        AppShortcut(
            intent: FollowUpSessionIntent(),
            phrases: [
                "Follow up a \(.applicationName) session",
                "Continue a \(.applicationName) session",
            ],
            shortTitle: "Follow Up",
            systemImageName: "arrowshape.turn.up.left.fill"
        )
        // RetryRunIntent stays in All Actions because its parameter dependency crashes iOS 16 here.
        AppShortcut(
            intent: OpenSessionIntent(),
            phrases: [
                "Open a \(.applicationName) session",
            ],
            shortTitle: "Open Session",
            systemImageName: "arrow.up.right.square"
        )
        AppShortcut(
            intent: OpenWebAppIntent(),
            phrases: ["Open a local page in \(.applicationName)"],
            shortTitle: "Open Local Web Page",
            systemImageName: "globe"
        )
    }
}
