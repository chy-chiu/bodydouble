import AppKit
import BodyDoubleCore
import Foundation

// R5: chat and summaries on the Claude API (spec §12.5). Read tools answer from local data; write
// tools become a pending proposal that the user confirms. Without an API key the v1 local chat runs.

extension MenuAppState {
    var claudeChatAvailable: Bool { textClient.hasAPIKey }

    private var claude: ClaudeClient { textClient }

    private var chatModel: String {
        let model = (try? store?.fetchSetting(key: "model_chat", as: String.self)) ?? ClaudeClient.defaultModel
        return textProviderSettings.resolvedModel(model)
    }

    func sendClaudeChat(_ text: String) {
        guard let store else { return }
        do {
            let session = try ensureChatSession()
            let user = ChatMessage(sessionID: session.id, role: .user, text: text, relatedGoalID: activeGoalContext?.id)
            try store.save(chatMessage: user)
            let history = chatMessages.suffix(10).map { ChatTurn(role: $0.role == .user ? "user" : "assistant", text: $0.text) }
            chatMessages.append(user)
            let client = claude
            let model = chatModel
            Task {
                var reply: String
                var tools: [String] = []
                do {
                    let result = try await client.chat(model: model, history: history, userText: text) { [weak self] name, input in
                        let data = (try? JSONSerialization.data(withJSONObject: input)) ?? Data("{}".utf8)
                        return await self?.chatToolResult(name: name, inputData: data) ?? "{}"
                    }
                    reply = result.text
                    tools = result.toolsUsed
                    if let proposal = result.proposals.last.flatMap(makeProposal) {
                        pendingProposal = proposal
                        if reply.isEmpty { reply = "Proposed: \(proposal.summary). Confirm it below if you want it." }
                    }
                } catch {
                    reply = "Claude chat failed: \(error). Your data is unchanged."
                }
                let assistant = ChatMessage(
                    sessionID: session.id, role: .assistant, text: String(reply.prefix(4000)),
                    relatedGoalID: activeGoalContext?.id,
                    toolCallsJSON: tools.isEmpty ? nil : tools.joined(separator: ","),
                    modelIdentifier: model
                )
                try? store.save(chatMessage: assistant)
                chatMessages.append(assistant)
            }
        } catch {
            productError = "Chat could not save its history: \(error)"
        }
    }

    // MARK: Read tools

    func chatToolResult(name: String, inputData: Data) -> String {
        let input = (try? JSONSerialization.jsonObject(with: inputData) as? [String: Any]) ?? [:]
        let days = max((input["days"] as? Int) ?? 1, 1)
        let since = Calendar.current.date(byAdding: .day, value: -(days - 1), to: Calendar.current.startOfDay(for: Date())) ?? Date()
        let iso = ISO8601DateFormatter()
        switch ChatToolName(rawValue: name) {
        case .getTodayPlan:
            let units = day.units.sorted { $0.position < $1.position }.map(unitJSON)
            return json(["day_state": day.state.rawValue, "plan_committed": day.plan?.committedAt != nil, "units": units])
        case .getUnit:
            guard let id = (input["id"] as? String).flatMap(UUID.init(uuidString:)),
                  let unit = day.unit(id) ?? (try? store?.fetchUnit(id: id)) ?? nil else { return json(["error": "no such unit"]) }
            var object = unitJSON(unit)
            object["last_on_task"] = unit.lastOnTaskContext?.displayText(now: Date())
            return json(object)
        case .getStrikes:
            let strikes = ((try? store?.fetchStrikes(since: since)) ?? []).suffix(200).map { strike -> [String: Any] in
                ["at": iso.string(from: strike.at), "target": DayController.displayName(strike.target), "strike_number": strike.strikeNumber,
                 "seconds_to_return": strike.timeToReturnSeconds as Any, "source": strike.source.rawValue]
            }
            return json(["strikes": strikes])
        case .getEstimateAccuracy:
            let units = (try? store?.fetchUnits(since: since)) ?? []
            let result = EstimateCalibrator.multipliers(units).map { kind, value -> [String: Any] in
                ["kind": kind.rawValue, "multiplier": value.multiplier, "units": value.sampleCount, "enough_data": value.isReady]
            }
            return json(["by_kind": result])
        case .getTodaySummary:
            day.refreshMetrics()
            var object: [String: Any] = [:]
            if let metrics = day.todayV2, let data = try? JSONEncoder().encode(metrics),
               let decoded = try? JSONSerialization.jsonObject(with: data) { object["v2"] = decoded }
            object["return_trend"] = day.returnTrend.sentence ?? ""
            if let v1 = todayMetrics {
                object["v1_minutes"] = ["on_task": v1.onTaskMinutes, "distracted": v1.distractedMinutes, "idle": v1.idleMinutes]
            }
            return json(object)
        case .getRecentDistractionEpisodes:
            let limit = min(max((input["limit"] as? Int) ?? 10, 1), 50)
            let episodes = LocalChatTools(snapshot: snapshot).getRecentDistractionEpisodes(limit: limit).map { episode -> [String: Any] in
                ["started_at": iso.string(from: episode.startedAt), "category": episode.category.rawValue, "stage": episode.highestInterventionStage]
            }
            return json(["episodes": episodes])
        case .getRules:
            return json(["rules": rules.map { ["type": $0.type.rawValue, "pattern": $0.pattern, "enabled": $0.enabled, "instant_block": $0.instantBlock] }])
        case .proposeUnitChange, .proposeBlocklistRule, .none:
            return json(["error": "not a read tool"])
        }
    }

    private func unitJSON(_ unit: WorkUnit) -> [String: Any] {
        let iso = ISO8601DateFormatter()
        return [
            "id": unit.id.uuidString, "title": unit.title, "goal": unit.goal, "first_step": unit.firstStep as Any,
            "kind": unit.kind.rawValue, "planned_start": iso.string(from: unit.plannedStart), "minutes": unit.plannedMinutes,
            "status": unit.status.rawValue, "checkin": unit.checkin?.rawValue as Any, "note": unit.checkinNote ?? unit.skipReason ?? "",
            "strikes": unit.strikes
        ]
    }

    private func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Proposals (confirmed by the user before anything changes)

    private func makeProposal(_ call: ChatToolCall) -> ChatWriteProposal? {
        let input = (try? JSONSerialization.jsonObject(with: Data(call.inputJSON.utf8)) as? [String: Any]) ?? [:]
        let summary = String((input["summary"] as? String ?? call.name).prefix(200))
        switch ChatToolName(rawValue: call.name) {
        case .proposeUnitChange: return ChatWriteProposal(kind: .unitChange, summary: summary, payloadJSON: call.inputJSON)
        case .proposeBlocklistRule: return ChatWriteProposal(kind: .blocklistRule, summary: summary, payloadJSON: call.inputJSON)
        default: return nil
        }
    }

    func applyV2Proposal(_ proposal: ChatWriteProposal) throws {
        let input = (try JSONSerialization.jsonObject(with: Data(proposal.payloadJSON.utf8)) as? [String: Any]) ?? [:]
        switch proposal.kind {
        case .unitChange:
            guard let id = (input["unit_id"] as? String).flatMap(UUID.init(uuidString:)), let unit = day.unit(id) else {
                throw NSError(domain: "BodyDouble", code: 2, userInfo: [NSLocalizedDescriptionKey: "That session is not in today's plan."])
            }
            if input["action"] as? String == "skip" {
                day.skipUnit(id, reason: input["reason"] as? String ?? "Skipped from chat")
            } else {
                var draft = DraftUnit(unit)
                if let title = input["title"] as? String, !title.isEmpty { draft.title = title }
                if let goal = input["goal"] as? String, !goal.isEmpty { draft.goal = goal }
                if let first = input["first_step"] as? String { draft.firstStep = first }
                if let minutes = input["minutes"] as? Int { draft.minutes = min(max(minutes, 10), 120) }
                let others = day.units.filter { $0.status == .planned }.map { $0.id == id ? draft : DraftUnit($0) }
                day.commit(drafts: others, brainDump: day.plan?.brainDump ?? "")
            }
        case .replan:
            throw NSError(domain: "BodyDouble", code: 3, userInfo: [NSLocalizedDescriptionKey: "Re-planning is turned off; change single sessions instead."])
        case .blocklistRule:
            guard let domain = input["domain"] as? String else { return }
            feed.addFeedRule(domain: domain)
            feed.pushEnforcementState()
        default:
            break
        }
    }

    // MARK: Summaries

    /// Daily summary from Claude using aggregates only (no screenshots, no raw titles).
    func claudeDailySummary(aggregateJSON: String) async -> (summary: String, adjustment: Double, reason: String)? {
        guard claudeChatAvailable else { return nil }
        struct Output: Decodable { var summary: String; var adjustment: Double; var reason: String }
        let schema = #"{"type":"object","additionalProperties":false,"required":["summary","adjustment","reason"],"properties":{"summary":{"type":"string"},"adjustment":{"type":"number"},"reason":{"type":"string"}}}"#
        do {
            let output = try await claude.structured(
                Output.self, model: chatModel,
                system: "Write a short end-of-day reflection for one person from precomputed aggregates. Observations first, then at most one hedged pattern. No diagnosis, no causal claims, no markdown. adjustment is a score nudge from -5 to 5 with a one-line reason.",
                user: "Aggregates JSON:\n\(aggregateJSON)",
                effort: .medium, schemaJSON: schema, maxTokens: 4000, timeout: 60
            )
            return (output.summary, min(max(output.adjustment, -5), 5), output.reason)
        } catch {
            appendLog("Claude daily summary failed; using the local path: \(error)")
            return nil
        }
    }

    func claudeWeeklySummary(aggregateJSON: String) async -> String? {
        guard claudeChatAvailable else { return nil }
        do {
            return try await claude.text(
                model: chatModel,
                system: "Write a concise weekly reflection for one person from precomputed aggregates. Observations and possible patterns, uncertainty-aware, no diagnosis, no causal claims, plain text, under 150 words.",
                user: "Aggregates JSON:\n\(aggregateJSON)",
                effort: .medium
            )
        } catch {
            appendLog("Claude weekly summary failed; using the local path: \(error)")
            return nil
        }
    }
}
