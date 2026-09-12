import AppKit
import SwiftUI

struct PendingRequestCard: View {
    @ObservedObject var session: PetSession
    let request: PendingServerRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isResponding {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Resolving…")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.secondary)
            }
            Group {
                switch request.kind {
                case .commandApproval, .fileApproval:
                    ApprovalRequestCard(session: session, request: request)
                case .permissionApproval:
                    PermissionRequestCard(session: session, request: request)
                case .userInput:
                    UserInputRequestCard(session: session, request: request)
                case .mcpElicitation:
                    MCPRequestCard(session: session, request: request)
                case .unsupported:
                    EmptyView()
                }
            }
            .disabled(isResponding)
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.orange.opacity(0.4), lineWidth: 1)
        }
    }

    private var isResponding: Bool {
        session.respondingRequestIDs.contains(request.id)
    }
}

private struct ApprovalRequestCard: View {
    @ObservedObject var session: PetSession
    let request: PendingServerRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(
                request.kind == .commandApproval ? "Command approval" : "File approval",
                systemImage: request.kind == .commandApproval ? "terminal.fill" : "doc.badge.gearshape"
            )
            .font(.subheadline.weight(.semibold))

            ForEach(session.approvalDetails(for: request)) { detail in
                VStack(alignment: .leading, spacing: 3) {
                    Text(detail.label)
                        .font(.caption2.weight(.semibold))
                    Text(detail.value)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
            }

            ViewThatFits {
                HStack { decisionButtons }
                VStack(alignment: .leading) { decisionButtons }
            }
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private var decisionButtons: some View {
        if availableDecisions.isEmpty {
            Text("This approval requires a decision this client cannot represent.")
                .font(.caption2)
                .foregroundStyle(.red)
        } else {
            ForEach(availableDecisions) { decision in
                decisionButton(decision)
            }
        }
    }

    private var availableDecisions: [ApprovalDecision] {
        session.approvalDecisions(for: request)
    }

    @ViewBuilder
    private func decisionButton(_ decision: ApprovalDecision) -> some View {
        switch decision {
        case .accept:
            Button("Allow once") { answer(.accept) }
                .buttonStyle(.borderedProminent)
        case .acceptForSession:
            Button("Allow session") { answer(.acceptForSession) }
        case .decline:
            Button("Decline") { answer(.decline) }
        case .cancel:
            Button("Cancel turn", role: .destructive) { answer(.cancel) }
        }
    }

    private func answer(_ decision: ApprovalDecision) {
        Task { await session.answer(request, with: .approval(decision)) }
    }
}

private struct PermissionRequestCard: View {
    @ObservedObject var session: PetSession
    let request: PendingServerRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Permission request", systemImage: "lock.open.trianglebadge.exclamationmark")
                .font(.subheadline.weight(.semibold))
            if let cwd = request.params["cwd"]?.stringValue {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Working directory")
                        .font(.caption.weight(.semibold))
                    Text(cwd)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            if let reason = request.params["reason"]?.stringValue {
                Text(reason).font(.caption)
            }
            Text(request.requestedPermissions.prettyPrinted)
                .font(.caption2.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))

            HStack {
                Button("Grant turn") {
                    Task {
                        await session.answer(
                            request,
                            with: .grantPermissions(request.requestedPermissions, scope: .turn)
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                Button("Grant session") {
                    Task {
                        await session.answer(
                            request,
                            with: .grantPermissions(request.requestedPermissions, scope: .session)
                        )
                    }
                }
                Button("Deny", role: .destructive) {
                    Task { await session.answer(request, with: .denyPermissions) }
                }
            }
            .controlSize(.small)
        }
    }
}

private struct UserInputQuestion: Identifiable {
    let id: String
    let header: String
    let prompt: String
    let options: [(label: String, description: String)]
    let allowsOther: Bool
    let isSecret: Bool

    init?(_ value: JSONValue) {
        guard let id = value["id"]?.stringValue else { return nil }
        self.id = id
        header = value["header"]?.stringValue ?? "Question"
        prompt = value["question"]?.stringValue ?? ""
        options = value["options"]?.arrayValue?.compactMap { option in
            guard let label = option["label"]?.stringValue else { return nil }
            return (label, option["description"]?.stringValue ?? "")
        } ?? []
        allowsOther = value["isOther"]?.boolValue ?? options.isEmpty
        isSecret = value["isSecret"]?.boolValue ?? false
    }
}

private struct UserInputRequestCard: View {
    @ObservedObject var session: PetSession
    let request: PendingServerRequest
    let questions: [UserInputQuestion]

    @State private var selections: [String: String]
    @State private var freeText: [String: String]

    init(session: PetSession, request: PendingServerRequest) {
        self.session = session
        self.request = request
        questions = request.params["questions"]?.arrayValue?.compactMap(UserInputQuestion.init) ?? []
        _selections = State(
            initialValue: Dictionary(
                uniqueKeysWithValues: questions.map { ($0.id, $0.options.first?.label ?? "") }
            )
        )
        _freeText = State(initialValue: [:])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Codex needs input", systemImage: "questionmark.bubble.fill")
                .font(.subheadline.weight(.semibold))
            if let milliseconds = request.autoResolutionMilliseconds {
                Text("Unanswered questions auto-resolve to the first recommended choice after \(milliseconds) ms.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            ForEach(questions) { question in
                VStack(alignment: .leading, spacing: 5) {
                    Text(question.header).font(.caption.weight(.bold))
                    Text(question.prompt).font(.caption)
                    if !question.options.isEmpty {
                        Picker(
                            question.header,
                            selection: binding(in: $selections, key: question.id)
                        ) {
                            ForEach(question.options, id: \.label) { option in
                                Text(option.description.isEmpty ? option.label : "\(option.label) — \(option.description)")
                                    .tag(option.label)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                    if question.allowsOther || question.options.isEmpty {
                        if question.isSecret {
                            SecureField(
                                question.options.isEmpty ? "Answer" : "Other answer",
                                text: binding(in: $freeText, key: question.id)
                            )
                        } else {
                            TextField(
                                question.options.isEmpty ? "Answer" : "Other answer",
                                text: binding(in: $freeText, key: question.id)
                            )
                        }
                    }
                }
            }

            HStack {
                Button("Submit") {
                    var answers: [String: [String]] = [:]
                    for question in questions {
                        let typed = freeText[question.id, default: ""]
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let answer = typed.isEmpty ? selections[question.id, default: ""] : typed
                        answers[question.id] = answer.isEmpty ? [] : [answer]
                    }
                    Task { await session.answer(request, with: .userInput(answers)) }
                }
                .buttonStyle(.borderedProminent)
                Button("Cancel", role: .destructive) {
                    Task { await session.answer(request, with: .userInput([:])) }
                }
            }
            .controlSize(.small)
        }
        .onChange(of: request) { _, _ in
            selections = Dictionary(
                uniqueKeysWithValues: questions.map {
                    ($0.id, $0.options.first?.label ?? "")
                }
            )
            freeText = [:]
        }
    }

    private func binding(
        in dictionary: Binding<[String: String]>,
        key: String
    ) -> Binding<String> {
        Binding(
            get: { dictionary.wrappedValue[key, default: ""] },
            set: { dictionary.wrappedValue[key] = $0 }
        )
    }
}

private struct MCPRequestCard: View {
    @ObservedObject var session: PetSession
    let request: PendingServerRequest
    let descriptor: MCPFormDescriptor

    @State private var values: [String: String]
    @State private var rawJSON = "{}"
    @State private var validationError: String?

    init(session: PetSession, request: PendingServerRequest) {
        self.session = session
        self.request = request
        descriptor = MCPFormDescriptor(schema: request.params["requestedSchema"] ?? .object([:]))
        _values = State(initialValue: descriptor.initialValues)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("MCP elicitation", systemImage: "server.rack")
                .font(.subheadline.weight(.semibold))
            if let server = request.params["serverName"]?.stringValue {
                Text(server).font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
            if let message = request.params["message"]?.stringValue {
                Text(message).font(.caption)
            }

            if request.params["mode"]?.stringValue == "url" {
                urlContent
            } else if descriptor.requiresRawJSON {
                rawJSONContent
            } else {
                primitiveFormContent
            }

            if let validationError {
                Text(validationError).font(.caption2).foregroundStyle(.red)
            }

            HStack {
                Button("Accept") { accept() }
                    .buttonStyle(.borderedProminent)
                Button("Decline") { answer(action: .decline, content: nil) }
                Button("Cancel", role: .destructive) { answer(action: .cancel, content: nil) }
            }
            .controlSize(.small)
        }
        .onChange(of: request) { _, _ in
            values = descriptor.initialValues
            rawJSON = "{}"
            validationError = nil
        }
    }

    @ViewBuilder
    private var urlContent: some View {
        if let text = request.params["url"]?.stringValue,
           let url = URL(string: text),
           ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        {
            Text(text)
                .font(.caption2.monospaced())
                .textSelection(.enabled)
            Button("Open URL…") {
                NSWorkspace.shared.open(url)
            }
            .controlSize(.small)
        } else {
            Text("The MCP server supplied an invalid URL.")
                .font(.caption2)
                .foregroundStyle(.red)
        }
    }

    private var rawJSONContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Raw JSON response").font(.caption.weight(.semibold))
            TextEditor(text: $rawJSON)
                .font(.caption.monospaced())
                .scrollContentBackground(.hidden)
                .frame(minHeight: 90)
                .padding(5)
                .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var primitiveFormContent: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(descriptor.fields, id: \.name) { field in
                VStack(alignment: .leading, spacing: 3) {
                    Text(field.title + (field.isRequired ? " *" : ""))
                        .font(.caption.weight(.semibold))
                    if let description = field.description {
                        Text(description).font(.caption2).foregroundStyle(.secondary)
                    }
                    if field.kind == .boolean {
                        Picker(field.title, selection: binding(for: field.name)) {
                            Text("true").tag("true")
                            Text("false").tag("false")
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    } else {
                        TextField(field.kind.rawValue, text: binding(for: field.name))
                    }
                }
            }
        }
    }

    private func binding(for key: String) -> Binding<String> {
        Binding(
            get: { values[key, default: ""] },
            set: { values[key] = $0 }
        )
    }

    private func accept() {
        do {
            let content: JSONValue?
            if request.params["mode"]?.stringValue == "url" {
                content = nil
            } else if descriptor.requiresRawJSON {
                content = try descriptor.rawContent(from: rawJSON)
            } else {
                content = try descriptor.content(from: values)
            }
            validationError = nil
            answer(action: .accept, content: content)
        } catch {
            validationError = error.localizedDescription
        }
    }

    private func answer(action: MCPElicitationAction, content: JSONValue?) {
        Task { await session.answer(request, with: .mcp(action: action, content: content)) }
    }
}
