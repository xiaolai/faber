import FaberRust

extension WorkbenchWorkflow {
    package static func acceptPinReply(current: Bool, identity: Bool, pending: Bool, present: Bool) -> Bool {
        faber_pin_reply_v1(current, identity, pending, present)
    }

    package enum PreviewEffect: UInt8 { case reject, dispatch, merge }
    package static func previewEffect(current: Bool, same: Bool = false,
                                      scroll: Bool = false, previous: Bool = false) -> PreviewEffect {
        PreviewEffect(rawValue: faber_preview_effect_v1(current, same, scroll, previous)) ?? .reject
    }

    package enum Rebind: UInt8 { case keep, reset, clearMedia }
    package static func rebind(changed: Bool, media: Bool) -> Rebind {
        Rebind(rawValue: faber_rebind_v1(changed, media)) ?? .keep
    }

    package static func phoneRank(_ platform: FaberPlatform) -> UInt8 {
        faber_phone_rank_v1(UInt64(ProjectTargetPolicy.platformID(platform)))
    }

    package static func removeColumn(count: Int, member: Bool) -> Bool {
        faber_remove_column_v1(UInt64(clamping: count), member)
    }

    package static func eraMatches(_ platform: FaberPlatform, keys: Set<String>) -> Bool {
        faber_era_match_v1(keys.contains(platform.rawValue), keys.contains("apple"),
                           UInt64(ProjectTargetPolicy.platformID(platform)))
    }

    package enum Workspace: UInt8 { case standard, icon, atlas }
    package static func workspace(icon: Bool, atlas: Bool) -> Workspace {
        Workspace(rawValue: faber_workspace_mode_v1(icon, atlas)) ?? .standard
    }

    package static func focusRank(selected: Bool, frame: Bool, session: Bool) -> UInt8 {
        faber_focus_rank_v1(selected, frame, session)
    }
}
