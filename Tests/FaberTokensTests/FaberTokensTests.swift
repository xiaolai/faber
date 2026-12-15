import FaberSpecRegistry
import Foundation
import Testing
@testable import FaberTokens

@Suite("FaberTokens Tests")
struct FaberTokensTests {
    private static let sampleDTCGJSON = """
    {
      "color": {
        "$type": "color",
        "primitive": {
          "ink900": { "$value": "#111318" },
          "ink600": { "$value": "#4A5160" },
          "paper": { "$value": { "colorSpace": "srgb", "components": [0.98, 0.98, 0.99], "alpha": 1.0 } },
          "cobalt": { "$value": "#1D4ED8" },
          "white": { "$value": "#FFFFFF" }
        },
        "text": {
          "primary": {
            "$value": "{color.primitive.ink900}",
            "$extensions": {
              "com.faber.contrastAgainst": "color.surface.canvas",
              "com.faber.contrastRole": "body-text"
            }
          },
          "secondary": {
            "$value": "{color.primitive.ink600}"
          }
        },
        "surface": {
          "canvas": { "$value": "{color.primitive.paper}" }
        },
        "accent": {
          "primary": { "$value": "{color.primitive.cobalt}" },
          "foreground": { "$value": "{color.primitive.white}" }
        }
      },
      "space": {
        "$type": "dimension",
        "sm": { "$value": "8pt" },
        "md": { "$value": { "value": 12, "unit": "pt" } },
        "lg": { "$value": "16pt" }
      },
      "radius": {
        "$type": "dimension",
        "outer": { "$value": "20pt" },
        "inner": {
          "$value": "8pt",
          "$extensions": {
            "com.faber.concentricParent": "radius.outer",
            "com.faber.concentricInset": "space.md"
          }
        }
      },
      "typography": {
        "body": {
          "$type": "typography",
          "$value": {
            "fontFamily": ["SF Pro Text", "PingFang SC", "system-ui"],
            "fontSize": { "value": 1, "unit": "rem" },
            "fontWeight": 400,
            "lineHeight": 1.6
          }
        }
      }
    }
    """

    @Test("Parses W3C DTCG 2025.10 document with group $type inheritance, object colors, and aliases")
    func parsesAndResolvesDTCGDocument() throws {
        let doc = try DTCGDocument(jsonString: Self.sampleDTCGJSON)
        let resolved = try doc.resolve()

        #expect(resolved.color(at: "color.text.primary")?.hexString == "#111318")
        #expect(resolved.color(at: "color.surface.canvas")?.hexString == "#FAFAFC")
        #expect(resolved.dimension(at: "space.md") == DimensionValue(value: 12, unit: .pt))
        #expect(resolved.dimension(at: "radius.inner") == DimensionValue(value: 8, unit: .pt))

        let body = try #require(resolved.typography(at: "typography.body"))
        #expect(body.fontSize == DimensionValue(value: 1, unit: .rem))
        #expect(body.lineHeight == 1.6)
        #expect(body.fontWeight == 400)
        #expect(body.fontFamily.contains("PingFang SC"))
    }

    @Test("Cycle-safe alias resolver rejects direct and multi-hop alias cycles")
    func detectsAliasCycles() throws {
        let directCycleJSON = """
        {
          "color": {
            "$type": "color",
            "a": { "$value": "{color.a}" }
          }
        }
        """
        let directDoc = try DTCGDocument(jsonString: directCycleJSON)
        #expect(throws: DTCGError.cyclicAlias(path: ["color.a", "color.a"])) {
            _ = try directDoc.resolve()
        }

        let multiHopCycleJSON = """
        {
          "color": {
            "$type": "color",
            "a": { "$value": "{color.b}" },
            "b": { "$value": "{color.c}" },
            "c": { "$value": "{color.a}" }
          }
        }
        """
        let multiDoc = try DTCGDocument(jsonString: multiHopCycleJSON)
        #expect(throws: DTCGError.cyclicAlias(path: ["color.a", "color.b", "color.c", "color.a"])) {
            _ = try multiDoc.resolve()
        }
    }

    @Test("Alias resolver rejects unresolved alias targets cleanly")
    func detectsUnresolvedAliases() throws {
        let brokenJSON = """
        {
          "color": {
            "$type": "color",
            "primary": { "$value": "{color.doesNotExist}" }
          }
        }
        """
        let doc = try DTCGDocument(jsonString: brokenJSON)
        #expect(throws: DTCGError.unresolvedAlias(token: "color.primary", reference: "color.doesNotExist")) {
            _ = try doc.resolve()
        }
    }

    @Test("Dual WCAG 2.2 AA and APCA Lc math computes exact polarity and catches low-contrast pairs")
    func dualWCAGAndAPCAContrastMath() throws {
        let black = try #require(SRGBColor(hex: "#000000"))
        let white = try #require(SRGBColor(hex: "#FFFFFF"))
        let lightGray = try #require(SRGBColor(hex: "#999999"))

        // Black on White: WCAG 21:1, APCA > +100
        let bwWCAG = SRGBColor.wcagContrastRatio(foreground: black, background: white)
        let bwAPCA = SRGBColor.apcaContrastLc(text: black, background: white)
        #expect(abs(bwWCAG - 21.0) < 0.01)
        #expect(bwAPCA > 100.0)

        // White on Black: WCAG 21:1, APCA < -100 (reverse polarity)
        let wbWCAG = SRGBColor.wcagContrastRatio(foreground: white, background: black)
        let wbAPCA = SRGBColor.apcaContrastLc(text: white, background: black)
        #expect(abs(wbWCAG - 21.0) < 0.01)
        #expect(wbAPCA < -100.0)

        // Light gray on white fails both WCAG 4.5 and APCA 75 for body text
        let auditor = ContrastAuditor()
        let failFinding = auditor.evaluate(
            name: "gray-on-white",
            foreground: lightGray,
            background: white,
            role: .bodyText
        )
        #expect(failFinding.wcagPassed == false)
        #expect(failFinding.apcaPassed == false)
        #expect(failFinding.passed == false)

        // Sample DTCG document passes dual contrast audit
        let doc = try DTCGDocument(jsonString: Self.sampleDTCGJSON)
        let resolved = try doc.resolve()
        let report = auditor.audit(
            tokens: resolved,
            pairs: [
                ContrastPairSpec(
                    name: "accent-button",
                    foregroundToken: "color.accent.foreground",
                    backgroundToken: "color.accent.primary",
                    role: .uiComponent
                )
            ]
        )
        #expect(report.findings.count == 2) // explicit + extension-discovered
        #expect(report.passed == true)
    }

    @Test("TypographyCraftValidator enforces no raw px body sizes, CJK leading 1.5-1.7, and concentric radii")
    func typographyAndConcentricRadiusValidation() throws {
        // 1. Valid sample passes cleanly
        let validDoc = try DTCGDocument(jsonString: Self.sampleDTCGJSON)
        let validResolved = try validDoc.resolve()
        let validator = TypographyCraftValidator()
        let validReport = validator.validate(tokens: validResolved)
        #expect(validReport.passed == true)

        // 2. Invalid raw px body size + tight CJK leading + broken concentric radius
        let invalidJSON = """
        {
          "space": {
            "$type": "dimension",
            "inset": { "$value": "8pt" }
          },
          "radius": {
            "$type": "dimension",
            "card": { "$value": "16pt" },
            "button": {
              "$value": "14pt",
              "$extensions": {
                "com.faber.concentricParent": "radius.card",
                "com.faber.concentricInset": "space.inset"
              }
            }
          },
          "typography": {
            "body": {
              "$type": "typography",
              "$value": {
                "fontFamily": ["PingFang SC"],
                "fontSize": "14px",
                "fontWeight": 400,
                "lineHeight": 1.2
              }
            }
          }
        }
        """
        let invalidDoc = try DTCGDocument(jsonString: invalidJSON)
        let invalidResolved = try invalidDoc.resolve()
        let invalidReport = validator.validate(tokens: invalidResolved)
        #expect(invalidReport.passed == false)

        let codes = Set(invalidReport.violations.map(\.code))
        #expect(codes.contains("TYPO-RAW-PX"))
        #expect(codes.contains("TYPO-CJK-LEADING"))
        #expect(codes.contains("GEO-CONCENTRIC-MISMATCH"))
    }

    @Test("TokenEmitter emits all 7 deterministic DS files with matching SHA-256 provenance locks")
    func emitsAllSevenDeterministicEcosystems() throws {
        let doc = try DTCGDocument(jsonString: Self.sampleDTCGJSON)
        let resolved = try doc.resolve()
        let emitter = TokenEmitter()

        let expectedSourceHash = TokenLockHash.canonicalTokensHash(for: resolved)
        #expect(expectedSourceHash.count == 64)

        let firstRun = emitter.emitAll(tokens: resolved)
        #expect(firstRun.count == 7)

        for eco in TokenEcosystem.allCases {
            let artifact = try #require(firstRun[eco])
            #expect(artifact.fileName == eco.fileName)
            #expect(artifact.sourceTokensSHA256 == expectedSourceHash)
            #expect(artifact.sha256 == TokenLockHash.sha256Hex(of: artifact.content))
            #expect(artifact.content.contains(expectedSourceHash))
        }

        // Verify ecosystem-specific syntax markers
        #expect(firstRun[.swift]?.content.contains("public enum DS: Sendable") == true)
        #expect(firstRun[.css]?.content.contains(":root {") == true)
        #expect(firstRun[.kotlin]?.content.contains("object DSTokens") == true)
        let xaml = try #require(firstRun[.xaml]?.content)
        #expect(xaml.contains("<ResourceDictionary"))
        #expect(xaml.contains("<ResourceDictionary.ThemeDictionaries>"))
        #expect(xaml.contains("<ResourceDictionary x:Key=\"Light\">"))
        #expect(xaml.contains("<ResourceDictionary x:Key=\"Dark\">"))
        #expect(xaml.contains("<ResourceDictionary x:Key=\"HighContrast\">"))
        #expect(xaml.contains("<SolidColorBrush x:Key=\"DSColorTextPrimaryBrush\""))
        #expect(xaml.contains("<CornerRadius x:Key=\"DSRadiusOuter\">"))
        #expect(xaml.contains("<Thickness x:Key=\"DSSpaceMdThickness\">"))
        #expect(xaml.contains("<FontFamily x:Key=\"DSTypographyBodyFontFamily\">"))
        #expect(firstRun[.rust]?.content.contains("pub const PROVENANCE_SHA256") == true)
        let gtkCSS = try #require(firstRun[.gtkcss]?.content)
        #expect(gtkCSS.contains("@define-color ds_color_text_primary #111318;"))
        #expect(gtkCSS.contains("@define-color ds_color_text_primary_dark "))
        #expect(gtkCSS.contains(".ds-space-md { padding: 12px; }"))
        #expect(gtkCSS.contains(".ds-radius-outer { border-radius: 20px; }"))
        #expect(gtkCSS.contains("faber-gtk-token-manifest"))
        #expect(!gtkCSS.contains(":root {"))
        #expect(!gtkCSS.contains("@media (prefers-color-scheme: dark)"))
        #expect(firstRun[.arkts]?.content.contains("export const DSColors") == true)

        // Determinism check: 20 consecutive runs produce byte-identical outputs and SHA-256 digests
        for _ in 0..<20 {
            let nextRun = emitter.emitAll(tokens: resolved)
            for eco in TokenEcosystem.allCases {
                #expect(nextRun[eco]?.content == firstRun[eco]?.content)
                #expect(nextRun[eco]?.sha256 == firstRun[eco]?.sha256)
            }
        }
    }

    @Test("WinUI 3 XAML and GTK4 CSS honor explicit dark and highContrast $extensions overrides")
    func themeExtensionsOverrideXAMLAndGTKCSS() throws {
        let themedJSON = """
        {
          "color": {
            "$type": "color",
            "surface": {
              "canvas": {
                "$value": "#FAFAFC",
                "$extensions": {
                  "com.faber.dark": "#1E1E22",
                  "com.faber.highContrast": "#000000"
                }
              }
            }
          }
        }
        """
        let resolved = try DTCGDocument(jsonString: themedJSON).resolve()
        let emitter = TokenEmitter()

        let xaml = emitter.emit(tokens: resolved, ecosystem: .xaml).content
        #expect(xaml.contains("#FFFAFAFC"))
        #expect(xaml.contains("#FF1E1E22"))
        #expect(xaml.contains("#FF000000"))

        let gtkCSS = emitter.emit(tokens: resolved, ecosystem: .gtkcss).content
        #expect(gtkCSS.contains("@define-color ds_color_surface_canvas #FAFAFC;"))
        #expect(gtkCSS.contains("@define-color ds_color_surface_canvas_dark #1E1E22;"))
        #expect(!gtkCSS.contains(":root {"))
    }

    @Test("DTCGDocument gracefully skips auxiliary non-DTCG maps like harmonySemanticMap while still catching untyped DTCG tokens")
    func skipsAuxiliaryNonDTCGMapsWhileRejectingUntypedDTCG() throws {
        let jsonWithAuxMap = """
        {
          "space": {
            "$type": "dimension",
            "xxs": { "$value": "4px" },
            "md": { "$value": "12px" }
          },
          "color": {
            "$type": "color",
            "primary": { "$value": "#3E4EB8" }
          },
          "harmonySemanticMap": {
            "$description": "HarmonyOS NEXT system resource mappings",
            "color": {
              "alert": { "$value": "sys.color.alert" },
              "brand": { "$value": "sys.color.brand" }
            },
            "space": {
              "xs": { "$value": "{space.xxs}" },
              "touchMin": { "$value": "48px" }
            },
            "symbol": {
              "chat": { "$value": "sys.symbol.message" }
            }
          }
        }
        """
        let doc = try DTCGDocument(jsonString: jsonWithAuxMap)
        #expect(doc.skippedAuxiliaryGroups == ["harmonySemanticMap"])
        let resolved = try doc.resolve()
        #expect(resolved.tokens.count == 3)
        #expect(resolved.color(at: "color.primary")?.hexString == "#3E4EB8")
        #expect(resolved.dimension(at: "space.md") == DimensionValue(value: 12, unit: .px))

        // Real untyped DTCG color group MUST still fail with missingType
        let untypedColorJSON = """
        {
          "color": {
            "primary": { "$value": "#3E4EB8" }
          }
        }
        """
        let badDoc = try DTCGDocument(jsonString: untypedColorJSON)
        #expect(throws: DTCGError.missingType(token: "color.primary")) {
            _ = try badDoc.resolve()
        }
    }
}
