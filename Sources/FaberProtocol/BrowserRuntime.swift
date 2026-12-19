import FaberRust

/// Typed projections of the Rust driver and evidence policies.
package enum BrowserRuntime {
    package enum Admission: UInt8 { case unsupported, invalid, open }
    package static func admission(web: Bool, id: Bool, url: Bool, viewport: Bool) -> Admission {
        Admission(rawValue: faber_web_admit_v1(web, id, url, viewport)) ?? .unsupported
    }

    package enum Join: UInt8 { case fallback, absolute, relative }
    package static func join(absolute: Bool, path: Bool, base: Bool) -> Join {
        Join(rawValue: faber_web_join_v1(absolute, path, base)) ?? .fallback
    }

    package enum Selector: UInt8 { case missing, direct, latest }
    package static func selector(operation: Bool, latest: Bool, direct: Bool) -> Selector {
        Selector(rawValue: faber_web_selector_v1(operation, latest, direct)) ?? .missing
    }

    package enum Result: UInt8 { case unverified, verified, failed }
    package static func result(expected: Bool, observed: Bool, same: Bool) -> Result {
        Result(rawValue: faber_web_result_v1(expected, observed, same)) ?? .unverified
    }

    package enum Action: UInt8 { case reject, dispatch, center }
    package static func action(point: Bool, end: Bool, budget: Bool, scroll: Bool, located: Bool) -> Action {
        Action(rawValue: faber_web_action_v1(point, end, budget, scroll, located)) ?? .reject
    }

    package enum Route: UInt8 { case none, fragment, path }
    package static func route(fragment: Bool, path: Bool) -> Route {
        Route(rawValue: faber_web_route_v1(fragment, path)) ?? .none
    }

    package enum Probe: UInt8 { case ready, missing, denied }
    package static func probe(driver: Bool, permission: Bool) -> Probe {
        Probe(rawValue: faber_web_probe_v1(driver, permission)) ?? .missing
    }

    package enum Identity: UInt8 { case verified, preview, driver, browser, bundle }
    package static func identity(preview: Bool, driver: Bool, browser: Bool, bundle: Bool) -> Identity {
        Identity(rawValue: faber_web_identity_v1(preview, driver, browser, bundle)) ?? .preview
    }

    package enum Revision: UInt8 { case verified, missingBrowser, missingDriver, browser, driver }
    package static func revision(browser: Bool, driver: Bool, browserMatch: Bool, driverMatch: Bool) -> Revision {
        Revision(rawValue: faber_web_revision_v1(browser, driver, browserMatch, driverMatch)) ?? .missingBrowser
    }

    package enum Capability: UInt8 { case verified, video, accessibility }
    package static func capability(screenshot: Bool, video: Bool, dom: Bool, system: Bool) -> Capability {
        Capability(rawValue: faber_web_capability_v1(screenshot, video, dom, system)) ?? .video
    }

    package enum Desktop: UInt8 { case qualified, capture, tree, both }
    package static func desktop(capture: Bool, tree: Bool) -> Desktop {
        Desktop(rawValue: faber_web_desktop_v1(capture, tree)) ?? .both
    }

    package enum Helper: UInt8 { case busy, closed, missing, open, launch, dispatch }
    package static func helper(busy: Bool, running: Bool, known: Bool, opening: Bool, closing: Bool) -> Helper {
        Helper(rawValue: faber_web_helper_v1(busy, running, known, opening, closing)) ?? .missing
    }

    package enum Reply: UInt8 { case reject, success, typed }
    package static func reply(success: Bool, stale: Bool, unknown: Bool) -> Reply {
        Reply(rawValue: faber_web_reply_v1(success, stale, unknown)) ?? .reject
    }
}

extension BrowserRuntime {
    package static func current(known: Bool, epoch: Bool, generation: Bool, latest: Bool) -> Bool {
        faber_web_current_v1(known, epoch, generation, latest)
    }

    package static func grid(scenarios: [String], id: String, targets: [String], target: String) -> Bool {
        faber_web_grid_v1(!scenarios.isEmpty, scenarios.contains(id), !targets.isEmpty, targets.contains(target))
    }

    package static func snapshot(stable: Bool, location: Bool, identity: Bool, ready: Bool, geometry: Bool) -> Bool {
        faber_web_snapshot_v1(stable, location, identity, ready, geometry)
    }

    package enum Resize: Equatable { case unavailable, ready, set(Int, Int) }
    package static func resize(css: (Int, Int), inner: (Int, Int), outer: (Int, Int), remaining: Int) -> Resize {
        let w = faber_web_outer_v1(UInt64(clamping: css.0), UInt64(clamping: inner.0), UInt64(clamping: outer.0))
        let h = faber_web_outer_v1(UInt64(clamping: css.1), UInt64(clamping: inner.1), UInt64(clamping: outer.1))
        switch faber_web_resize_v1(w != 0 && h != 0, css == inner, remaining > 0) {
        case 1: return .ready
        case 2: return .set(Int(w), Int(h))
        default: return .unavailable
        }
    }

    package enum Record: UInt8 { case dispatch, conflict, reuse, failed }
    package static func record(present: Bool, matching: Bool, receipt: Bool) -> Record {
        Record(rawValue: faber_web_record_v1(present, matching, receipt)) ?? .conflict
    }

    package static func validFrame(width: Int, height: Int, scale: Double = 1) -> Bool {
        faber_web_shape_v1(UInt64(clamping: width), UInt64(clamping: height), scale)
    }

    package static func settled(_ frames: Int) -> Bool {
        faber_web_settle_v1(UInt64(clamping: frames))
    }

    package static func epoch(current: UInt64, supplied: UInt64?) -> UInt64? {
        switch faber_web_epoch_v1(current, supplied != nil) {
        case 1: return supplied
        case 2: return current + 1
        default: return nil
        }
    }

    package static func binding(present: Bool, snapshot: Bool, epoch: Bool, fresh: Bool, ready: Bool) -> Bool {
        faber_web_epoch_binding_v1(present, snapshot, epoch, fresh, ready)
    }
}
