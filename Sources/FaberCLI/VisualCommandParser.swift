import FaberCore
import FaberProtocol
import FaberRuntime
import FaberSpecRegistry
import Foundation

extension CLIParser {
    static func parseDiff(_ args: [String]) throws -> CLICommand {
        var beforePath: String?
        var afterPath: String?
        var outputSheetPath: String?
        var heatmapPath: String?
        var threshold: Double = VisualDiffEngine.defaultThreshold
        var minSSIM: Double = VisualDiffEngine.defaultSSIMThreshold
        var ignoreRegions: [IgnoreRegion] = []
        var json = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "diff")
            } else if arg == "--json" {
                json = true
                i += 1
            } else if let (flag, inlineValue) = splitFlag(arg) {
                switch flag {
                case "--out", "-o", "--contact-sheet":
                    outputSheetPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--heatmap":
                    heatmapPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--threshold":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let val = Double(raw), val.isFinite, (0.0...1.0).contains(val) else {
                        throw CLIError.usage("Invalid --threshold '\(raw)': expected a float in 0.0...1.0.")
                    }
                    threshold = val
                case "--min-ssim", "--ssim-threshold":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let val = Double(raw), val.isFinite, (0.0...1.0).contains(val) else {
                        throw CLIError.usage("Invalid --min-ssim '\(raw)': expected a float in 0.0...1.0.")
                    }
                    minSSIM = val
                case "--ignore":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    ignoreRegions.append(try IgnoreRegion.parse(raw))
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'diff'.")
                }
            } else if beforePath == nil {
                beforePath = arg
                i += 1
            } else if afterPath == nil {
                afterPath = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected positional argument '\(arg)' for 'diff'.")
            }
        }

        guard let before = beforePath, let after = afterPath else {
            throw CLIError.usage("Usage: faber diff <before> <after> [--out <sheet.png>] [--heatmap <heatmap.png>] [--threshold <0.01>] [--min-ssim <0.95>] [--ignore <x,y,w,h>] [--json]")
        }
        return .diff(
            beforePath: before,
            afterPath: after,
            outputSheetPath: outputSheetPath,
            heatmapPath: heatmapPath,
            threshold: threshold,
            minSSIM: minSSIM,
            ignoreRegions: ignoreRegions,
            json: json
        )
    }

    static func parseBaseline(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            return .help(subcommand: "baseline")
        }
        let rest = Array(args.dropFirst())

        switch sub {
        case "-h", "--help", "help":
            return .help(subcommand: "baseline")

        case "save", "promote":
            var imagePath: String?
            var platform: String?
            var name: String?
            var theme = "light"
            var posture = "default"
            var dirPath: String?
            var scale = 1.0
            var ignoreRegions: [IgnoreRegion] = []
            var json = false

            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "baseline")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        platform = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--name", "--route", "-n":
                        name = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--theme":
                        theme = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--posture":
                        posture = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--dir", "--baselines-dir":
                        dirPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--scale":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let val = Double(raw), val.isFinite, val > 0 else {
                            throw CLIError.usage("Invalid --scale '\(raw)': expected a positive number.")
                        }
                        scale = val
                    case "--ignore":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        ignoreRegions.append(try IgnoreRegion.parse(raw))
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'baseline save'.")
                    }
                } else if imagePath == nil {
                    imagePath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'baseline save'.")
                }
            }
            guard let img = imagePath, let plat = platform, let bName = name else {
                throw CLIError.usage("Usage: faber baseline save <image.png> --platform <p> --name <n> [--theme <t>] [--posture <pos>] [--dir <root>] [--json]")
            }
            return .baseline(.save(
                imagePath: img,
                platform: plat,
                name: bName,
                theme: theme,
                posture: posture,
                dirPath: dirPath,
                scale: scale,
                ignoreRegions: ignoreRegions,
                json: json
            ))

        case "check", "diff":
            var imagePath: String?
            var platform: String?
            var name: String?
            var theme = "light"
            var posture = "default"
            var dirPath: String?
            var threshold = VisualDiffEngine.defaultThreshold
            var minSSIM = VisualDiffEngine.defaultSSIMThreshold
            var heatmapPath: String?
            var contactSheetPath: String?
            var ignoreRegions: [IgnoreRegion] = []
            var json = false

            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "baseline")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        platform = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--name", "--route", "-n":
                        name = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--theme":
                        theme = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--posture":
                        posture = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--dir", "--baselines-dir":
                        dirPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--threshold":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let val = Double(raw), val.isFinite, (0.0...1.0).contains(val) else {
                            throw CLIError.usage("Invalid --threshold '\(raw)': expected a float in 0.0...1.0.")
                        }
                        threshold = val
                    case "--min-ssim", "--ssim-threshold":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let val = Double(raw), val.isFinite, (0.0...1.0).contains(val) else {
                            throw CLIError.usage("Invalid --min-ssim '\(raw)': expected a float in 0.0...1.0.")
                        }
                        minSSIM = val
                    case "--heatmap":
                        heatmapPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--out", "-o", "--contact-sheet":
                        contactSheetPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--ignore":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        ignoreRegions.append(try IgnoreRegion.parse(raw))
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'baseline check'.")
                    }
                } else if imagePath == nil {
                    imagePath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'baseline check'.")
                }
            }
            guard let img = imagePath, let plat = platform, let bName = name else {
                throw CLIError.usage("Usage: faber baseline check <image.png> --platform <p> --name <n> [--theme <t>] [--posture <pos>] [--dir <root>] [--threshold <0.01>] [--min-ssim <0.95>] [--heatmap <png>] [--out <sheet.png>] [--json]")
            }
            return .baseline(.check(
                imagePath: img,
                platform: plat,
                name: bName,
                theme: theme,
                posture: posture,
                dirPath: dirPath,
                threshold: threshold,
                minSSIM: minSSIM,
                heatmapPath: heatmapPath,
                contactSheetPath: contactSheetPath,
                ignoreRegions: ignoreRegions,
                json: json
            ))

        case "list":
            var platform: String?
            var dirPath: String?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "baseline")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        platform = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--dir", "--baselines-dir":
                        dirPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'baseline list'.")
                    }
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'baseline list'.")
                }
            }
            return .baseline(.list(platform: platform, dirPath: dirPath, json: json))

        default:
            throw CLIError.usage("Unknown 'baseline' subcommand '\(sub)'. Valid subcommands: save, check, list.")
        }
    }

    static func parseContactSheet(_ args: [String]) throws -> CLICommand {
        var inputs: [ContactSheetInputSpec] = []
        var directoryPath: String?
        var fromLiveState = false
        var outputPath: String?
        var columns: Int?
        var cellWidth = 480
        var cellHeight = 320
        var title: String?
        var json = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "contact-sheet")
            } else if arg == "--json" {
                json = true
                i += 1
            } else if arg == "--from-live-state" {
                fromLiveState = true
                i += 1
            } else if let (flag, inlineValue) = splitFlag(arg) {
                switch flag {
                case "--out", "-o":
                    outputPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--dir", "-d":
                    directoryPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                case "--columns", "--cols", "-c":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let val = Int(raw), val > 0 else {
                        throw CLIError.usage("Invalid --columns '\(raw)': expected a positive integer.")
                    }
                    columns = val
                case "--cell-width":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let val = Int(raw), val >= 160 else {
                        throw CLIError.usage("Invalid --cell-width '\(raw)': expected an integer >= 160.")
                    }
                    cellWidth = val
                case "--cell-height":
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard let val = Int(raw), val >= 120 else {
                        throw CLIError.usage("Invalid --cell-height '\(raw)': expected an integer >= 120.")
                    }
                    cellHeight = val
                case "--title":
                    title = try consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'contact-sheet'.")
                }
            } else {
                if let eqIdx = arg.firstIndex(of: "="), eqIdx != arg.startIndex {
                    let lbl = String(arg[..<eqIdx])
                    let path = String(arg[arg.index(after: eqIdx)...])
                    inputs.append(ContactSheetInputSpec(label: lbl, path: path))
                } else {
                    inputs.append(ContactSheetInputSpec(label: nil, path: arg))
                }
                i += 1
            }
        }

        guard let out = outputPath, !out.isEmpty else {
            throw CLIError.usage("Missing required --out <sheet.png> option for 'contact-sheet'.")
        }
        return .contactSheet(
            inputs: inputs,
            directoryPath: directoryPath,
            fromLiveState: fromLiveState,
            outputPath: out,
            columns: columns,
            cellWidth: cellWidth,
            cellHeight: cellHeight,
            title: title,
            json: json
        )
    }

    static func parseMCP(_ args: [String]) throws -> CLICommand {
        for arg in args {
            if arg == "-h" || arg == "--help" {
                return .help(subcommand: "mcp")
            }
            throw CLIError.usage("Unexpected argument '\(arg)' for 'mcp'. Run 'faber mcp --help' for usage.")
        }
        return .mcp
    }

}
