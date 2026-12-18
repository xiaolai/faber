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
        #expect(MCPToolRegistry.legacyMacToolNames.count == 14)
        #expect(MCPToolRegistry.orthogonalToolNames.count == 16)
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
        // 1. Mac design disabled -> exact 14 legacy tools
        let disabledTools = MCPToolRegistry.toolDefinitions(profile: .macDesignDisabled)
        #expect(disabledTools.count == 14)
        #expect(disabledTools.compactMap { $0["name"] as? String } == MCPToolRegistry.legacyMacToolNames)

        // 2. Mac design enabled -> 16 tools (14 legacy + 2 enabled design tools; unenabled faber_design_source excluded)
        let enabledTools = MCPToolRegistry.toolDefinitions(profile: .macDesignEnabled, includeOutputSchema: true)
        #expect(enabledTools.count == 16)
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

        let validTypes: Set<String> = ["string", "integer", "number", "boolean", "array"]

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

            // Input schema
            let schema = try #require(def["inputSchema"] as? [String: Any], "Tool '\(name)' missing inputSchema")
            #expect(schema["type"] as? String == "object", "Tool '\(name)' inputSchema.type must be 'object'")
            #expect(schema["additionalProperties"] as? Bool == false,
                    "Tool '\(name)' must set additionalProperties: false")

            let properties = try #require(schema["properties"] as? [String: [String: Any]],
                                          "Tool '\(name)' missing properties dictionary")

            if let required = schema["required"] as? [String] {
                for reqKey in required {
                    #expect(properties[reqKey] != nil,
                            "Tool '\(name)' lists required key '\(reqKey)' not in properties")
                }
            }

            for (propName, prop) in properties {
                let propType = try #require(prop["type"] as? String, "Tool '\(name)'.'\(propName)' missing type")
                #expect(validTypes.contains(propType), "Tool '\(name)'.'\(propName)' has invalid type '\(propType)'")

                let propDesc = try #require(prop["description"] as? String, "Tool '\(name)'.'\(propName)' missing description")
                #expect(!propDesc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        "Tool '\(name)'.'\(propName)' has empty description")

                if let enumValues = prop["enum"] as? [String] {
                    #expect(!enumValues.isEmpty, "Tool '\(name)'.'\(propName)' enum must not be empty")
                    #expect(Set(enumValues).count == enumValues.count,
                            "Tool '\(name)'.'\(propName)' enum contains duplicates")
                    if let defaultStr = prop["default"] as? String {
                        #expect(enumValues.contains(defaultStr),
                                "Tool '\(name)'.'\(propName)' default '\(defaultStr)' not in enum \(enumValues)")
                    }
                }

                if propType == "integer" || propType == "number" {
                    let minVal = (prop["minimum"] as? NSNumber)?.doubleValue
                    let maxVal = (prop["maximum"] as? NSNumber)?.doubleValue
                    if let minVal, let maxVal {
                        #expect(minVal <= maxVal,
                                "Tool '\(name)'.'\(propName)' has minimum \(minVal) > maximum \(maxVal)")
                    }
                    if let defVal = (prop["default"] as? NSNumber)?.doubleValue {
                        if let minVal {
                            #expect(defVal >= minVal,
                                    "Tool '\(name)'.'\(propName)' default \(defVal) < minimum \(minVal)")
                        }
                        if let maxVal {
                            #expect(defVal <= maxVal,
                                    "Tool '\(name)'.'\(propName)' default \(defVal) > maximum \(maxVal)")
                        }
                    }
                }

                if propType == "array" {
                    let items = try #require(prop["items"] as? [String: Any],
                                             "Tool '\(name)'.'\(propName)' array missing items schema")
                    #expect(items["type"] as? String == "string",
                            "Tool '\(name)'.'\(propName)' array items.type must be 'string'")
                }
            }
        }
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
