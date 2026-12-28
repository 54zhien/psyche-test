import Foundation
import os.log

private let logger = AppLogger(category: "SessionFork")

/// Forks a remote session into a local conversation.
@MainActor
final class SessionForkManager {
    static let shared = SessionForkManager()
    private init() {}

    // MARK: - Fork Remote Session

    /// Fork a remote session into a new local session with deep-copied messages.
    func forkSession(remoteSessionId: String, remoteDeviceId: String) async -> ChatSession? {
        let store = ChatStore.shared

        // Load remote session
        let remoteSessions = await store.listRemoteSessions(deviceId: remoteDeviceId)
        guard let remoteSession = remoteSessions.first(where: { $0.id == remoteSessionId }) else {
            logger.error("[Fork] Remote session not found: \(remoteSessionId)")
            return nil
        }

        // Create new local session
        let forkTitle = (remoteSession.title ?? "Untitled") + " (Fork)"
        let targetBotId = remoteSession.botId ?? BotProfile.defaultMainId
        let newSession = await store.createSession(
            modelId: remoteSession.modelId,
            title: forkTitle,
            source: "copy",
            botId: targetBotId
        )

        // Update category if present
        if let category = remoteSession.category {
            await store.updateSessionTitle(newSession.id, title: forkTitle, category: category)
        }

        // Load and deep-copy messages
        let remoteMessages = await store.loadRemoteMessages(sessionId: remoteSessionId, deviceId: remoteDeviceId)
        for msg in remoteMessages {
            let newMsg = RawMessage(
                id: UUID().uuidString,
                sessionId: newSession.id,
                role: msg.role,
                parts: msg.parts,
                createdAt: msg.createdAt,
                tokenUsage: msg.tokenUsage,
                reasoningContent: msg.reasoningContent,
                streamInterruptCount: msg.streamInterruptCount
            )
            await store.appendMessage(newMsg)
        }

        logger.info("[Fork] Forked remote session \(remoteSessionId) → \(newSession.id) (\(remoteMessages.count) messages)")
        NotificationCenter.default.post(name: .sessionDidCreate, object: newSession.id)

        return newSession
    }
}
