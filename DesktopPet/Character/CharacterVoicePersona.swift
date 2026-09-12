extension CharacterAvatar {
    var liveVoicePersona: LiveVoicePersona {
        switch self {
        case .female:
            .maple
        case .male:
            .cove
        }
    }
}
