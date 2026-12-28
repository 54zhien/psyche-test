
import AVFoundation
import Combine
import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UIKit
import os.log

extension AIChatViewModel {
    /// Set thinking level — persists if session exists, otherwise holds in memory.
    func setThinkingLevel(_ level: ThinkingLevel, interactive: Bool = false) {
        let clamped = resolveCurrentEntry()?.chatThinkingLevel(for: level) ?? min(level.chatLevel, .xhigh)
        if let sid = sessionId {
            var cfg = ProviderConfigStore.shared.inferenceConfig(for: sid) ?? SessionInferenceConfig()
            cfg.thinkingLevel = clamped
            if interactive {
                ProviderConfigStore.shared.applyInteractiveEffort(cfg, for: sid)
                // The panel keeps its own live selection. Publishing the entire
                // transcript here would compete with the thumb animation.
                return
            } else {
                ProviderConfigStore.shared.setInferenceConfig(cfg, for: sid)
            }
        } else {
            pendingThinkingLevel = clamped
        }
        if !transitionSuspended { objectWillChange.send() }
    }


    var currentThinkingLevel: ThinkingLevel {
        let stored: ThinkingLevel = {
            if let sid = sessionId, let cfg = ProviderConfigStore.shared.inferenceConfig(for: sid),
               cfg.inheritsThinkingLevel != true {
                return cfg.thinkingLevel
            }
            return pendingThinkingLevel ?? activeBotProfile?.thinkingLevelOverride ?? .low
        }()
        return resolveCurrentEntry()?.chatThinkingLevel(for: stored) ?? min(stored.chatLevel, .xhigh)
    }

    func flushPendingThinkingLevel() {
        guard let pending = pendingThinkingLevel, let sid = sessionId else { return }
        var cfg = ProviderConfigStore.shared.inferenceConfig(for: sid) ?? SessionInferenceConfig()
        cfg.thinkingLevel = pending
        ProviderConfigStore.shared.setInferenceConfig(cfg, for: sid)
        pendingThinkingLevel = nil
    }
}
