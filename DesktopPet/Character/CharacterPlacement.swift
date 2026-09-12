import AppKit

struct CharacterScreenGeometry: Equatable, Sendable {
    let number: UInt32?
    let frame: NSRect
    let visibleFrame: NSRect
}

enum CharacterConversationSide: Equatable, Sendable {
    case above
    case below
}

struct CharacterConversationPlacement: Equatable, Sendable {
    let frame: NSRect
    let side: CharacterConversationSide
}

enum CharacterPlacement {
    static let resetRightInset: CGFloat = 24
    static let resetTopInset: CGFloat = 48
    static let conversationOverlapRatio: CGFloat = 0.18
    static let conversationVisibleInset: CGFloat = 12

    static func normalizedPosition(
        for origin: NSPoint,
        size: NSSize,
        in visibleFrame: NSRect
    ) -> CharacterNormalizedPosition? {
        guard origin.x.isFinite, origin.y.isFinite else { return nil }
        let travelX = max(visibleFrame.width - size.width, 0)
        let travelY = max(visibleFrame.height - size.height, 0)
        let x = travelX > 0 ? (origin.x - visibleFrame.minX) / travelX : 0
        let y = travelY > 0 ? (origin.y - visibleFrame.minY) / travelY : 0
        return CharacterNormalizedPosition(
            x: min(max(x, 0), 1),
            y: min(max(y, 0), 1)
        )
    }

    static func origin(
        for position: CharacterNormalizedPosition,
        size: NSSize,
        in visibleFrame: NSRect
    ) -> NSPoint {
        let travelX = max(visibleFrame.width - size.width, 0)
        let travelY = max(visibleFrame.height - size.height, 0)
        return clampedOrigin(
            NSPoint(
                x: visibleFrame.minX + position.x * travelX,
                y: visibleFrame.minY + position.y * travelY
            ),
            size: size,
            in: visibleFrame
        )
    }

    static func clampedOrigin(
        _ origin: NSPoint,
        size: NSSize,
        in visibleFrame: NSRect
    ) -> NSPoint {
        let maximumX = max(visibleFrame.minX, visibleFrame.maxX - size.width)
        let maximumY = max(visibleFrame.minY, visibleFrame.maxY - size.height)
        return NSPoint(
            x: min(max(origin.x, visibleFrame.minX), maximumX),
            y: min(max(origin.y, visibleFrame.minY), maximumY)
        )
    }

    static func resetOrigin(size: NSSize, in visibleFrame: NSRect) -> NSPoint {
        clampedOrigin(
            NSPoint(
                x: visibleFrame.maxX - size.width - resetRightInset,
                y: visibleFrame.maxY - size.height - resetTopInset
            ),
            size: size,
            in: visibleFrame
        )
    }

    static func resolveScreen(
        savedNumber: UInt32?,
        referenceFrame: NSRect?,
        screens: [CharacterScreenGeometry],
        mainScreenNumber: UInt32?
    ) -> CharacterScreenGeometry? {
        if
            let savedNumber,
            let saved = screens.first(where: { $0.number == savedNumber })
        {
            return saved
        }

        if let referenceFrame {
            let intersecting = screens.max { lhs, rhs in
                intersectionArea(lhs.frame, referenceFrame)
                    < intersectionArea(rhs.frame, referenceFrame)
            }
            if let intersecting, intersectionArea(intersecting.frame, referenceFrame) > 0 {
                return intersecting
            }
        }

        if
            let mainScreenNumber,
            let main = screens.first(where: { $0.number == mainScreenNumber })
        {
            return main
        }
        return screens.first
    }

    static func characterFrame(
        preferences: CharacterPreferences,
        currentFrame: NSRect?,
        screens: [CharacterScreenGeometry],
        mainScreenNumber: UInt32?
    ) -> (frame: NSRect, screen: CharacterScreenGeometry)? {
        let size = preferences.scale.windowSize
        guard let screen = resolveScreen(
            savedNumber: preferences.screenNumber,
            referenceFrame: currentFrame,
            screens: screens,
            mainScreenNumber: mainScreenNumber
        ) else { return nil }
        let origin = preferences.position.map {
            self.origin(for: $0, size: size, in: screen.visibleFrame)
        } ?? resetOrigin(size: size, in: screen.visibleFrame)
        return (NSRect(origin: origin, size: size), screen)
    }

    static func conversationPlacement(
        surfaceSize: NSSize,
        characterFrame: NSRect,
        visibleFrame: NSRect
    ) -> CharacterConversationPlacement {
        let usableFrame = visibleFrame.insetBy(
            dx: conversationVisibleInset,
            dy: conversationVisibleInset
        )
        let size = NSSize(
            width: min(max(surfaceSize.width, 0), max(usableFrame.width, 0)),
            height: min(max(surfaceSize.height, 0), max(usableFrame.height, 0))
        )
        let centeredX = characterFrame.midX - size.width / 2
        let minimumX = usableFrame.minX
        let maximumX = max(minimumX, usableFrame.maxX - size.width)
        let clampedX = min(max(centeredX, minimumX), maximumX)
        let overlap = characterFrame.height * conversationOverlapRatio
        let aboveOrigin = NSPoint(
            x: clampedX,
            y: characterFrame.maxY - overlap
        )
        let belowOrigin = NSPoint(
            x: clampedX,
            y: characterFrame.minY + overlap - size.height
        )
        let aboveFrame = NSRect(origin: aboveOrigin, size: size)
        let belowFrame = NSRect(origin: belowOrigin, size: size)

        let side: CharacterConversationSide
        let proposedOrigin: NSPoint
        if usableFrame.contains(aboveFrame) {
            side = .above
            proposedOrigin = aboveOrigin
        } else if usableFrame.contains(belowFrame) {
            side = .below
            proposedOrigin = belowOrigin
        } else {
            let roomAbove = usableFrame.maxY - characterFrame.maxY + overlap
            let roomBelow = characterFrame.minY - usableFrame.minY + overlap
            side = roomAbove >= roomBelow ? .above : .below
            proposedOrigin = side == .above ? aboveOrigin : belowOrigin
        }

        return CharacterConversationPlacement(
            frame: NSRect(
                origin: clampedOrigin(proposedOrigin, size: size, in: usableFrame),
                size: size
            ),
            side: side
        )
    }

    private static func intersectionArea(_ lhs: NSRect, _ rhs: NSRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull, !intersection.isEmpty else { return 0 }
        return intersection.width * intersection.height
    }
}

enum CharacterPreferencesMigration {
    static func loadAndMigrate(
        store: any CharacterPreferencesStoring,
        legacy: any CharacterLegacyPositionStoring,
        characterSize: NSSize,
        screens: [CharacterScreenGeometry],
        mainScreenNumber: UInt32?
    ) -> CharacterPreferences {
        var preferences = store.load()
        if preferences.position != nil {
            legacy.clearOrigin()
            return preferences
        }
        guard let legacyOrigin = legacy.loadOrigin() else { return preferences }
        let legacyFrame = NSRect(origin: legacyOrigin, size: characterSize)
        guard let screen = CharacterPlacement.resolveScreen(
            savedNumber: nil,
            referenceFrame: legacyFrame,
            screens: screens,
            mainScreenNumber: mainScreenNumber
        ) else { return preferences }
        let clamped = CharacterPlacement.clampedOrigin(
            legacyOrigin,
            size: characterSize,
            in: screen.visibleFrame
        )
        guard let normalized = CharacterPlacement.normalizedPosition(
            for: clamped,
            size: characterSize,
            in: screen.visibleFrame
        ) else { return preferences }
        preferences.position = normalized
        preferences.screenNumber = screen.number
        if store.save(preferences) {
            legacy.clearOrigin()
        }
        return preferences
    }
}

extension CharacterScale {
    var windowSize: NSSize {
        switch self {
        case .small: NSSize(width: 160, height: 256)
        case .medium: NSSize(width: 220, height: 352)
        case .large: NSSize(width: 280, height: 448)
        }
    }
}

extension NSScreen {
    var characterGeometry: CharacterScreenGeometry {
        CharacterScreenGeometry(
            number: (deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value,
            frame: frame,
            visibleFrame: visibleFrame
        )
    }
}
