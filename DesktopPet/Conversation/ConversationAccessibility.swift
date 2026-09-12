import AppKit

@MainActor
protocol ConversationAccessibilityAnnouncing: AnyObject {
    func announce(_ message: String)
}

struct ConversationAccessibilityAnnouncementTracker {
    private var announcedMessageID: UUID?

    mutating func newAnnouncements(
        in messages: [ConversationDisplayMessage]
    ) -> [String] {
        messages.compactMap { message in
            guard
                message.finalizedAt != nil,
                message.id != announcedMessageID
            else { return nil }
            announcedMessageID = message.id
            return message.text
        }
    }
}

enum SystemConversationAccessibilityAnnouncementText {
    private static let maximumReplyUTF8Bytes = 512
    private static let longReplyAnnouncement = "Desktop Pet completed a long reply."

    static func notification(for reply: String) -> String {
        let utf8 = reply.utf8
        if let limit = utf8.index(
            utf8.startIndex,
            offsetBy: Self.maximumReplyUTF8Bytes,
            limitedBy: utf8.endIndex
        ), limit != utf8.endIndex {
            return Self.longReplyAnnouncement
        }
        return "Desktop Pet says: \(reply)"
    }
}

@MainActor
final class SystemConversationAccessibilityAnnouncer: ConversationAccessibilityAnnouncing {
    func announce(_ message: String) {
        post(SystemConversationAccessibilityAnnouncementText.notification(for: message))
    }

    private func post(_ message: String) {
        NSAccessibility.post(
            element: NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
    }
}
