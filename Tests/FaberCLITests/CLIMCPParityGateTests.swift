import CoreFoundation
import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("CLI <-> MCP Parity & Schema Gate")
struct CLIMCPParityGateTests {
    private static var cliParserCoreURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/FaberCLI/CLIParserCore.swift")
    }

    /// Extracts every top-level `case "<name>":` from `CLIParser.parse(_:)` in `CLIParserCore.swift`
    /// so adding any new CLI subcommand without updating MCP or the explicit allowlist fails CI immediately.
    private static func discoverTopLevelCLISubcommands() throws -> Set<String> {
        let source = try String(contentsOf: cliParserCoreURL, encoding: .utf8)
        guard let parseStart = source.range(of: "static func parse(_ arguments: [String]) throws -> CLICommand {") else {
            throw NSError(domain: "CLIMCPParityGate", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not locate CLIParser.parse"])
        }
        let tail = source[parseStart.lowerBound...]
        let endIdx = tail.range(of: "default:\n")?.upperBound ?? tail.endIndex
        let parseBlock = String(tail[..<endIdx])

        let regex = try NSRegularExpression(pattern: #"case\s+"([a-z][a-z0-9-]*)":"#)
        let nsRange = NSRange(parseBlock.startIndex..., in: parseBlock)
        var discovered: Set<String> = []
        for match in regex.matches(in: parseBlock, range: nsRange) {
            if let range = Range(match.range(at: 1), in: parseBlock) {
                discovered.insert(String(parseBlock[range]))
            }
        }
        // Exclude meta help/version aliases
        discovered.subtract(["help"])
        return discovered
    }

    @Test("Every CLI subcommand is either mapped to an MCP tool or explicitly allowlisted")
    func cliSubcommandsCoveredByMCPOrAllowlist() throws {
        let cliSubcommands = try Self.discoverTopLevelCLISubcommands()
        #expect(!cliSubcommands.isEmpty)

        let mappedKeys = Set(MCPToolRegistry.cliToMCPToolMap.keys)
        let multiToolKeys = MCPToolRegistry.multiToolCLISubcommands
        let allMappedCLICommands = mappedKeys.union(multiToolKeys)
        let allowlisted = MCPToolRegistry.cliOnlyAllowlist

        // No overlap between mapped and allowlisted subcommands (design is NEVER allowlisted).
        #expect(allMappedCLICommands.intersection(allowlisted).isEmpty,
                "Subcommands cannot be both MCP-mapped and CLI-only allowlisted: \(allMappedCLICommands.intersection(allowlisted))")
        #expect(!allowlisted.contains("design"))

        // Every CLI subcommand must be accounted for.
        let unmapped = cliSubcommands.subtracting(allMappedCLICommands).subtracting(allowlisted)
        #expect(unmapped.isEmpty,
                "CLI subcommands missing from MCPToolRegistry.cliToMCPToolMap, multiToolCLISubcommands, or cliOnlyAllowlist: \(unmapped.sorted())")

        // No stale entries in either registry.
        let staleMapped = allMappedCLICommands.subtracting(cliSubcommands)
        #expect(staleMapped.isEmpty, "Stale MCP registry entries not in CLIParser.parse: \(staleMapped.sorted())")
        let staleAllowlisted = allowlisted.subtracting(cliSubcommands)
        #expect(staleAllowlisted.isEmpty, "Stale cliOnlyAllowlist entries not in CLIParser.parse: \(staleAllowlisted.sorted())")

        // Every mapped MCP tool name must exist in toolDefinitions().
        let toolNames = Set(MCPServer.toolDefinitions().compactMap { $0["name"] as? String })
        #expect(toolNames == Set(MCPToolRegistry.orthogonalToolNames))
        #expect(MCPToolRegistry.legacyMacToolNames.count == 16)
        let registeredTools = Set(
            MCPToolRegistry.legacyMacToolNames
            + MCPToolRegistry.allDesignToolNames
            + MCPToolRegistry.reviewToolNames
        )
        #expect(registeredTools.count == 21)
        #expect(MCPToolRegistry.orthogonalToolNames.count == 20)
        for (cliCmd, mcpTool) in MCPToolRegistry.cliToMCPToolMap {
            #expect(toolNames.contains(mcpTool), "CLI '\(cliCmd)' maps to unknown MCP tool '\(mcpTool)'")
        }
        for mapping in MCPToolRegistry.cliOpToMCPToolMap {
            #expect(toolNames.contains(mapping.tool), "CLI '\(mapping.command) \(mapping.op)' maps to unknown MCP tool '\(mapping.tool)'")
        }
        let referencedTools = Set(MCPToolRegistry.cliToMCPToolMap.values)
            .union(MCPToolRegistry.cliOpToMCPToolMap.map(\.tool))
        #expect(referencedTools == toolNames,
                "Every MCP tool must have a CLI counterpart: \(toolNames.symmetricDifference(referencedTools))")
    }

    @Test("(command, op) parity maps every design op to its exact MCP tool and enum across all 3 build profiles")
    func designCommandOpParityAndBuildProfiles() throws {
        // 1. Mac design disabled -> exact 16 legacy tools (incl. faber_onboard & faber_check)
        let disabledTools = MCPToolRegistry.toolDefinitions(profile: .macDesignDisabled)
        #expect(disabledTools.count == 16)
        #expect(disabledTools.compactMap { $0["name"] as? String } == MCPToolRegistry.legacyMacToolNames)

        // 2. Default Mac catalog includes 16 legacy (incl. faber_onboard & faber_check), 2 design and 2 review tools.
        let enabledTools = MCPToolRegistry.toolDefinitions(profile: .macDesignEnabled, includeOutputSchema: true)
        #expect(enabledTools.count == 20)
        let byName = Dictionary(uniqueKeysWithValues: enabledTools.compactMap { def -> (String, [String: Any])? in
            guard let name = def["name"] as? String else { return nil }
            return (name, def)
        })
        #expect(byName["faber_design_source"] == nil)

        for descriptor in DesignOp.descriptors(for: .macDesignEnabled) {
            let op = descriptor.op
            let mapping = MCPToolRegistry.cliOpToMCPToolMap.first { $0.command == "design" && $0.op == op.rawValue }
            if descriptor.enabled {
                let resolved = try #require(mapping, "Missing (design, \(op.rawValue)) mapping")
                #expect(resolved.tool == op.toolGroup.rawValue)

                let toolDef = try #require(byName[resolved.tool])
                let inputSchema = try #require(toolDef["inputSchema"] as? [String: Any])
                let props = try #require(inputSchema["properties"] as? [String: [String: Any]])
                let opEnum = try #require(props["op"]?["enum"] as? [String])
                #expect(opEnum.contains(op.rawValue), "MCP tool '\(resolved.tool)' missing op '\(op.rawValue)' in schema enum")

                // MCP 2025-06-18 outputSchema must be present
                let outputSchema = try #require(toolDef["outputSchema"] as? [String: Any])
                #expect(outputSchema["type"] as? String == "object")
            } else {
                #expect(mapping == nil, "Disabled design op '\(op.rawValue)' must not be advertised in cliOpToMCPToolMap")
            }
        }

        // 3. Offline portable profile -> faber_hig (list only) + faber_design_read (describe only)
        let portableTools = MCPToolRegistry.toolDefinitions(profile: .offlinePortable, includeOutputSchema: true)
        let portableNames = portableTools.compactMap { $0["name"] as? String }
        #expect(portableNames == ["faber_hig", "faber_design_read"])
        let higProps = try #require((portableTools[0]["inputSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]])
        #expect(higProps["op"]?["enum"] as? [String] == ["list"])
        let designProps = try #require((portableTools[1]["inputSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]])
        #expect(designProps["op"]?["enum"] as? [String] == ["describe"])
    }

    @Test("Every MCP tool schema enforces additionalProperties: false, valid enums/bounds, required keys, and annotations")
    func mcpToolSchemasAreStrictAndValid() throws {
        let definitions = MCPServer.toolDefinitions()
        #expect(definitions.count == MCPToolRegistry.orthogonalToolNames.count)

        for def in definitions {
            let name = try #require(def["name"] as? String)
            #expect(name.hasPrefix("faber_"), "Tool '\(name)' must use 'faber_' prefix")

            let description = try #require(def["description"] as? String)
            #expect(!description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "Tool '\(name)' must have a non-empty description")

            // Annotations
            let annotations = try #require(def["annotations"] as? [String: Any], "Tool '\(name)' missing annotations")
            for hint in ["readOnlyHint", "idempotentHint", "destructiveHint", "openWorldHint"] {
                #expect(annotations[hint] is Bool, "Tool '\(name)' missing Bool annotation '\(hint)'")
            }

            let schema = try #require(def["inputSchema"] as? [String: Any], "Tool '\(name)' missing inputSchema")
            try checkClosedObject(schema, path: name)
        }
    }

    private func checkClosedObject(_ schema: [String: Any], path: String) throws {
        #expect(schema["type"] as? String == "object", "\(path) must have type 'object'")
        #expect(schema["additionalProperties"] as? Bool == false, "\(path) must set additionalProperties: false")

        let properties = try #require(schema["properties"] as? [String: [String: Any]],
                                      "\(path) missing properties dictionary")
        if let rawRequired = schema["required"] {
            let required = try #require(rawRequired as? [String], "\(path).required must be an array of strings")
            #expect(Set(required).count == required.count, "\(path).required contains duplicates")
            for key in required {
                #expect(properties[key] != nil, "\(path) lists required key '\(key)' outside properties")
            }
        }
        for (name, property) in properties {
            try checkProperty(property, path: "\(path).\(name)")
        }
    }

    private func checkProperty(_ property: [String: Any], path: String) throws {
        let type = try #require(property["type"] as? String, "\(path) missing type")
        let description = try #require(property["description"] as? String, "\(path) missing description")
        #expect(!description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "\(path) must have a non-empty description")

        if let rawEnum = property["enum"] {
            #expect(type == "string", "\(path) enum must have string type")
            let values = try #require(rawEnum as? [String], "\(path) enum must contain strings")
            #expect(!values.isEmpty, "\(path) enum must not be empty")
            #expect(Set(values).count == values.count, "\(path) enum contains duplicates")
            if let rawDefault = property["default"] {
                let value = try #require(rawDefault as? String, "\(path) enum default must be a string")
                #expect(values.contains(value), "\(path) default '\(value)' not in enum \(values)")
            }
        }

        switch type {
        case "string", "boolean":
            break
        case "integer", "number":
            let minimum = try numericValue(property["minimum"], path: "\(path).minimum")
            let maximum = try numericValue(property["maximum"], path: "\(path).maximum")
            if let minimum, let maximum {
                #expect(minimum <= maximum, "\(path) has minimum \(minimum) > maximum \(maximum)")
            }
            if let value = try numericValue(property["default"], path: "\(path).default") {
                if let minimum {
                    #expect(value >= minimum, "\(path) default \(value) < minimum \(minimum)")
                }
                if let maximum {
                    #expect(value <= maximum, "\(path) default \(value) > maximum \(maximum)")
                }
            }
        case "array":
            let items = try #require(property["items"] as? [String: Any], "\(path) array missing items schema")
            let coordinates = ["norm", "delta", "xy", "endXY"].map { "faber_target.action." + $0 }
            if coordinates.contains(path) {
                #expect(items["type"] as? String == "number", "\(path) requires numeric coordinates")
                #expect(property["minItems"] as? Int == 2)
                #expect(property["maxItems"] as? Int == 2)
            } else if path == "faber_inspect.roi" || path == "faber_act.steps.roi" {
                #expect(items["type"] as? String == "number", "\(path) requires numeric [x,y,w,h]")
                #expect(property["minItems"] as? Int == 4)
                #expect(property["maxItems"] as? Int == 4)
            } else if path == "faber_act.steps" {
                try checkClosedObject(items, path: path)
            } else {
                #expect(items["type"] as? String == "string", "\(path) array items.type must be 'string'")
            }
        case "object":
            try checkClosedObject(property, path: path)
        default:
            Issue.record("\(path) has invalid type '\(type)'")
        }
    }

    private func numericValue(_ value: Any?, path: String) throws -> Double? {
        guard let value else { return nil }
        let number = try #require(value as? NSNumber, "\(path) must be a number")
        #expect(CFGetTypeID(number) != CFBooleanGetTypeID(), "\(path) must be a number")
        #expect(number.doubleValue.isFinite, "\(path) must be finite")
        return number.doubleValue
    }

    @Test("Typed MCP dispatch executes directly without CLI argv stringification")
    func typedMCPDispatchSmoke() throws {
        let iconTargets = MCPServer.callTool(name: "faber_icon", arguments: ["op": "targets"])
        #expect(iconTargets["isError"] as? Bool == false)

        let specList = MCPServer.callTool(name: "faber_spec", arguments: ["op": "list"])
        #expect(specList["isError"] as? Bool == false)

        let higList = MCPServer.callTool(name: "faber_hig", arguments: ["op": "list", "limit": 3])
        #expect(higList["isError"] as? Bool == false)

        let unknown = MCPServer.callTool(name: "faber_nonexistent", arguments: [:])
        #expect(unknown["isError"] as? Bool == true)
    }
}
