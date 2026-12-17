import BodyDoubleCore
import SwiftUI

/// Sorts apps and sites into use groups (UseCase). Known ones come from the built-in list; the
/// rest are sent to Claude in small batches (names only, no titles or content) and remembered,
/// so each one is decided once and keeps its colour.
@MainActor
final class UseCaseClassifier: ObservableObject {
    static let shared = UseCaseClassifier()

    weak var app: MenuAppState?
    @Published private(set) var learned: [String: UseCase] = [:]
    private var pending: Set<String> = []
    private var asked: Set<String> = []
    private var scheduled = false

    func load(app: MenuAppState) {
        self.app = app
        learned = (try? app.store?.fetchSetting(key: "context_use_cases", as: [String: UseCase].self)) ?? [:]
    }

    func useCase(for context: String) -> UseCase {
        if let known = UseCase.builtIn(for: context) { return known }
        if let learned = learned[context] { return learned }
        if !asked.contains(context) { pending.insert(context); scheduleAsk() }
        return .other
    }

    private func scheduleAsk() {
        guard !scheduled else { return }
        scheduled = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            scheduled = false
            await ask()
        }
    }

    private func ask() async {
        guard let app, app.claudeChatAvailable, !pending.isEmpty else { return }
        let batch = Array(pending.prefix(40))
        pending.subtract(batch)
        asked.formUnion(batch)
        if let result = await app.classifyUseCases(batch) {
            for (context, useCase) in result where batch.contains(context) { learned[context] = useCase }
            try? app.store?.saveSetting(key: "context_use_cases", value: learned)
        }
        if !pending.isEmpty { scheduleAsk() }
    }
}

extension MenuAppState {
    /// Asks Claude which group each app or site name belongs to.
    func classifyUseCases(_ names: [String]) async -> [String: UseCase]? {
        struct Item: Decodable { var name: String; var group: String }
        struct Output: Decodable { var items: [Item] }
        let groups = UseCase.allCases.map(\.rawValue)
        let schema = """
        {"type":"object","additionalProperties":false,"required":["items"],"properties":{"items":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["name","group"],"properties":{"name":{"type":"string"},"group":{"type":"string","enum":\(groups)}}}}}}
        """
        let guide = UseCase.allCases.map { "\($0.rawValue): \($0.label)" }.joined(separator: "; ")
        do {
            let output = try await textClient.structured(
                Output.self, model: feed.roastModel,
                system: "Sort each macOS app name or website domain into the group it is most often used for. Groups: \(guide). Use other only when nothing fits. Return every name exactly as given.",
                user: names.joined(separator: "\n"),
                effort: .low, schemaJSON: schema, maxTokens: 2000, timeout: 30
            )
            return Dictionary(output.items.compactMap { item in UseCase(rawValue: item.group).map { (item.name, $0) } },
                              uniquingKeysWith: { first, _ in first })
        } catch {
            appendLog("Use-case sorting failed: \(error)")
            return nil
        }
    }
}
