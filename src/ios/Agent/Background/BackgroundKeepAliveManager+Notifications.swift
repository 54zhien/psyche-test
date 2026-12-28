import ActivityKit
import AVFoundation
import BackgroundTasks
import Combine
import CoreLocation
import Foundation
import Intents
import SwiftUI
import UserNotifications
import os.log

private let logger = AppLogger(category: "BackgroundKeepAlive")

/// All outward-facing chat surfaces resolve the same public identity. A room
/// worker's session title and prompt are for the agent runtime only.
@MainActor
struct ChatNoticeIdentity {
    let room: BotRoom?
    let bot: BotProfile?
    let title: String
    let isPrivate: Bool
    let conversationID: String

    init(sessionID: String, botID: String? = nil, fallback: String = "") {
        let roster = BotStore.shared
        let group = BotRoomStore.shared.room(forWorker: sessionID)
        let ownerID = group?.memberBotIds.first {
            BotRoom.sessionId(roomId: group?.id ?? "", botId: $0) == sessionID
        } ?? botID
        let owner = ownerID.flatMap { roster.bot(id: $0) }
            ?? roster.bots.first { $0.activeSessionId == sessionID }
        room = group
        bot = owner
        let worker = sessionID.hasPrefix(BotRoom.workerPrefix)
        let locked = SessionLockStore.shared.protectedSessionIds.contains(sessionID)
        isPrivate = locked || owner?.isPrivate == true || (ownerID != nil && owner == nil)
            || (worker && group == nil)
        conversationID = group.map { "group.\($0.id)" } ?? owner.map { "bot.\($0.id)" } ?? sessionID
        if worker {
            let label = AppLocalized("Room")
            let name = group?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            title = name.isEmpty ? label : "\(label) · \(name)"
        } else if let owner {
            title = owner.name
        } else {
            let value = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
            title = value.isEmpty || RawMessage.isInternalBridgeText(value) ? "Psyche" : value
        }
    }

    /// Donate only public messages. If the signing profile lacks Communication
    /// Notifications, keep the original local notification and its actions.
    func communicationContent(_ content: UNNotificationContent) async -> UNNotificationContent {
        guard !isPrivate, !BackgroundKeepAliveManager.shared.liveActivityPrivacyMode,
              let bot, !bot.isPrivate else { return content }
        let portraits = AgentLiveActivityManager.shared
        func person(_ profile: BotProfile, withPortrait: Bool) -> INPerson {
            let image = withPortrait ? portraits.notificationPortrait(of: profile).map { INImage(imageData: $0) } : nil
            return INPerson(personHandle: INPersonHandle(value: profile.id, type: .unknown),
                            nameComponents: nil, displayName: profile.name, image: image,
                            contactIdentifier: nil, customIdentifier: profile.id)
        }
        let members = room?.memberBotIds.compactMap { BotStore.shared.bot(id: $0) }.filter { !$0.isPrivate } ?? []
        let others = members.filter { $0.id != bot.id }.map { person($0, withPortrait: false) }
        let sender = person(bot, withPortrait: true)
        let intent = INSendMessageIntent(
            recipients: others.isEmpty ? nil : others, outgoingMessageType: .outgoingMessageText,
            content: content.body, speakableGroupName: room == nil ? nil : INSpeakableString(spokenPhrase: title),
            conversationIdentifier: conversationID, serviceName: "Psyche", sender: sender, attachments: nil
        )
        if let image = sender.image { intent.setImage(image, forParameterNamed: \.sender) }
        if !members.isEmpty, let group = portraits.roomPortrait(members: members) {
            intent.setImage(INImage(imageData: group), forParameterNamed: \.speakableGroupName)
        }
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        do {
            try await interaction.donate()
            return try content.updating(from: intent)
        } catch {
            logger.info("[BackgroundNotification] communication presentation unavailable: \(error.localizedDescription)")
            return content
        }
    }
}

@MainActor
extension BackgroundKeepAliveManager {
    // MARK: - App Icon Badge

    /// Update the app-icon badge: the live count of running agent sessions
    /// plus the notifications posted while the user was away (see
    /// `AppBadge.total`). When the user has turned the task-notifications
    /// toggle off, running sessions are not counted — Apple HIG treats badge
    /// as a notification affordance, so it inherits that gate. Coming back
    /// to the app clears the unseen part (`clearUnseenBadge`).
    func refreshActiveTaskBadge() {
        refreshActiveTaskBadge(
            sessions: SessionActivityTracker.shared.busySessions,
            enabled: backgroundNotificationsEnabled
        )
    }

    func refreshActiveTaskBadge(sessions: Set<String>, enabled: Bool) {
        let total = AppBadge.total(runningSessions: sessions.count, notificationsEnabled: enabled,
                                   unseenNotifications: unseenBadgeCount)
        UNUserNotificationCenter.current().setBadgeCount(total) { err in
            if let err {
                logger.error("[Badge] setBadgeCount failed: \(err.localizedDescription)")
            }
        }
    }

    // [T-mac-dock-badge] The badge used to be written two ways: this refresh
    // SET it to the running count, and each notification ADDED one to whatever
    // the icon showed. The next refresh (any busy-set change) overwrote the
    // additions, so finished tasks fell off the count. On iPhone the app is
    // usually suspended right after a task ends, which hid it; on a Mac it keeps
    // running. One ledger now: the badge is always recomputed from both parts.

    static let unseenBadgeKey = "appBadgeUnseenNotificationCount"

    /// Notifications posted while the user was away, not yet seen. Persisted so
    /// a relaunch in the background does not reset the icon to the running count.
    var unseenBadgeCount: Int {
        get { UserDefaults.standard.integer(forKey: Self.unseenBadgeKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.unseenBadgeKey) }
    }

    /// Count one more notification the user has not seen. Returns the new badge
    /// total for the notification's `content.badge`.
    @discardableResult
    func noteUnseenNotification() -> Int {
        unseenBadgeCount += 1
        refreshActiveTaskBadge()
        let total = AppBadge.total(runningSessions: SessionActivityTracker.shared.busySessions.count,
                                   notificationsEnabled: backgroundNotificationsEnabled,
                                   unseenNotifications: unseenBadgeCount)
        logger.info("[Badge] unseen notification -> unseen=\(unseenBadgeCount) total=\(total)")
        return total
    }

    /// The user is back in the app: what was posted while away has been seen.
    /// The running count stays.
    func clearUnseenBadge() {
        if unseenBadgeCount != 0 {
            logger.info("[Badge] user returned -> clearing unseen=\(unseenBadgeCount)")
        }
        unseenBadgeCount = 0
        refreshActiveTaskBadge()
    }

    // MARK: - User Attention (Mac frontmost)

    /// Whether the user is not looking at Psyche — the gate for "tell them when
    /// it is done" notifications and the badge.
    var userIsAway: Bool {
        UserAttention.isAway(appState: UIApplication.shared.applicationState,
                             onMac: ProcessInfo.processInfo.isiOSAppOnMac,
                             macAppIsFrontmost: macAppIsFrontmost)
    }

    func observeMacFrontmost() {
        guard ProcessInfo.processInfo.isiOSAppOnMac else { return }
        let center = NotificationCenter.default
        for (name, frontmost) in [(UserAttention.macDidBecomeActive, true), (UserAttention.macDidResignActive, false)] {
            center.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.macFrontmostChanged(frontmost) }
                .store(in: &cancellables)
        }
    }

    func macFrontmostChanged(_ frontmost: Bool) {
        guard frontmost != macAppIsFrontmost else { return }
        macAppIsFrontmost = frontmost
        logger.info("[Badge] mac frontmost=\(frontmost) running=\(SessionActivityTracker.shared.busySessions.count) unseen=\(unseenBadgeCount)")
        // Coming back to the window is the Mac's "opened the app": scenePhase
        // never turns .active again there, so PsycheApp's clear does not run.
        if frontmost { clearUnseenBadge() }
    }

    // MARK: - Background Task Notifications

    /// Notification category for background task completion.
    static let bgTaskCategoryId = "BACKGROUND_TASK"

    /// Post a local notification when a background task completes.
    /// - Parameters:
    ///   - sessionTitle: Session/conversation title (shown as notification title)
    ///   - responseSummary: Truncated assistant response text (shown as notification body)
    ///   - sessionId: The session ID for tap-to-open navigation
    ///   - outcome: completed / failed / interrupted (see the method below)
    /// Content-free notification body:
    /// "1 task completed · 2m 15s". The duration is appended only when a start
    /// time is available (a Live Activity run was in flight); otherwise the body
    /// degrades to just the count, per spec — no extra time tracking is added.
    static func privacyNotificationBody(outcome: BackgroundTurnOutcome, startedAt: Date?) -> String {
        let base: String
        switch outcome {
        case .failed: base = AppLocalized("1 task failed")
        case .interrupted: base = AppLocalized("1 task paused")
        case .completed: base = AppLocalized("1 task completed")
        }
        guard let startedAt else { return base }
        let elapsed = Int(Date().timeIntervalSince(startedAt).rounded())
        guard elapsed > 0 else { return base }
        let formatted: String
        if elapsed >= 3600 {
            formatted = String(format: "%dh %dm", elapsed / 3600, (elapsed % 3600) / 60)
        } else if elapsed >= 60 {
            formatted = String(format: "%dm %ds", elapsed / 60, elapsed % 60)
        } else {
            formatted = String(format: "%ds", elapsed)
        }
        return "\(base) · \(formatted)"
    }

    /// Scheduled firings update the existing notification in place. Finish
    /// preparing communication content before the task releases background time.
    func postBackgroundTaskNotification(sessionTitle: String, responseSummary: String, sessionId: String,
                                        botID: String? = nil, outcome: BackgroundTurnOutcome = .completed,
                                        wasBackground: Bool? = nil, scheduledJobId: String? = nil) async {
        guard backgroundNotificationsEnabled, wasBackground ?? userIsAway else { return }

        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        let category = UNNotificationCategory(identifier: Self.bgTaskCategoryId, actions: [],
                                              intentIdentifiers: ["INSendMessageIntent"])
        NotificationCategoryCenter.shared.register([category])

        let identity = ChatNoticeIdentity(sessionID: sessionId, botID: botID, fallback: sessionTitle)
        let content = UNMutableNotificationContent()
        let status: String
        switch outcome {
        case .failed: status = AppLocalized("Task failed")
        case .interrupted: status = AppLocalized("Paused")
        case .completed: status = AppLocalized("Completed")
        }
        let redacted = liveActivityPrivacyMode || identity.isPrivate
        if redacted {
            content.title = "Psyche"
            content.body = Self.privacyNotificationBody(outcome: outcome, startedAt: nil)
        } else {
            content.title = identity.title
            content.threadIdentifier = identity.conversationID
            if outcome != .completed { content.subtitle = status }
            content.body = responseSummary.isEmpty ? status : responseSummary
        }
        content.sound = .default
        content.categoryIdentifier = Self.bgTaskCategoryId
        content.userInfo = ["sessionId": sessionId]

        let identifier = BackgroundTaskNotificationID.make(sessionId: sessionId, scheduledJobId: scheduledJobId, now: Date())
        var isNewEntry = true
        if scheduledJobId != nil {
            let delivered = await center.deliveredNotifications()
            isNewEntry = !delivered.contains { $0.request.identifier == identifier }
        }
        if isNewEntry { content.badge = NSNumber(value: noteUnseenNotification()) }
        let presented = redacted ? content : await identity.communicationContent(content)
        let request = UNNotificationRequest(identifier: identifier, content: presented, trigger: nil)
        do {
            try await center.add(request)
        } catch {
            // A re-signed app can lose the communication entitlement. Never
            // drop the alert or increment the badge twice on fallback.
            guard presented !== content else {
                logger.error("[BackgroundNotification] Failed to post: \(error.localizedDescription)")
                return
            }
            do {
                try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            } catch {
                logger.error("[BackgroundNotification] Failed to post: \(error.localizedDescription)")
            }
        }
    }
}
