import Foundation

enum MCPFormError: Error, LocalizedError, Equatable, Sendable {
    case invalidNumber(String)
    case invalidInteger(String)
    case invalidBoolean(String)
    case invalidRawJSON
    case rawJSONMustBeObject

    var errorDescription: String? {
        switch self {
        case let .invalidNumber(field): "Enter a valid number for \(field)."
        case let .invalidInteger(field): "Enter a whole number for \(field)."
        case let .invalidBoolean(field): "Choose true or false for \(field)."
        case .invalidRawJSON: "Enter valid JSON."
        case .rawJSONMustBeObject: "The MCP response must be a JSON object."
        }
    }
}

struct MCPFormField: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case string
        case number
        case integer
        case boolean
    }

    let name: String
    let title: String
    let description: String?
    let kind: Kind
    let isRequired: Bool
    let defaultValue: String
}

struct MCPFormDescriptor: Equatable, Sendable {
    let schema: JSONValue
    let fields: [MCPFormField]
    let requiresRawJSON: Bool

    init(schema: JSONValue) {
        self.schema = schema
        let required = Set(
            schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
        )
        guard
            schema["type"]?.stringValue == "object",
            let properties = schema["properties"]?.objectValue
        else {
            fields = []
            requiresRawJSON = true
            return
        }

        var parsed: [MCPFormField] = []
        for (name, fieldSchema) in properties.sorted(by: { $0.key < $1.key }) {
            guard
                let rawKind = fieldSchema["type"]?.stringValue,
                let kind = MCPFormField.Kind(rawValue: rawKind)
            else {
                fields = []
                requiresRawJSON = true
                return
            }
            parsed.append(
                MCPFormField(
                    name: name,
                    title: fieldSchema["title"]?.stringValue ?? name,
                    description: fieldSchema["description"]?.stringValue,
                    kind: kind,
                    isRequired: required.contains(name),
                    defaultValue: fieldSchema["default"]?.formString ?? ""
                )
            )
        }
        fields = parsed
        requiresRawJSON = false
    }

    var initialValues: [String: String] {
        Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.defaultValue) })
    }

    func content(from values: [String: String]) throws -> JSONValue {
        var content: [String: JSONValue] = [:]
        for field in fields {
            let value = values[field.name] ?? field.defaultValue
            if value.isEmpty && !field.isRequired { continue }
            switch field.kind {
            case .string:
                content[field.name] = .string(value)
            case .number:
                guard let number = Double(value), number.isFinite else {
                    throw MCPFormError.invalidNumber(field.title)
                }
                content[field.name] = .number(number)
            case .integer:
                guard
                    let integer = Int64(value),
                    let number = Double(exactly: integer)
                else {
                    throw MCPFormError.invalidInteger(field.title)
                }
                content[field.name] = .number(number)
            case .boolean:
                guard let boolean = Bool(value) else {
                    throw MCPFormError.invalidBoolean(field.title)
                }
                content[field.name] = .bool(boolean)
            }
        }
        return .object(content)
    }

    func rawContent(from text: String) throws -> JSONValue {
        guard let data = text.data(using: .utf8) else {
            throw MCPFormError.invalidRawJSON
        }
        let value: JSONValue
        do {
            value = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw MCPFormError.invalidRawJSON
        }
        guard value.objectValue != nil else {
            throw MCPFormError.rawJSONMustBeObject
        }
        return value
    }
}

private extension JSONValue {
    var formString: String? {
        switch self {
        case let .string(value): value
        case let .bool(value): value ? "true" : "false"
        case let .number(value):
            Int64(exactly: value).map(String.init) ?? String(value)
        default: nil
        }
    }
}
