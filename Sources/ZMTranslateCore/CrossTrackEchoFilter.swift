import Foundation

/// Deduplicates speakerphone acoustic leakage from system audio into the microphone track in dual-track mode.
public final class CrossTrackEchoFilter {
    private struct RecentSystemUtterance {
        let normalized: String
        let tokens: Set<String>
        let timestamp: Date
    }

    private var recentSystem: [RecentSystemUtterance] = []
    private let windowSec: TimeInterval

    public init(windowSec: TimeInterval = 7.0) {
        self.windowSec = windowSec
    }

    public func reset() {
        recentSystem.removeAll()
    }

    public func recordSystemUtterance(_ text: String, at now: Date = Date()) {
        prune(now: now)
        let norm = Self.normalize(text)
        guard norm.count >= 4 else { return }
        recentSystem.append(
            RecentSystemUtterance(normalized: norm, tokens: Self.tokenize(norm), timestamp: now)
        )
        if recentSystem.count > 8 {
            recentSystem.removeFirst(recentSystem.count - 8)
        }
    }

    /// Returns true if a microphone transcript closely duplicates a recent system-audio utterance
    /// (indicative of laptop speaker leakage into the mic). If the user has an enrolled voiceprint
    /// and the mic utterance clearly matches the user's own voice, we do NOT suppress it (e.g. shadowing/repeating).
    public func isLikelyLeakedEcho(
        micText: String,
        micVoiceprintScore: Float?,
        voiceprintThreshold: Float,
        at now: Date = Date()
    ) -> Bool {
        prune(now: now)
        guard !recentSystem.isEmpty else { return false }

        // If biometric confirms the user themselves spoke it, allow intentional repetition
        if let vpScore = micVoiceprintScore, vpScore >= voiceprintThreshold {
            return false
        }

        let norm = Self.normalize(micText)
        guard norm.count >= 4 else { return false }
        let micTokens = Self.tokenize(norm)

        for sys in recentSystem {
            if norm == sys.normalized {
                return true
            }
            if norm.count >= 6 && (sys.normalized.contains(norm) || norm.contains(sys.normalized)) {
                return true
            }
            let overlap = Self.jaccard(micTokens, sys.tokens)
            if overlap >= 0.70 {
                return true
            }
        }
        return false
    }

    private func prune(now: Date) {
        recentSystem.removeAll { now.timeIntervalSince($0.timestamp) > windowSec }
    }

    public static func normalize(_ text: String) -> String {
        let lowered = text.lowercased()
        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        let filtered = lowered.unicodeScalars.map { allowed.contains($0) ? Character($0) : Character(" ") }
        return String(filtered)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func tokenize(_ normalized: String) -> Set<String> {
        var result = Set<String>()
        for word in normalized.split(separator: " ") {
            let s = String(word)
            // Split CJK runs into individual characters so Chinese overlap works accurately
            if s.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
                for ch in s { result.insert(String(ch)) }
            } else {
                result.insert(s)
            }
        }
        return result
    }

    private static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let inter = a.intersection(b).count
        let union = a.union(b).count
        return union > 0 ? Double(inter) / Double(union) : 0
    }
}
