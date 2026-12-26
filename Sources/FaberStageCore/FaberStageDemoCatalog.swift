import Foundation

/// Built-in 3-variant native macOS 27 Liquid Glass studio redesign demo (`stage.mock.v1`).
/// Ships authentic English (`en`), Simplified Chinese (`zh`), and Japanese (`ja`) copy.
public enum FaberStageDemoCatalog {
    public static func healthStudioDocument() -> StageMockDocument {
        StageMockDocument(
            schema: "stage.mock.v1",
            id: "faber-health-studio",
            title: "Faber Studio",
            localizedTitles: [
                "en": "Faber Studio",
                "zh": "Faber 工作台",
                "ja": "Faber スタジオ",
            ],
            epoch: 1,
            activeVariant: "A",
            theme: .light,
            locale: .en,
            window: StageWindowSpec(width: 1120, height: 720, scale: 2),
            variants: [
                variantA(),
                variantB(),
                variantC(),
            ]
        )
    }

    // MARK: - Variant A: 3-Column Studio Split

    private static func variantA() -> StageVariant {
        StageVariant(
            id: "A",
            label: "3-Column Studio Split",
            summary: "Native NavigationSplitView with sidebar rail, grouped health canvas, and trailing inspector",
            localizedLabels: [
                "en": "3-Column Studio Split",
                "zh": "三栏工作室布局",
                "ja": "3カラムスタジオ",
            ],
            localizedSummaries: [
                "en": "Native NavigationSplitView with sidebar rail, grouped health canvas, and trailing inspector",
                "zh": "原生三栏分栏视图：左侧导航、中间健康总览画布、右侧实时检查器",
                "ja": "サイドバー、メインキャンバス、インスペクタを備えたネイティブ3カラム構成",
            ],
            root: StageNode(
                id: "a-split",
                kind: .navigationSplit,
                children: [
                    StageNode(
                        id: "a-sidebar",
                        kind: .sidebar,
                        title: "Faber Studio",
                        subtitle: "macOS 27 • Liquid Glass",
                        symbol: "cube.transparent.fill",
                        localizedTitle: ["en": "Faber Studio", "zh": "Faber 工作台", "ja": "Faber スタジオ"],
                        localizedSubtitle: ["en": "macOS 27 • Liquid Glass", "zh": "macOS 27 • 液态玻璃", "ja": "macOS 27 • リキッドグラス"],
                        children: [
                            StageNode(
                                id: "a-nav-main",
                                kind: .section,
                                title: "Workspace",
                                localizedTitle: ["en": "Workspace", "zh": "工作区", "ja": "ワークスペース"],
                                children: [
                                    StageNode(
                                        id: "a-nav-overview",
                                        kind: .badge,
                                        title: "Overview",
                                        value: "6",
                                        symbol: "rectangle.grid.2x2.fill",
                                        tone: .accent,
                                        selected: true,
                                        localizedTitle: ["en": "Overview", "zh": "总览", "ja": "概要"]
                                    ),
                                    StageNode(
                                        id: "a-nav-targets",
                                        kind: .badge,
                                        title: "Live Targets",
                                        value: "4",
                                        symbol: "macwindow.on.rectangle",
                                        tone: .success,
                                        localizedTitle: ["en": "Live Targets", "zh": "运行目标", "ja": "ライブ対象"]
                                    ),
                                    StageNode(
                                        id: "a-nav-diffs",
                                        kind: .badge,
                                        title: "Visual Diffs",
                                        value: "2",
                                        symbol: "square.on.square.dashed",
                                        tone: .warning,
                                        localizedTitle: ["en": "Visual Diffs", "zh": "视觉对比", "ja": "視覚差分"]
                                    ),
                                    StageNode(
                                        id: "a-nav-stage",
                                        kind: .badge,
                                        title: "Stage Mocks",
                                        value: "A/B/C",
                                        symbol: "wand.and.stars",
                                        tone: .info,
                                        localizedTitle: ["en": "Stage Mocks", "zh": "原生原型", "ja": "ステージモック"]
                                    ),
                                ]
                            ),
                            StageNode(
                                id: "a-nav-system",
                                kind: .section,
                                title: "Verification",
                                localizedTitle: ["en": "Verification", "zh": "校验", "ja": "検証"],
                                children: [
                                    StageNode(
                                        id: "a-nav-hig",
                                        kind: .badge,
                                        title: "HIG Audit",
                                        value: "0 err",
                                        symbol: "checkmark.shield.fill",
                                        tone: .success,
                                        localizedTitle: ["en": "HIG Audit", "zh": "规范审计", "ja": "HIG監査"],
                                        localizedValue: ["en": "0 err", "zh": "0 错误", "ja": "0 件"]
                                    ),
                                    StageNode(
                                        id: "a-nav-settings",
                                        kind: .badge,
                                        title: "Environment",
                                        symbol: "gearshape.fill",
                                        tone: .neutral,
                                        localizedTitle: ["en": "Environment", "zh": "环境设置", "ja": "環境設定"]
                                    ),
                                ]
                            ),
                        ]
                    ),
                    StageNode(
                        id: "a-detail",
                        kind: .detail,
                        title: "Platform Health",
                        subtitle: "Isolated local VMs and proved native UI gates",
                        value: "Variant A",
                        symbol: "checkmark.seal.fill",
                        tone: .success,
                        localizedTitle: ["en": "Platform Health", "zh": "平台健康总览", "ja": "プラットフォーム健全性"],
                        localizedSubtitle: [
                            "en": "Isolated local VMs and proved native UI gates",
                            "zh": "隔离本地虚拟机与形式化验证的原生界面闸门",
                            "ja": "分離ローカルVMと形式検証済みネイティブUIゲート",
                        ],
                        localizedValue: ["en": "Variant A", "zh": "方案 A", "ja": "案 A"],
                        children: [
                            StageNode(
                                id: "a-metrics",
                                kind: .hstack,
                                spacing: "md",
                                children: [
                                    StageNode(
                                        id: "a-m1",
                                        kind: .metric,
                                        title: "Verified Targets",
                                        subtitle: "macOS • iOS • Android • Web",
                                        value: "4 / 4",
                                        delta: "+100%",
                                        symbol: "checkmark.circle.fill",
                                        tone: .success,
                                        localizedTitle: ["en": "Verified Targets", "zh": "已验证目标", "ja": "検証済み対象"],
                                        localizedSubtitle: ["en": "macOS • iOS • Android • Web", "zh": "macOS • iOS • Android • Web", "ja": "macOS • iOS • Android • Web"]
                                    ),
                                    StageNode(
                                        id: "a-m2",
                                        kind: .metric,
                                        title: "Proof Clauses",
                                        subtitle: "Rattle T2 • 0 escapes",
                                        value: "48",
                                        delta: "9/9 killed",
                                        symbol: "lock.shield.fill",
                                        tone: .accent,
                                        localizedTitle: ["en": "Proof Clauses", "zh": "形式化定理", "ja": "証明条項"],
                                        localizedSubtitle: ["en": "Rattle T2 • 0 escapes", "zh": "Rattle T2 • 0 逃逸", "ja": "Rattle T2 • 逸脱 0"],
                                        localizedValue: ["en": "48", "zh": "48", "ja": "48"]
                                    ),
                                    StageNode(
                                        id: "a-m3",
                                        kind: .metric,
                                        title: "Visual Score",
                                        subtitle: "SSIM perceptual match",
                                        value: "0.992",
                                        delta: "2x PNG",
                                        symbol: "eye.fill",
                                        tone: .info,
                                        localizedTitle: ["en": "Visual Score", "zh": "视觉一致度", "ja": "視覚スコア"],
                                        localizedSubtitle: ["en": "SSIM perceptual match", "zh": "SSIM 感知匹配度", "ja": "SSIM 知覚一致率"]
                                    ),
                                ]
                            ),
                            StageNode(
                                id: "a-banner",
                                kind: .banner,
                                title: "All 3 native layouts compile cleanly to SwiftUI",
                                subtitle: "Export directly with zero HTML wrappers and strict design tokens.",
                                symbol: "sparkles",
                                tone: .accent,
                                localizedTitle: [
                                    "en": "All 3 native layouts compile cleanly to SwiftUI",
                                    "zh": "全部 3 套原生方案均可直接导出为可编译 SwiftUI 代码",
                                    "ja": "3つのネイティブ案すべてがSwiftUIコードへそのまま出力可能",
                                ],
                                localizedSubtitle: [
                                    "en": "Export directly with zero HTML wrappers and strict design tokens.",
                                    "zh": "零 HTML 套壳，严格遵循设计令牌与 Liquid Glass 规范。",
                                    "ja": "HTMLラッパー不要、デザイントークン準拠で出力します。",
                                ],
                                children: [
                                    StageNode(
                                        id: "a-export-btn",
                                        kind: .button,
                                        title: "Export SwiftUI",
                                        symbol: "square.and.arrow.up",
                                        buttonStyle: .borderedProminent,
                                        localizedTitle: ["en": "Export SwiftUI", "zh": "导出 SwiftUI", "ja": "SwiftUI出力"]
                                    ),
                                ]
                            ),
                            StageNode(
                                id: "a-targets-section",
                                kind: .section,
                                title: "Connected Previews",
                                subtitle: "Updated just now",
                                symbol: "display.2",
                                localizedTitle: ["en": "Connected Previews", "zh": "已连接预览环境", "ja": "接続済みプレビュー"],
                                localizedSubtitle: ["en": "Updated just now", "zh": "刚刚更新", "ja": "たった今更新"],
                                children: [
                                    StageNode(
                                        id: "a-target-list",
                                        kind: .list,
                                        children: [
                                            StageNode(
                                                id: "a-row-mac",
                                                kind: .badge,
                                                title: "macOS 27 Studio Window",
                                                subtitle: "Liquid Glass • 1120 × 720 @2x",
                                                value: "Ready",
                                                symbol: "laptopcomputer",
                                                tone: .success,
                                                localizedTitle: ["en": "macOS 27 Studio Window", "zh": "macOS 27 工作室窗口", "ja": "macOS 27 スタジオウィンドウ"],
                                                localizedSubtitle: ["en": "Liquid Glass • 1120 × 720 @2x", "zh": "液态玻璃 • 1120 × 720 @2x", "ja": "Liquid Glass • 1120 × 720 @2x"],
                                                localizedValue: ["en": "Ready", "zh": "就绪", "ja": "準備完了"]
                                            ),
                                            StageNode(
                                                id: "a-row-ios",
                                                kind: .badge,
                                                title: "iOS 26 Compact Shell",
                                                subtitle: "Dynamic Type • VoiceOver checked",
                                                value: "Passing",
                                                symbol: "iphone",
                                                tone: .success,
                                                localizedTitle: ["en": "iOS 26 Compact Shell", "zh": "iOS 26 紧凑视图", "ja": "iOS 26 コンパクト画面"],
                                                localizedSubtitle: ["en": "Dynamic Type • VoiceOver checked", "zh": "动态字号 • 旁白已验证", "ja": "Dynamic Type • VoiceOver済"],
                                                localizedValue: ["en": "Passing", "zh": "通过", "ja": "合格"]
                                            ),
                                            StageNode(
                                                id: "a-row-zh",
                                                kind: .badge,
                                                title: "CJK Optical Review (zh-Hans)",
                                                subtitle: "PingFang SC fallback & truncation check",
                                                value: "Active",
                                                symbol: "character.textbox",
                                                tone: .info,
                                                localizedTitle: ["en": "CJK Optical Review (zh-Hans)", "zh": "中文排版光学检查", "ja": "CJK 光学チェック"],
                                                localizedSubtitle: ["en": "PingFang SC fallback & truncation check", "zh": "苹方字体回退与截断保护", "ja": "CJKフォントフォールバック確認"],
                                                localizedValue: ["en": "Active", "zh": "检查中", "ja": "実行中"]
                                            ),
                                        ]
                                    ),
                                ]
                            ),
                        ]
                    ),
                    StageNode(
                        id: "a-inspector",
                        kind: .inspector,
                        title: "Inspector",
                        symbol: "sidebar.trailing",
                        localizedTitle: ["en": "Inspector", "zh": "检查器", "ja": "インスペクタ"],
                        children: [
                            StageNode(
                                id: "a-insp-mode",
                                kind: .section,
                                title: "Appearance",
                                localizedTitle: ["en": "Appearance", "zh": "外观", "ja": "外観"],
                                children: [
                                    StageNode(
                                        id: "a-insp-picker",
                                        kind: .picker,
                                        title: "Mode",
                                        options: ["Light", "Dark", "Auto"],
                                        selectedOption: 0,
                                        pickerStyle: "segmented",
                                        localizedTitle: ["en": "Mode", "zh": "模式", "ja": "モード"],
                                        localizedOptions: [
                                            "en": ["Light", "Dark", "Auto"],
                                            "zh": ["浅色", "深色", "自动"],
                                            "ja": ["ライト", "ダーク", "自動"],
                                        ]
                                    ),
                                    StageNode(
                                        id: "a-insp-glass",
                                        kind: .toggle,
                                        title: "Liquid Glass Chrome",
                                        subtitle: "macOS 26+ native material",
                                        isOn: true,
                                        localizedTitle: ["en": "Liquid Glass Chrome", "zh": "液态玻璃工具栏", "ja": "リキッドグラス"],
                                        localizedSubtitle: ["en": "macOS 26+ native material", "zh": "macOS 26+ 原生材质", "ja": "macOS 26+ 純正マテリアル"]
                                    ),
                                    StageNode(
                                        id: "a-insp-strict",
                                        kind: .toggle,
                                        title: "Strict Token Gate",
                                        subtitle: "Zero magic numbers",
                                        isOn: true,
                                        localizedTitle: ["en": "Strict Token Gate", "zh": "严格令牌约束", "ja": "トークン厳格検査"],
                                        localizedSubtitle: ["en": "Zero magic numbers", "zh": "零硬编码数值", "ja": "マジックナンバー禁止"]
                                    ),
                                    StageNode(
                                        id: "a-insp-isolation",
                                        kind: .toggle,
                                        title: "Local VM Isolation",
                                        subtitle: "Protect active desktop",
                                        isOn: true,
                                        localizedTitle: ["en": "Local VM Isolation", "zh": "本地虚拟机隔离", "ja": "ローカルVM分離"],
                                        localizedSubtitle: ["en": "Protect active desktop", "zh": "不干扰当前桌面", "ja": "作業デスクトップを保護"]
                                    ),
                                ]
                            ),
                            StageNode(
                                id: "a-insp-proof",
                                kind: .card,
                                title: "Kernel Receipt",
                                subtitle: "Gen #1 • Fenced",
                                value: "Proved",
                                symbol: "checkmark.shield.fill",
                                tone: .success,
                                localizedTitle: ["en": "Kernel Receipt", "zh": "内核证明回执", "ja": "カーネル証明"],
                                localizedSubtitle: ["en": "Gen #1 • Fenced", "zh": "代际 #1 • 栅栏保护", "ja": "世代 #1 • フェンス済"],
                                localizedValue: ["en": "Proved", "zh": "已证明", "ja": "証明済"],
                                children: [
                                    StageNode(
                                        id: "a-insp-note",
                                        kind: .text,
                                        title: "All 7 total functions passed AnTT with 0 escapes and 1,778 frozen replay vectors.",
                                        tone: .neutral,
                                        textRole: .caption,
                                        localizedTitle: [
                                            "en": "All 7 total functions passed AnTT with 0 escapes and 1,778 frozen replay vectors.",
                                            "zh": "全部 7 个全函数通过 AnTT 证明，0 逃逸，已冻结 1,778 条回放向量。",
                                            "ja": "全7関数がAnTT証明を通過（逸脱0、凍結ベクタ1,778件）。",
                                        ]
                                    ),
                                ]
                            ),
                            StageNode(id: "a-insp-sp", kind: .spacer),
                            StageNode(
                                id: "a-insp-cta",
                                kind: .button,
                                title: "Capture @2x Snapshot",
                                symbol: "camera.aperture",
                                buttonStyle: .bordered,
                                localizedTitle: ["en": "Capture @2x Snapshot", "zh": "截取 @2x 实机快照", "ja": "@2x スナップショット"]
                            ),
                        ]
                    ),
                ]
            )
        )
    }

    // MARK: - Variant B: Compact Floating Inspector Glass

    private static func variantB() -> StageVariant {
        StageVariant(
            id: "B",
            label: "Compact Floating Inspector Glass",
            summary: "Wide editorial workspace topped by a floating GlassEffectContainer bar and detached glass inspector card",
            localizedLabels: [
                "en": "Compact Floating Inspector Glass",
                "zh": "悬浮玻璃检查器",
                "ja": "フローティングガラス案",
            ],
            localizedSummaries: [
                "en": "Wide editorial workspace topped by a floating GlassEffectContainer bar and detached glass inspector card",
                "zh": "宽幅画布搭配顶部悬浮液态玻璃控制栏与右侧独立玻璃检查卡片",
                "ja": "浮遊GlassEffectContainerバーと独立ガラスインスペクタを組み合わせたワイド構成",
            ],
            root: StageNode(
                id: "b-root",
                kind: .vstack,
                spacing: "lg",
                children: [
                    StageNode(
                        id: "b-top-glass",
                        kind: .glassGroup,
                        children: [
                            StageNode(
                                id: "b-brand",
                                kind: .badge,
                                title: "Faber Stage • Variant B",
                                symbol: "cube.transparent.fill",
                                tone: .accent,
                                localizedTitle: ["en": "Faber Stage • Variant B", "zh": "Faber Stage • 方案 B", "ja": "Faber Stage • 案 B"]
                            ),
                            StageNode(id: "b-top-sp1", kind: .spacer),
                            StageNode(
                                id: "b-top-picker",
                                kind: .picker,
                                title: "Canvas",
                                options: ["Overview", "Targets", "Diffs"],
                                selectedOption: 0,
                                pickerStyle: "segmented",
                                localizedTitle: ["en": "Canvas", "zh": "画布", "ja": "キャンバス"],
                                localizedOptions: [
                                    "en": ["Overview", "Targets", "Diffs"],
                                    "zh": ["总览", "目标", "对比"],
                                    "ja": ["概要", "対象", "差分"],
                                ]
                            ),
                            StageNode(id: "b-top-sp2", kind: .spacer),
                            StageNode(
                                id: "b-run-btn",
                                kind: .button,
                                title: "Run Audit",
                                symbol: "play.fill",
                                buttonStyle: .glassProminent,
                                localizedTitle: ["en": "Run Audit", "zh": "执行审计", "ja": "監査を実行"]
                            ),
                        ]
                    ),
                    StageNode(
                        id: "b-body-row",
                        kind: .hstack,
                        spacing: "top",
                        children: [
                            StageNode(
                                id: "b-main-col",
                                kind: .vstack,
                                spacing: "lg",
                                children: [
                                    StageNode(
                                        id: "b-hero-text",
                                        kind: .text,
                                        title: "Live Native Readiness",
                                        textRole: .largeTitle,
                                        localizedTitle: ["en": "Live Native Readiness", "zh": "原生就绪看板", "ja": "ネイティブ準備状況"]
                                    ),
                                    StageNode(
                                        id: "b-metrics-grid",
                                        kind: .hstack,
                                        spacing: "md",
                                        children: [
                                            StageNode(
                                                id: "b-m1",
                                                kind: .metric,
                                                title: "Render Fidelity",
                                                subtitle: "WindowServer @2x",
                                                value: "100%",
                                                delta: "Native",
                                                symbol: "sparkles.rectangle.stack.fill",
                                                tone: .accent,
                                                localizedTitle: ["en": "Render Fidelity", "zh": "渲染保真度", "ja": "描画忠実度"],
                                                localizedSubtitle: ["en": "WindowServer @2x", "zh": "WindowServer @2x", "ja": "WindowServer @2x"],
                                                localizedValue: ["en": "100%", "zh": "100%", "ja": "100%"]
                                            ),
                                            StageNode(
                                                id: "b-m2",
                                                kind: .metric,
                                                title: "Replay Drift",
                                                subtitle: "1,778 vectors",
                                                value: "0",
                                                delta: "Proved",
                                                symbol: "checkmark.shield.fill",
                                                tone: .success,
                                                localizedTitle: ["en": "Replay Drift", "zh": "回放偏差", "ja": "リプレイ差分"],
                                                localizedSubtitle: ["en": "1,778 vectors", "zh": "1,778 条向量", "ja": "1,778 ベクタ"]
                                            ),
                                        ]
                                    ),
                                    StageNode(
                                        id: "b-cards",
                                        kind: .list,
                                        children: [
                                            StageNode(
                                                id: "b-r1",
                                                kind: .badge,
                                                title: "Floating Glass Inspector",
                                                subtitle: "Zero sidebar chrome maximizes review canvas width",
                                                value: "Active",
                                                symbol: "macwindow",
                                                tone: .accent,
                                                localizedTitle: ["en": "Floating Glass Inspector", "zh": "悬浮玻璃检查面板", "ja": "フローティングインスペクタ"],
                                                localizedSubtitle: [
                                                    "en": "Zero sidebar chrome maximizes review canvas width",
                                                    "zh": "隐藏固定侧栏，为审查画布释放最大横向空间",
                                                    "ja": "サイドバーを省きレビュー面積を最大化",
                                                ],
                                                localizedValue: ["en": "Active", "zh": "当前", "ja": "選択中"]
                                            ),
                                            StageNode(
                                                id: "b-r2",
                                                kind: .badge,
                                                title: "SwiftUI Hot-Swap Ready",
                                                subtitle: "Drop any standalone View.swift to preview in seconds",
                                                value: "Gate OK",
                                                symbol: "bolt.fill",
                                                tone: .success,
                                                localizedTitle: ["en": "SwiftUI Hot-Swap Ready", "zh": "支持 SwiftUI 单文件热替换", "ja": "SwiftUI ホットスワップ対応"],
                                                localizedSubtitle: [
                                                    "en": "Drop any standalone View.swift to preview in seconds",
                                                    "zh": "传入独立 View.swift 文件即可秒级编译预览",
                                                    "ja": "単体 View.swift を数秒でコンパイル・描画",
                                                ],
                                                localizedValue: ["en": "Gate OK", "zh": "闸门通过", "ja": "通過"]
                                            ),
                                            StageNode(
                                                id: "b-r3",
                                                kind: .badge,
                                                title: "Non-Nested Glass Surface",
                                                subtitle: "Respects Apple HIG translucent hierarchy",
                                                value: "Clean",
                                                symbol: "square.stack.3d.up.fill",
                                                tone: .info,
                                                localizedTitle: ["en": "Non-Nested Glass Surface", "zh": "无嵌套玻璃层级", "ja": "非ネストガラス構成"],
                                                localizedSubtitle: [
                                                    "en": "Respects Apple HIG translucent hierarchy",
                                                    "zh": "严格遵守 Apple HIG 半透明材质层次约束",
                                                    "ja": "Apple HIGの透過階層ルールを遵守",
                                                ],
                                                localizedValue: ["en": "Clean", "zh": "合规", "ja": "準拠"]
                                            ),
                                        ]
                                    ),
                                ]
                            ),
                            StageNode(
                                id: "b-floating-card",
                                kind: .card,
                                title: "Floating Inspector",
                                subtitle: "Detached Liquid Glass",
                                value: "2x",
                                symbol: "slider.horizontal.below.rectangle",
                                tone: .accent,
                                spacing: "glass",
                                localizedTitle: ["en": "Floating Inspector", "zh": "悬浮检查器", "ja": "フローティング検査"],
                                localizedSubtitle: ["en": "Detached Liquid Glass", "zh": "独立液态玻璃卡片", "ja": "独立リキッドグラス"],
                                children: [
                                    StageNode(
                                        id: "b-t1",
                                        kind: .toggle,
                                        title: "Dynamic Type Preview",
                                        isOn: true,
                                        localizedTitle: ["en": "Dynamic Type Preview", "zh": "动态字号预览", "ja": "Dynamic Type 確認"]
                                    ),
                                    StageNode(
                                        id: "b-t2",
                                        kind: .toggle,
                                        title: "Semantic Colors Only",
                                        isOn: true,
                                        localizedTitle: ["en": "Semantic Colors Only", "zh": "仅使用语义色彩", "ja": "セマンティックカラー限定"]
                                    ),
                                    StageNode(
                                        id: "b-t3",
                                        kind: .toggle,
                                        title: "Reduce Transparency",
                                        isOn: false,
                                        localizedTitle: ["en": "Reduce Transparency", "zh": "降低透明度", "ja": "透明度を下げる"]
                                    ),
                                    StageNode(
                                        id: "b-pick-loc",
                                        kind: .picker,
                                        title: "Locale",
                                        options: ["EN", "中文", "日本語"],
                                        selectedOption: 1,
                                        pickerStyle: "segmented",
                                        localizedTitle: ["en": "Locale", "zh": "语言", "ja": "言語"]
                                    ),
                                    StageNode(
                                        id: "b-export-btn",
                                        kind: .button,
                                        title: "Promote to App Target",
                                        symbol: "arrow.up.forward.app.fill",
                                        buttonStyle: .glassProminent,
                                        localizedTitle: ["en": "Promote to App Target", "zh": "采纳并导出代码", "ja": "アプリへ反映"]
                                    ),
                                ]
                            ),
                        ]
                    ),
                ]
            )
        )
    }

    // MARK: - Variant C: Focused Single-Canvas + Toolbar Pill

    private static func variantC() -> StageVariant {
        StageVariant(
            id: "C",
            label: "Focused Single-Canvas + Toolbar Pill",
            summary: "Calm, distraction-free editorial canvas anchored by a centered glass toolbar pill and grouped form",
            localizedLabels: [
                "en": "Focused Single-Canvas + Toolbar Pill",
                "zh": "聚焦单画布 + 工具栏胶囊",
                "ja": "フォーカス単一キャンバス案",
            ],
            localizedSummaries: [
                "en": "Calm, distraction-free editorial canvas anchored by a centered glass toolbar pill and grouped form",
                "zh": "克制极简的单画布布局，居中液态玻璃胶囊工具栏搭配分组设置表单",
                "ja": "中央のガラスツールバーとグループ化フォームで構成された静謐な単一キャンバス",
            ],
            root: StageNode(
                id: "c-root",
                kind: .vstack,
                spacing: "focused",
                children: [
                    StageNode(
                        id: "c-pill-bar",
                        kind: .glassGroup,
                        children: [
                            StageNode(
                                id: "c-pill-title",
                                kind: .badge,
                                title: "Variant C",
                                symbol: "target",
                                tone: .accent,
                                localizedTitle: ["en": "Variant C", "zh": "方案 C", "ja": "案 C"]
                            ),
                            StageNode(id: "c-sp1", kind: .spacer),
                            StageNode(
                                id: "c-pill-seg",
                                kind: .picker,
                                title: "Step",
                                options: ["Design", "Verify", "Export"],
                                selectedOption: 1,
                                pickerStyle: "segmented",
                                localizedTitle: ["en": "Step", "zh": "阶段", "ja": "工程"],
                                localizedOptions: [
                                    "en": ["Design", "Verify", "Export"],
                                    "zh": ["设计", "验证", "导出"],
                                    "ja": ["設計", "検証", "出力"],
                                ]
                            ),
                            StageNode(id: "c-sp2", kind: .spacer),
                            StageNode(
                                id: "c-pill-export",
                                kind: .button,
                                title: "Export",
                                symbol: "square.and.arrow.up",
                                buttonStyle: .glassProminent,
                                localizedTitle: ["en": "Export", "zh": "导出", "ja": "出力"]
                            ),
                        ]
                    ),
                    StageNode(
                        id: "c-heading",
                        kind: .text,
                        title: "Ready to Review Your Native Mock",
                        textRole: .largeTitle,
                        localizedTitle: [
                            "en": "Ready to Review Your Native Mock",
                            "zh": "原生界面原型已就绪",
                            "ja": "ネイティブモックの確認準備完了",
                        ]
                    ),
                    StageNode(
                        id: "c-sub",
                        kind: .text,
                        title: "One focused column keeps typography, spacing, and real macOS 27 controls effortless to evaluate.",
                        tone: .neutral,
                        textRole: .callout,
                        localizedTitle: [
                            "en": "One focused column keeps typography, spacing, and real macOS 27 controls effortless to evaluate.",
                            "zh": "单一聚焦列让你专注审视字体层级、留白节奏与真实 macOS 27 原生控件手感。",
                            "ja": "単一カラムでタイポグラフィ、余白、macOS 27純正コントロールを落ち着いて評価できます。",
                        ]
                    ),
                    StageNode(
                        id: "c-form",
                        kind: .form,
                        children: [
                            StageNode(
                                id: "c-sec-gates",
                                kind: .section,
                                title: "Quality Gates",
                                subtitle: "All green",
                                symbol: "checkmark.shield",
                                localizedTitle: ["en": "Quality Gates", "zh": "质量闸门", "ja": "品質ゲート"],
                                localizedSubtitle: ["en": "All green", "zh": "全部通过", "ja": "すべて通過"],
                                children: [
                                    StageNode(
                                        id: "c-g1",
                                        kind: .toggle,
                                        title: "Zero HTML / Wireframe Fallbacks",
                                        subtitle: "Verified by stage_export_purity_guard",
                                        isOn: true,
                                        localizedTitle: ["en": "Zero HTML / Wireframe Fallbacks", "zh": "禁止 HTML 与线框降级", "ja": "HTML・ワイヤーフレーム禁止"],
                                        localizedSubtitle: ["en": "Verified by stage_export_purity_guard", "zh": "已通过导出纯净守卫校验", "ja": "出力純度ガードで検証済"]
                                    ),
                                    StageNode(
                                        id: "c-g2",
                                        kind: .toggle,
                                        title: "Monotonic Generation Fencing",
                                        subtitle: "Drops stale hot-reload frames automatically",
                                        isOn: true,
                                        localizedTitle: ["en": "Monotonic Generation Fencing", "zh": "单调代际栅栏", "ja": "単調世代フェンシング"],
                                        localizedSubtitle: ["en": "Drops stale hot-reload frames automatically", "zh": "自动丢弃过期热更新帧", "ja": "古い更新フレームを自動破棄"]
                                    ),
                                    StageNode(
                                        id: "c-g3",
                                        kind: .toggle,
                                        title: "Compilable SwiftUI Output",
                                        subtitle: "Emits zero magic numbers outside Tokens",
                                        isOn: true,
                                        localizedTitle: ["en": "Compilable SwiftUI Output", "zh": "可编译 SwiftUI 代码", "ja": "コンパイル可能SwiftUI出力"],
                                        localizedSubtitle: ["en": "Emits zero magic numbers outside Tokens", "zh": "Tokens 外零魔法数字", "ja": "Tokens外の数値直書きゼロ"]
                                    ),
                                ]
                            ),
                            StageNode(
                                id: "c-banner",
                                kind: .banner,
                                title: "Switch seamlessly between Variants A, B, and C",
                                subtitle: "Compare Light, Dark, and Chinese layouts side-by-side before writing production UI code.",
                                symbol: "square.split.2x2",
                                tone: .success,
                                localizedTitle: [
                                    "en": "Switch seamlessly between Variants A, B, and C",
                                    "zh": "一键切换方案 A / B / C 对比",
                                    "ja": "案A・B・Cを瞬時に比較切り替え",
                                ],
                                localizedSubtitle: [
                                    "en": "Compare Light, Dark, and Chinese layouts side-by-side before writing production UI code.",
                                    "zh": "在正式编写业务界面前直观对比浅色、深色与中文排版效果。",
                                    "ja": "実装前にライト・ダーク・多言語表示を並べて確認できます。",
                                ],
                                children: [
                                    StageNode(
                                        id: "c-btn-primary",
                                        kind: .button,
                                        title: "Approve Variant C",
                                        symbol: "checkmark.circle.fill",
                                        buttonStyle: .borderedProminent,
                                        localizedTitle: ["en": "Approve Variant C", "zh": "选定方案 C", "ja": "案Cを採用"]
                                    ),
                                ]
                            ),
                        ]
                    ),
                ]
            )
        )
    }
}
