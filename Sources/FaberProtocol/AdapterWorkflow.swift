import FaberRust

package enum AdapterWorkflow {
    package enum ProbeStatus: UInt8 { case skip, fast, probe }
    package static func probeStatus(probe: Bool, fast: Bool, remote: Bool) -> ProbeStatus {
        ProbeStatus(rawValue: faber_adapter_probe_status_v1(probe, fast, remote)) ?? .skip
    }

    package enum ProfileStatus: UInt8 { case unavailable, listed, probe }
    package static func profileStatus(enabled: Bool, ssh: Bool, host: Bool, probe: Bool) -> ProfileStatus {
        ProfileStatus(rawValue: faber_adapter_profile_status_v1(enabled, ssh, host, probe)) ?? .unavailable
    }

    package static func profileConfig(declared: Bool, ssh: Bool, enabled: Bool) -> Bool {
        faber_adapter_profile_config_v1(declared, ssh, enabled)
    }

    package static func sessionMatch(platform: Bool, identity: Bool, host: Bool, device: Bool) -> Bool {
        faber_adapter_session_match_v1(platform, identity, host, device)
    }

    package enum Registration: UInt8 { case invalid, duplicate, persist }
    package static func registration(platform: Bool, identity: Bool, duplicate: Bool) -> Registration {
        Registration(rawValue: faber_adapter_registration_v1(platform, identity, duplicate)) ?? .invalid
    }

    package enum StopLane: UInt8 { case reject, registry, adapter }
    package static func stopLane(owned: Bool, explicit: Bool) -> StopLane {
        StopLane(rawValue: faber_adapter_stop_lane_v1(owned, explicit)) ?? .reject
    }

    package enum StopResult: UInt8 { case foreign, preserve, diagnose, remove, publish }
    package static func stopResult(owner: Bool, ok: Bool, studio: Bool) -> StopResult {
        StopResult(rawValue: faber_adapter_stop_result_v1(owner, ok, studio)) ?? .foreign
    }

    package static func stopTarget(shared: Bool, identified: Bool, permitted: Bool) -> Bool {
        faber_adapter_stop_target_v1(shared, identified, permitted)
    }

    package static func manageWindows(windows: Bool, remote: Bool, owner: Bool) -> Bool {
        faber_adapter_manage_windows_v1(windows, remote, owner)
    }

    package enum SourceChoice: UInt8 { case reject, bound, saved, root }
    package static func sourceChoice(bound: Bool, matches: Bool, saved: Bool, exists: Bool) -> SourceChoice {
        SourceChoice(rawValue: faber_adapter_source_choice_v1(bound, matches, saved, exists)) ?? .reject
    }
}
