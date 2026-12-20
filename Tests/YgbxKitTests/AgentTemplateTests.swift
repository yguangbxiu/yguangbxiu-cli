import XCTest
@testable import YgbxKit

@MainActor
final class AgentTemplateTests: XCTestCase {
    func testTerminalTemplateHasNoAgentEnv() {
        XCTAssertNil(AgentTemplate.terminal.makeSessionConfig().environment["YGBX_CLI_AGENT"])
    }

    func testAgentTemplatesPublishYgbxAgentEnv() {
        for template in AgentTemplate.all where template.id != "terminal" {
            XCTAssertEqual(
                template.makeSessionConfig().environment["YGBX_CLI_AGENT"],
                template.initialCommand,
                "agent template \(template.id) must publish YGBX_CLI_AGENT matching its initialCommand"
            )
        }
    }

    func testAllTemplatesAreUniqueAndIncludeTerminal() {
        let ids = AgentTemplate.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "ids must be unique")
        XCTAssertTrue(ids.contains("terminal"))
    }

    func testTerminalTemplateUsesUserDefaultShell() {
        let expected = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        XCTAssertEqual(AgentTemplate.terminal.makeSessionConfig().command, expected)
    }

    func testAgentTemplatesPickAShellWithIntegrationWrapper() {
        // Agent must run under one of our wrappers (zsh ZDOTDIR or bash
        // --rcfile) — anything else means YGBX_CLI_AGENT never fires.
        for template in AgentTemplate.all where template.id != "terminal" {
            let cmd = template.makeSessionConfig().command
            XCTAssertTrue(
                cmd == "/bin/zsh" || cmd.contains("ygbx-bash-launch-"),
                "agent template \(template.id) launched without a ygbx shell wrapper: \(cmd)"
            )
        }
    }

    func testBuiltinTemplatesHaveNoBaseAgentId() {
        for template in AgentTemplate.builtin {
            XCTAssertNil(template.baseAgentId, "builtin \(template.id) must not declare a base")
        }
    }

    func testFromCustomSnapshotsBaseAgentId() {
        let data = CustomAgentData(id: "claude-opus", baseAgentId: "claude-code")
        XCTAssertEqual(AgentTemplate.fromCustom(data).baseAgentId, "claude-code")
    }

    func testFromCustomTreatsEmptyBaseAsNil() {
        let data = CustomAgentData(id: "loose-custom", command: "aichat")
        XCTAssertNil(AgentTemplate.fromCustom(data).baseAgentId)
    }

    @MainActor
    func testOrderedKeepsHalfConfiguredCustoms() {
        // Regression: when `ordered(model:)` filtered with `!isShell`, a
        // freshly-added custom agent (initialCommand still nil until the
        // user fills `command` or picks a `baseAgentId`) vanished from
        // Settings → Agents — the user couldn't continue editing the row
        // they just created. `ordered` must keep these visible; the
        // `+` menu's own `initialCommand != nil` gate (in `visibleOrdered`)
        // is what hides them from the launch surface.
        //
        // `ordered` reads `customAgents` off `YgbxSettingsModel.shared`
        // (via `all`), so the test snapshots + restores the singleton
        // rather than constructing a fresh model.
        let model = YgbxSettingsModel.shared
        let snapshot = model.customAgents
        defer { model.customAgents = snapshot }
        model.customAgents = [CustomAgentData(id: "draft-custom")]
        let ordered = AgentTemplate.ordered(model: model)
        XCTAssertTrue(ordered.contains(where: { $0.id == "draft-custom" }),
                      "half-configured custom must stay in Settings list")
    }

    // MARK: - Terminal presets

    func testFromTerminalPresetSnapshotsPathAsExtraCwd() {
        let preset = TerminalPreset(id: "preset-1", title: "Work", path: "~/projects/foo")
        let template = AgentTemplate.fromTerminalPreset(preset)
        XCTAssertEqual(template.id, "preset-1")
        XCTAssertEqual(template.title, "Work")
        XCTAssertEqual(template.extraCwd, "~/projects/foo")
        XCTAssertNil(template.initialCommand, "presets are terminals — must not carry a binary")
        XCTAssertEqual(template.iconAsset, AgentTemplate.terminal.iconAsset)
    }

    func testFromTerminalPresetTitleFallsBackToBasename() {
        // Blank title is fine — many users will rename later. Until they
        // do, the path basename reads better than `preset-1`.
        let preset = TerminalPreset(id: "preset-1", title: "", path: "~/projects/foo")
        XCTAssertEqual(AgentTemplate.fromTerminalPreset(preset).title, "foo")
    }

    func testFromTerminalPresetTitleFallsBackToIdWhenAllBlank() {
        let preset = TerminalPreset(id: "preset-1", title: "", path: "")
        XCTAssertEqual(AgentTemplate.fromTerminalPreset(preset).title, "preset-1")
    }

    func testFromTerminalPresetTreatsEmptyPathAsNilExtraCwd() {
        // Empty path = no override → addTab falls through to the workspace
        // cwd instead of trying to expand "" via NSString.
        let preset = TerminalPreset(id: "preset-1", title: "Untouched", path: "")
        XCTAssertNil(AgentTemplate.fromTerminalPreset(preset).extraCwd)
    }

    func testVisibleOrderedDropsHiddenPresets() {
        // Toggling a preset off in Settings → Terminals should remove it
        // from the `+` menu but keep its config alive — symmetric with
        // hiding an agent via the Agents toggle.
        let model = YgbxSettingsModel()
        model.terminalPresets = [
            TerminalPreset(id: "preset-shown", title: "Shown", path: "/tmp"),
            TerminalPreset(id: "preset-hidden", title: "Hidden", path: "/var"),
        ]
        model.hiddenPresets = ["preset-hidden"]
        model.hiddenAgents = []
        model.agentOrder = []
        let ids = AgentTemplate.visibleOrdered(model: model).map(\.id)
        XCTAssertTrue(ids.contains("preset-shown"))
        XCTAssertFalse(ids.contains("preset-hidden"), "hidden preset must not appear in + menu")
    }

    func testVisibleOrderedDropsPresetsWithBlankPath() {
        // A just-added preset with no path entered yet must not pollute
        // the `+` menu — it would render as a no-op duplicate of the
        // default Terminal under a misleading "preset-N" label.
        let model = YgbxSettingsModel()
        model.terminalPresets = [
            TerminalPreset(id: "preset-blank", title: "Blank", path: ""),
            TerminalPreset(id: "preset-whitespace", title: "Whitespace", path: "   "),
            TerminalPreset(id: "preset-real", title: "Real", path: "/tmp"),
        ]
        model.hiddenAgents = []
        model.agentOrder = []
        let ids = AgentTemplate.visibleOrdered(model: model).map(\.id)
        XCTAssertFalse(ids.contains("preset-blank"), "blank-path preset must not appear in + menu")
        XCTAssertFalse(ids.contains("preset-whitespace"), "whitespace-only path counts as blank")
        XCTAssertTrue(ids.contains("preset-real"), "path-bearing preset still surfaces")
    }

    func testVisibleOrderedInsertsPresetsBetweenTerminalAndAgents() {
        // A fresh model reads the user's actual settings.json — overwrite
        // the slots we care about so the test stays deterministic across
        // machines and across whatever the developer has saved locally.
        let model = YgbxSettingsModel()
        model.terminalPresets = [
            TerminalPreset(id: "preset-a", title: "A", path: "/tmp"),
            TerminalPreset(id: "preset-b", title: "B", path: "/var"),
        ]
        model.hiddenAgents = []
        model.agentOrder = []
        let list = AgentTemplate.visibleOrdered(model: model)
        XCTAssertEqual(list.first?.id, "terminal")
        XCTAssertEqual(list[1].id, "preset-a")
        XCTAssertEqual(list[2].id, "preset-b")
        XCTAssertEqual(list[3].id, AgentTemplate.claudeCodeID,
                       "agents must follow the preset block; Claude is the first builtin agent after Terminal")
    }

    func testAskAgentPrefersLastPickThenDefaultThenFirst() {
        let model = YgbxSettingsModel()
        model.terminalPresets = []
        model.hiddenAgents = []
        model.agentOrder = []
        // Roster is recomputed per assertion — hiddenAgents changes mid-test.
        func resolved() -> String? {
            let agents = AgentTemplate.askAgents(model: model)
            return AgentTemplate.askAgent(in: agents, model: model)?.id
        }

        // The user's default IS an agent (and not the first one) → it wins.
        model.defaultAgentId = AgentTemplate.codex.id
        model.lastAskAgentId = nil
        XCTAssertEqual(resolved(), AgentTemplate.codex.id)

        // A remembered last pick beats the default.
        model.lastAskAgentId = AgentTemplate.claudeCodeID
        XCTAssertEqual(resolved(), AgentTemplate.claudeCodeID)

        // A last pick the user has since hidden must be ignored, not honored.
        model.hiddenAgents = [AgentTemplate.claudeCodeID]
        XCTAssertEqual(resolved(), AgentTemplate.codex.id)

        // Default is a shell and nothing remembered → first enabled agent.
        // (askDefault resolves the id against the non-shell roster, so a
        // shell default simply isn't found.)
        model.hiddenAgents = []
        model.lastAskAgentId = nil
        model.defaultAgentId = "terminal"
        XCTAssertEqual(resolved(), AgentTemplate.claudeCodeID)
    }

    @MainActor
    func testNewTaskTemplateShipsAsTerminalAndHonoursTheSetting() {
        let model = YgbxSettingsModel()
        // The real settings.json on a developer machine may hide some
        // builtins — keep this test independent of what is on disk.
        model.hiddenAgents = []
        model.agentOrder = []
        // Shipped default: ⌘N makes a plain terminal task, even when the
        // `+` default points at an agent.
        XCTAssertEqual(model.newTaskAgentId, AgentTemplate.terminal.id)
        model.defaultAgentId = AgentTemplate.codex.id
        XCTAssertEqual(AgentTemplate.newTaskTemplate(model: model).id, AgentTemplate.terminal.id)

        // Customising the setting points ⌘N at that agent.
        model.newTaskAgentId = AgentTemplate.codex.id
        XCTAssertEqual(AgentTemplate.newTaskTemplate(model: model).id, AgentTemplate.codex.id)

        // A stale / hidden id falls back to Terminal rather than popping a
        // picker — the keyboard gesture must always create a task.
        model.newTaskAgentId = "gone-agent"
        XCTAssertEqual(AgentTemplate.newTaskTemplate(model: model).id, AgentTemplate.terminal.id)
        model.newTaskAgentId = AgentTemplate.claudeCodeID
        model.hiddenAgents = [AgentTemplate.claudeCodeID]
        XCTAssertEqual(AgentTemplate.newTaskTemplate(model: model).id, AgentTemplate.terminal.id)
    }

    func testAskAgentsAreEnabledAgentsInUserOrder() {
        let model = YgbxSettingsModel()
        model.terminalPresets = [TerminalPreset(id: "preset-a", title: "A", path: "/tmp")]
        model.hiddenAgents = [AgentTemplate.claudeCodeID]
        model.agentOrder = [AgentTemplate.gemini.id, AgentTemplate.codex.id]

        let ids = AgentTemplate.askAgents(model: model).map(\.id)
        XCTAssertEqual(Array(ids.prefix(2)), [AgentTemplate.gemini.id, AgentTemplate.codex.id],
                       "the picker must follow the user's Settings → Agents order")
        XCTAssertFalse(ids.contains(AgentTemplate.claudeCodeID), "hidden agents stay out of the picker")
        XCTAssertFalse(ids.contains("terminal"), "shells have nothing to Ask")
        XCTAssertFalse(ids.contains("preset-a"), "terminal presets are shells too")
    }

    func testMakeSessionConfigInjectsResumeFlagForClaude() {
        let config = AgentTemplate.claudeCode.makeSessionConfig(resumeId: "abc-123")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "claude --resume abc-123")
    }

    func testMakeSessionConfigCombinesResumeAndExtras() {
        let config = AgentTemplate.claudeCode.makeSessionConfig(extraOptions: "--model opus", resumeId: "abc-123")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "claude --resume abc-123 --model opus")
    }

    func testClaudeNoSessionPersistenceDisablesConversationPersistence() {
        XCTAssertFalse(
            AgentTemplate.claudeCode.persistsConversation(
                extraOptions: "--print --no-session-persistence"
            )
        )
        XCTAssertEqual(
            AgentTemplate.claudeCode.makeSessionConfig(
                extraOptions: "--print --no-session-persistence",
                resumeId: "ephemeral-id"
            ).environment["YGBX_CLI_AGENT"],
            "claude --print --no-session-persistence"
        )
    }

    func testClaudeNoSessionPersistenceDetectionRespectsShellWords() {
        XCTAssertFalse(
            AgentTemplate.claudeCode.persistsConversation(
                extraOptions: #""--no-session-persistence" --model opus"#
            )
        )
        XCTAssertTrue(
            AgentTemplate.claudeCode.persistsConversation(
                extraOptions: #"--system-prompt "mention --no-session-persistence here""#
            )
        )
        XCTAssertTrue(
            AgentTemplate.claudeCode.persistsConversation(
                extraOptions: "# --no-session-persistence"
            )
        )
    }

    func testClaudeBasedCustomCommandCanDisableConversationPersistence() {
        let template = AgentTemplate.fromCustom(
            CustomAgentData(
                id: "claude-print",
                command: "claude --print --no-session-persistence",
                baseAgentId: AgentTemplate.claudeCodeID
            )
        )
        XCTAssertFalse(template.persistsConversation(extraOptions: nil))
    }

    func testNoSessionPersistenceOptionDoesNotAffectOtherAgents() {
        XCTAssertTrue(
            AgentTemplate.pi.persistsConversation(
                extraOptions: "--no-session-persistence"
            )
        )
    }

    func testMakeSessionConfigSkipsResumeWhenIdEmpty() {
        let config = AgentTemplate.claudeCode.makeSessionConfig(resumeId: "")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "claude")
    }

    func testMakeSessionConfigInjectsAgentSpecificResumeArguments() {
        let expected: [(AgentTemplate, String)] = [
            (.codex, "codex resume abc-123"),
            (.gemini, "gemini --resume abc-123"),
            (.opencode, "opencode --session abc-123"),
            (.amp, "amp threads continue abc-123"),
            (.cursor, "cursor-agent --resume=abc-123"),
            (.copilot, "copilot --resume=abc-123"),
            (.grok, "grok --resume abc-123"),
            (.antigravity, "agy --conversation=abc-123"),
            (.kimi, "kimi --session abc-123"),
            (.ohMyPi, "omp --resume abc-123"),
            (.reasonix, "reasonix --resume abc-123"),
            (.kiro, "kiro-cli --resume-id abc-123"),
            (.droid, "droid --resume abc-123"),
        ]
        for (template, command) in expected {
            XCTAssertEqual(
                template.makeSessionConfig(resumeId: "abc-123").environment["YGBX_CLI_AGENT"],
                command,
                "wrong resume command for \(template.id)"
            )
        }
    }

    func testEveryBuiltinAgentSupportsResume() {
        XCTAssertFalse(AgentTemplate.terminal.supportsResume)
        for template in AgentTemplate.builtin where !template.isShell {
            XCTAssertTrue(template.supportsResume, "\(template.id) must declare a resume strategy")
        }
    }

    func testResumeIdIsShellQuotedWhenUnexpectedCharactersAppear() {
        let config = AgentTemplate.codex.makeSessionConfig(resumeId: "id; echo injected")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "codex resume 'id; echo injected'")
    }

    func testMakeSessionConfigInjectsResumeForClaudeBasedCustom() {
        let custom = CustomAgentData(id: "claude-opus", baseAgentId: "claude-code")
        let template = AgentTemplate.fromCustom(custom)
        let config = template.makeSessionConfig(resumeId: "xyz")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "claude --resume xyz")
    }

    func testMakeSessionConfigInjectsResumeForPi() {
        // Pi takes a launch-time `--session <id>`; the extension captures the
        // session id and reports it via `ygbx-hook pi conversation <id>`.
        let config = AgentTemplate.pi.makeSessionConfig(resumeId: "abc-123")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "pi --session abc-123")
    }

    func testMakeSessionConfigNormalizesLegacyPiFilenameStem() {
        let legacy = "2026-07-14T19-24-02-459Z_019f6216-161b-737e-ba6b-0f974a7b7b8c"
        let config = AgentTemplate.pi.makeSessionConfig(resumeId: legacy)
        XCTAssertEqual(
            config.environment["YGBX_CLI_AGENT"],
            "pi --session 019f6216-161b-737e-ba6b-0f974a7b7b8c"
        )
    }

    func testMakeSessionConfigNormalizesLegacyPiFilenameStemForCustomAgent() {
        let custom = AgentTemplate.fromCustom(
            CustomAgentData(id: "pi-custom", command: "pi", baseAgentId: "pi")
        )
        let legacy = "2026-07-14T19-24-02-459Z_019f6216-161b-737e-ba6b-0f974a7b7b8c"
        let config = custom.makeSessionConfig(resumeId: legacy)
        XCTAssertEqual(
            config.environment["YGBX_CLI_AGENT"],
            "pi --session 019f6216-161b-737e-ba6b-0f974a7b7b8c"
        )
    }

    func testMakeSessionConfigPreservesPiCustomIdEndingInUUID() {
        let id = "team_019f6216-161b-737e-ba6b-0f974a7b7b8c"
        let config = AgentTemplate.pi.makeSessionConfig(resumeId: id)
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "pi --session \(id)")
    }

    func testMakeSessionConfigPreservesPiConversationIdCase() {
        let id = "019F6216-161B-737E-BA6B-0F974A7B7B8C"
        let config = AgentTemplate.pi.makeSessionConfig(resumeId: id)
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "pi --session \(id)")
    }

    func testMakeSessionConfigPreservesLegacyPiUUIDCaseWhenNormalizing() {
        let legacy = "2026-07-14T19-24-02-459Z_019F6216-161B-737E-BA6B-0F974A7B7B8C"
        let config = AgentTemplate.pi.makeSessionConfig(resumeId: legacy)
        XCTAssertEqual(
            config.environment["YGBX_CLI_AGENT"],
            "pi --session 019F6216-161B-737E-BA6B-0F974A7B7B8C"
        )
    }

    func testMakeSessionConfigDoesNotNormalizeClaudeConversationId() {
        let id = "2026-07-14T19-24-02-459Z_019f6216-161b-737e-ba6b-0f974a7b7b8c"
        let config = AgentTemplate.claudeCode.makeSessionConfig(resumeId: id)
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "claude --resume \(id)")
    }

    func testReportsToolCallsOnlyForToolFeedingAgents() {
        // Claude (hooks) + Pi and its fork Oh My Pi (extension
        // tool_execution_* events) feed ygbx per-tool-call activity; every
        // other builtin (incl. shells) does not.
        XCTAssertTrue(AgentTemplate.claudeCode.reportsToolCalls)
        XCTAssertTrue(AgentTemplate.pi.reportsToolCalls)
        XCTAssertTrue(AgentTemplate.ohMyPi.reportsToolCalls)
        // Reasonix feeds them through its Claude-shaped PreToolUse/PostToolUse
        // hooks rather than an extension.
        XCTAssertTrue(AgentTemplate.reasonix.reportsToolCalls)
        XCTAssertFalse(AgentTemplate.terminal.reportsToolCalls)
        XCTAssertFalse(AgentTemplate.codex.reportsToolCalls)
        XCTAssertFalse(AgentTemplate.gemini.reportsToolCalls)
        XCTAssertFalse(AgentTemplate.kimi.reportsToolCalls)
        XCTAssertFalse(AgentTemplate.copilot.reportsToolCalls)
        XCTAssertFalse(AgentTemplate.kiro.reportsToolCalls)
        XCTAssertFalse(AgentTemplate.droid.reportsToolCalls)
    }

    func testFromCustomInheritsReportsToolCallsFromBase() {
        // A custom built on Claude / Pi inherits the tool-call pill; one built
        // on a non-reporting base (or none) does not — mirrors resumeStrategy.
        XCTAssertTrue(AgentTemplate.fromCustom(CustomAgentData(id: "c1", baseAgentId: "claude-code")).reportsToolCalls)
        XCTAssertTrue(AgentTemplate.fromCustom(CustomAgentData(id: "c2", baseAgentId: "pi")).reportsToolCalls)
        XCTAssertFalse(AgentTemplate.fromCustom(CustomAgentData(id: "c3", baseAgentId: "codex")).reportsToolCalls)
        XCTAssertFalse(AgentTemplate.fromCustom(CustomAgentData(id: "c4", baseAgentId: "")).reportsToolCalls)
    }

    // MARK: - initialPrompt (Ask <agent> right-click path)

    func testMakeSessionConfigPositionalPromptForClaude() {
        let config = AgentTemplate.claudeCode.makeSessionConfig(initialPrompt: "fix this error")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "claude -- 'fix this error'")
    }

    func testMakeSessionConfigFlagPromptForCopilot() {
        let config = AgentTemplate.copilot.makeSessionConfig(initialPrompt: "fix this error")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "copilot -p 'fix this error'")
    }

    func testMakeSessionConfigFlagPromptForAmp() {
        let config = AgentTemplate.amp.makeSessionConfig(initialPrompt: "fix this error")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "amp -x 'fix this error'")
    }

    func testMakeSessionConfigFlagPromptForAntigravity() {
        let config = AgentTemplate.antigravity.makeSessionConfig(initialPrompt: "fix this error")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "agy -i 'fix this error'")
    }

    func testMakeSessionConfigFlagPromptForKimi() {
        let config = AgentTemplate.kimi.makeSessionConfig(initialPrompt: "fix this error")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "kimi -p 'fix this error'")
    }

    func testMakeSessionConfigFlagPromptForPi() {
        let config = AgentTemplate.pi.makeSessionConfig(initialPrompt: "fix this error")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "pi -p 'fix this error'")
    }

    func testMakeSessionConfigFlagPromptForReasonix() {
        // Reasonix's parser rejects positional arguments for interactive
        // sessions outright, so Ask has to go through `-p` (a single-shot,
        // like Kimi and Pi) rather than seeding a live REPL the way Droid
        // and Kiro do.
        let config = AgentTemplate.reasonix.makeSessionConfig(initialPrompt: "fix this error")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "reasonix -p 'fix this error'")
    }

    // MARK: - Monochrome icon theming

    func testMonochromeIconSetReferencesRealBuiltinAssets() {
        // A typo in `monochromeAssets` would silently skip theme-adaptive
        // tinting for that agent, so pin every entry to a real builtin iconAsset.
        let builtinAssets = Set(AgentTemplate.builtin.compactMap(\.iconAsset))
        for name in AgentIcon.monochromeAssets {
            XCTAssertTrue(builtinAssets.contains(name),
                          "monochrome asset \(name) matches no builtin iconAsset")
        }
    }

    func testBundledAgentIconsHaveTransparentCorners() throws {
        // Every agent mark is a shape on transparency — the chrome behind it
        // shows through, and a rounded tile without alpha renders as a light
        // square glued onto a dark sidebar. Nothing about a PNG forces this:
        // rendering an SVG through a thumbnailer (qlmanage) silently flattens
        // transparency onto white, which is exactly how the first cut of the
        // reasonix icon shipped a white box. Cheap to assert, invisible to
        // miss by eye on a light theme.
        // Read the checked-in source assets, not the runtime bundle:
        // `bundleResourceURL` resolves against `Bundle.main`, which under
        // xctest is the test runner, and the files in the repo are what a
        // future icon lands as anyway.
        let iconsDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // YgbxKitTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent("Sources/YgbxKit/Resources/Icons")

        // The DSH brand mark ships as a bundled PNG too but belongs to no
        // builtin template (it is derived in `fromCustom` from the command), so
        // it has to be added by hand — this loop is the only thing standing
        // between a re-rendered whale and another baked-in white box.
        var assets = Set(AgentTemplate.builtin.compactMap(\.iconAsset))
        assets.insert(AgentTemplate.dshBrandIconAsset)
        XCTAssertFalse(assets.isEmpty, "no builtin declares an icon — the loop below would vacuously pass")

        for asset in assets {
            let url = iconsDir.appendingPathComponent("\(asset).png")
            let data = try Data(contentsOf: url)
            let rep = try XCTUnwrap(NSBitmapImageRep(data: data), "\(asset).png is not decodable")
            let maxX = rep.pixelsWide - 1
            let maxY = rep.pixelsHigh - 1

            for (x, y) in [(0, 0), (maxX, 0), (0, maxY), (maxX, maxY)] {
                let alpha = try XCTUnwrap(rep.colorAt(x: x, y: y)).alphaComponent
                // Tolerate antialiasing residue (droid's corners sit at 2/255)
                // while still catching a fully-flattened background.
                XCTAssertLessThanOrEqual(
                    alpha, 8.0 / 255.0,
                    "\(asset).png corner (\(x),\(y)) is opaque — the icon has a baked-in background"
                )
            }
        }
    }

    func testReadmeAgentTableMatchesBuiltins() throws {
        // The READMEs list every shipped agent and which signals it supports.
        // That list drifted silently for two releases (it still said 13 agents
        // after 15 shipped) because nothing tied it to the code — and it is
        // the first thing a new user reads. Pin all three translations: the
        // command column against `builtin`, and the tool-pill column against
        // `reportsToolCalls`.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let agents = AgentTemplate.builtin.filter { !$0.isShell }
        let expectedCommands = Set(agents.compactMap(\.initialCommand))
        let expectedPill = Set(agents.filter(\.reportsToolCalls).compactMap(\.initialCommand))
        let historyIds = Set(AgentSessionScanner.supportedAgentIds)
        let expectedHistory = Set(agents.filter { historyIds.contains($0.id) }.compactMap(\.initialCommand))
        XCTAssertFalse(expectedCommands.isEmpty)
        XCTAssertFalse(expectedHistory.isEmpty)

        // `| Name | `cmd` | <dot> | <pill> | <history> |`.
        let row = try NSRegularExpression(
            pattern: #"^\|[^|]+\|\s*`([^`]+)`\s*\|\s*(.)\s*\|\s*(.)\s*\|\s*(.)\s*\|$"#,
            options: [.anchorsMatchLines]
        )

        for name in ["README.md", "README_CN.md", "README_JA.md"] {
            let text = try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
            let range = NSRange(text.startIndex..., in: text)

            var commands: Set<String> = []
            var pill: Set<String> = []
            var history: Set<String> = []
            for match in row.matches(in: text, range: range) {
                guard let cmdRange = Range(match.range(at: 1), in: text),
                      let pillRange = Range(match.range(at: 3), in: text),
                      let historyRange = Range(match.range(at: 4), in: text) else { continue }
                let command = String(text[cmdRange])
                commands.insert(command)
                if text[pillRange] == "✓" { pill.insert(command) }
                if text[historyRange] == "✓" { history.insert(command) }
            }

            XCTAssertEqual(commands, expectedCommands, "\(name): agent table is out of sync with AgentTemplate.builtin")
            XCTAssertEqual(pill, expectedPill, "\(name): tool-pill column disagrees with reportsToolCalls")
            XCTAssertEqual(history, expectedHistory, "\(name): session-history column disagrees with AgentSessionScanner.supportedAgentIds")
        }
    }

    func testMonochromeBrandsTintedAndColorBrandsRenderedAsIs() {
        // The white-mark brands get template-tinted so they survive a light
        // theme; the color brands keep their own pixels on every theme.
        for mono in ["opencode", "cursor", "githubcopilot", "grok", "kimi", "pi", "droid"] {
            XCTAssertTrue(AgentIcon.isMonochrome(mono), "\(mono) should be template-tinted")
        }
        for color in ["claudecode", "codex", "gemini", "amp", "antigravity", "kiro", "omp", "reasonix"] {
            XCTAssertFalse(AgentIcon.isMonochrome(color), "\(color) is a color brand, render as-is")
        }
    }

    func testMakeSessionConfigPositionalPromptForFlaglessAgents() {
        let pairs: [(AgentTemplate, String)] = [
            (.codex, "codex"),
            (.cursor, "cursor-agent"),
            (.gemini, "gemini"),
            (.opencode, "opencode"),
            (.grok, "grok"),
            (.kiro, "kiro-cli"),
            (.droid, "droid"),
            // omp's `-p` is the non-interactive single-shot, so Ask stays
            // positional and rides omp's POSIX `--` support.
            (.ohMyPi, "omp"),
        ]
        for (template, bin) in pairs {
            let config = template.makeSessionConfig(initialPrompt: "hello")
            XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "\(bin) -- 'hello'", "agent \(template.id)")
        }
    }

    func testMakeSessionConfigQuotesSingleQuotesInPrompt() {
        // POSIX wrap: `'` inside single quotes becomes `'\''`
        let config = AgentTemplate.claudeCode.makeSessionConfig(initialPrompt: "don't fix it")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "claude -- 'don'\\''t fix it'")
    }

    func testMakeSessionConfigCombinesPromptAndExtras() {
        let config = AgentTemplate.claudeCode.makeSessionConfig(extraOptions: "--model opus", initialPrompt: "review this")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "claude -- 'review this' --model opus")
    }

    func testInitialPromptSuppressesResume() {
        // Ask <agent> is a fresh question — don't graft onto a stale
        // conversation. Both supplied → prompt wins, resume dropped.
        let config = AgentTemplate.claudeCode.makeSessionConfig(resumeId: "old-convo", initialPrompt: "new question")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "claude -- 'new question'")
    }

    func testEmptyInitialPromptIgnored() {
        let blankConfig = AgentTemplate.claudeCode.makeSessionConfig(initialPrompt: "   ")
        XCTAssertEqual(blankConfig.environment["YGBX_CLI_AGENT"], "claude")
        let resumeConfig = AgentTemplate.claudeCode.makeSessionConfig(resumeId: "abc", initialPrompt: "")
        XCTAssertEqual(resumeConfig.environment["YGBX_CLI_AGENT"], "claude --resume abc")
    }

    func testFromCustomInheritsPromptLaunchFlagFromCopilotBase() {
        // Codex P2 (v0.10.9): a Copilot-based custom must inherit Copilot's
        // `-p` flag — otherwise right-click Ask sends the prompt as a
        // positional argv that Copilot ignores.
        let custom = CustomAgentData(id: "copilot-beta", baseAgentId: "copilot")
        let template = AgentTemplate.fromCustom(custom)
        let config = template.makeSessionConfig(initialPrompt: "hello")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "copilot -p 'hello'")
    }

    func testFromCustomInheritsPromptLaunchFlagFromAmpBase() {
        let custom = CustomAgentData(id: "amp-beta", baseAgentId: "amp")
        let template = AgentTemplate.fromCustom(custom)
        let config = template.makeSessionConfig(initialPrompt: "hello")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "amp -x 'hello'")
    }

    func testPositionalPromptWithDashPrefixRoutedThroughSeparator() {
        // Real-world bug: user right-clicks `ls -la` output, the first
        // line begins `-rw-r--r--@`. Without the `--` separator the
        // agent's argparse would reject it as an unknown flag. The
        // POSIX separator + POSIX-quoted prompt together neutralise it.
        let config = AgentTemplate.codex.makeSessionConfig(initialPrompt: "-rw-r--r--@  1 corey staff  44")
        XCTAssertEqual(config.environment["YGBX_CLI_AGENT"], "codex -- '-rw-r--r--@  1 corey staff  44'")
    }

    // MARK: - parseEnv (custom-agent environment block)

    func testParseEnvBasicPair() {
        XCTAssertEqual(
            AgentTemplate.parseEnv("ANTHROPIC_BASE_URL=https://api.example.com"),
            ["ANTHROPIC_BASE_URL": "https://api.example.com"]
        )
    }

    func testParseEnvMultipleLines() {
        XCTAssertEqual(
            AgentTemplate.parseEnv("ANTHROPIC_BASE_URL=https://api.example.com\nANTHROPIC_AUTH_TOKEN=sk-abc123"),
            ["ANTHROPIC_BASE_URL": "https://api.example.com", "ANTHROPIC_AUTH_TOKEN": "sk-abc123"]
        )
    }

    func testParseEnvSkipsBlankAndCommentLines() {
        XCTAssertEqual(
            AgentTemplate.parseEnv("# a comment\nFOO=bar\n\n   # indented comment\nBAZ=qux"),
            ["FOO": "bar", "BAZ": "qux"]
        )
    }

    func testParseEnvStripsExportPrefix() {
        XCTAssertEqual(AgentTemplate.parseEnv("export FOO=bar"), ["FOO": "bar"])
    }

    func testParseEnvStripsExportWithTab() {
        XCTAssertEqual(AgentTemplate.parseEnv("export\tFOO=bar"), ["FOO": "bar"])
    }

    func testParseEnvHandlesCRLFLineEndings() {
        // A block pasted from a Windows editor / web copy uses \r\n — the
        // parser must split it into separate pairs, not collapse the whole
        // block into the first key's value.
        XCTAssertEqual(
            AgentTemplate.parseEnv("FOO=bar\r\nBAZ=qux\rZIP=zap"),
            ["FOO": "bar", "BAZ": "qux", "ZIP": "zap"]
        )
    }

    func testParseEnvSplitsOnFirstEquals() {
        // A value containing `=` (URL query string) must survive intact.
        XCTAssertEqual(
            AgentTemplate.parseEnv("URL=https://x.com/path?a=1&b=2"),
            ["URL": "https://x.com/path?a=1&b=2"]
        )
    }

    func testParseEnvUnwrapsSurroundingQuotes() {
        XCTAssertEqual(AgentTemplate.parseEnv(#"FOO="hello world""#), ["FOO": "hello world"])
        XCTAssertEqual(AgentTemplate.parseEnv("FOO='single'"), ["FOO": "single"])
    }

    func testParseEnvTrimsWhitespace() {
        XCTAssertEqual(AgentTemplate.parseEnv("  FOO = bar  "), ["FOO": "bar"])
    }

    func testParseEnvDropsInvalidKeys() {
        // Leading digit, space in key, empty key, and a line with no `=`
        // are all dropped — only `GOOD` survives.
        XCTAssertEqual(
            AgentTemplate.parseEnv("1FOO=bad\nMY VAR=bad\n=bad\ngarbage line\nGOOD=ok"),
            ["GOOD": "ok"]
        )
    }

    func testParseEnvDropsYgbxPrefixedKeys() {
        // A custom agent must not shadow ygbx's own env — YGBX_CLI_SURFACE_ID
        // in particular routes hook pings to the right tab.
        XCTAssertEqual(AgentTemplate.parseEnv("YGBX_CLI_SURFACE_ID=evil\nFOO=ok"), ["FOO": "ok"])
    }

    func testParseEnvLaterLineWinsOnDuplicateKey() {
        XCTAssertEqual(AgentTemplate.parseEnv("FOO=first\nFOO=second"), ["FOO": "second"])
    }

    func testParseEnvEmptyBlockYieldsEmptyDict() {
        XCTAssertTrue(AgentTemplate.parseEnv("").isEmpty)
        XCTAssertTrue(AgentTemplate.parseEnv("\n\n   \n").isEmpty)
    }

    // MARK: - extraEnv snapshot

    func testFromCustomParsesEnvIntoExtraEnv() {
        let custom = CustomAgentData(
            id: "claude-mirror",
            baseAgentId: "claude-code",
            env: "ANTHROPIC_BASE_URL=https://mirror.example.com\nANTHROPIC_AUTH_TOKEN=sk-xyz"
        )
        let template = AgentTemplate.fromCustom(custom)
        XCTAssertEqual(template.extraEnv, [
            "ANTHROPIC_BASE_URL": "https://mirror.example.com",
            "ANTHROPIC_AUTH_TOKEN": "sk-xyz",
        ])
    }

    func testBuiltinTemplatesHaveEmptyExtraEnv() {
        for template in AgentTemplate.builtin {
            XCTAssertTrue(template.extraEnv.isEmpty, "builtin \(template.id) must not carry extraEnv")
        }
    }

    /// A custom agent's `command` can carry arguments while its wrapper's hook
    /// only reports the binary name. Without matching the first token, that
    /// agent can never be recognised from its own wrapper.
    func testHookSlugMatchesCommandWithArguments() {
        XCTAssertTrue(AgentTemplate.hookSlugMatches("dsh-tui --continue", slug: "dsh-tui"))
        XCTAssertTrue(AgentTemplate.hookSlugMatches("claude", slug: "claude"))
        XCTAssertTrue(AgentTemplate.hookSlugMatches("  spaced  --flag", slug: "spaced"))
        XCTAssertFalse(AgentTemplate.hookSlugMatches("claude --model opus", slug: "claude-code"))
        XCTAssertFalse(AgentTemplate.hookSlugMatches(nil, slug: "terminal"))
    }

    /// The mount-ledger repair keys off the command, because a custom agent's id
    /// is whatever the user called it. Every spelling that ends up running a DSH
    /// TUI must be recognised, and nothing else may be.
    func testLaunchesDshTuiRecognisesEveryEntryPoint() {
        XCTAssertTrue(AgentTemplate.commandLaunchesDshTui("dsh-tui --continue"))
        XCTAssertTrue(AgentTemplate.commandLaunchesDshTui("dst"))
        XCTAssertTrue(AgentTemplate.commandLaunchesDshTui("/Users/x/.local/bin/dst --resume abc"))
        XCTAssertTrue(AgentTemplate.commandLaunchesDshTui(
            "node /pkg/node_modules/@deepseek-harness-tui/dsh-tui/bin/dsh-tui.js"
        ))
        XCTAssertFalse(AgentTemplate.commandLaunchesDshTui("claude --continue"))
        XCTAssertFalse(AgentTemplate.commandLaunchesDshTui("dsh"))
        XCTAssertFalse(AgentTemplate.commandLaunchesDshTui("vim dsh-tui.log"))
        XCTAssertFalse(AgentTemplate.commandLaunchesDshTui(""))
    }

    // MARK: - DSH TUI resume

    /// dsh-tui has no builtin to inherit a resume strategy from, but
    /// `--resume <id>` is its exact-session form: a restored tab names its own
    /// conversation instead of asking the CLI for "the newest session here",
    /// which every tab of a launch resolves to identically.
    func testDshTabResumesByExactId() {
        let template = AgentTemplate.fromCustom(CustomAgentData(id: "dsh", command: "dsh-tui --continue"))
        XCTAssertTrue(template.supportsResume)
        XCTAssertEqual(
            template.makeSessionConfig(resumeId: "abc-123").environment["YGBX_CLI_AGENT"],
            "dsh-tui --resume abc-123",
            "the tab's own --continue must not survive next to an explicit id"
        )
    }

    /// The degrade path: a tab that may not claim any session must lose the
    /// command's own `--continue`, or the CLI resumes the newest one anyway and
    /// collides with the tab that owns it.
    func testDshTabCanBeForcedToStartFresh() {
        let template = AgentTemplate.fromCustom(CustomAgentData(id: "dsh", command: "dsh-tui --continue"))
        XCTAssertEqual(
            template.makeSessionConfig(dshFreshSession: true).environment["YGBX_CLI_AGENT"],
            "dsh-tui"
        )
    }

    /// An id still quoting-proofed on the way out, same as every other agent.
    func testDshResumeIdIsShellQuoted() {
        let template = AgentTemplate.fromCustom(CustomAgentData(id: "dsh", command: "dst"))
        XCTAssertEqual(
            template.makeSessionConfig(resumeId: "id; echo injected").environment["YGBX_CLI_AGENT"],
            "dst --resume 'id; echo injected'"
        )
    }

    /// The agent's saved options are appended AFTER the resume fragment, so a
    /// `--continue` living there would win the last-one-wins race and undo the
    /// whole point.
    func testDshResumeWinsOverAFlagInSavedOptions() {
        let template = AgentTemplate.fromCustom(CustomAgentData(id: "dsh", command: "dsh-tui"))
        XCTAssertEqual(
            template.makeSessionConfig(
                extraOptions: "--continue --model deepseek",
                resumeId: "abc-123"
            ).environment["YGBX_CLI_AGENT"],
            "dsh-tui --resume abc-123 --model deepseek"
        )
        XCTAssertEqual(
            template.makeSessionConfig(extraOptions: "--continue", dshFreshSession: true)
                .environment["YGBX_CLI_AGENT"],
            "dsh-tui"
        )
    }

    /// A plain terminal is not a DSH TUI, so nothing here may touch its shell.
    func testNonDshCommandsKeepTheirResumeFlags() {
        XCTAssertEqual(AgentTemplate.strippingDshResumeFlags("claude --continue"), "claude --continue")
        XCTAssertEqual(
            AgentTemplate.terminal.makeSessionConfig(dshFreshSession: true).environment["YGBX_CLI_AGENT"],
            nil
        )
    }

    /// dsh-tui replays resume flags in command-line order with the last one
    /// winning, so "start fresh" is only achievable by removing them.
    func testStrippingDshResumeFlags() {
        XCTAssertEqual(AgentTemplate.strippingDshResumeFlags("dsh-tui --continue"), "dsh-tui")
        XCTAssertEqual(AgentTemplate.strippingDshResumeFlags("dst -c"), "dst")
        XCTAssertEqual(AgentTemplate.strippingDshResumeFlags("dsh-tui --resume abc"), "dsh-tui")
        XCTAssertEqual(AgentTemplate.strippingDshResumeFlags("dsh-tui --resume=abc"), "dsh-tui")
        XCTAssertEqual(AgentTemplate.strippingDshResumeFlags("dsh-tui --continue --resume abc"), "dsh-tui")
        // A bare `--resume` only consumes an id-shaped token, exactly as the
        // launcher reads it.
        XCTAssertEqual(AgentTemplate.strippingDshResumeFlags("dsh-tui --resume --backend codex"), "dsh-tui --backend codex")
        // Everything else survives, quoting included.
        XCTAssertEqual(
            AgentTemplate.strippingDshResumeFlags(#"dsh-tui --continue --model "deep seek""#),
            #"dsh-tui --model "deep seek""#
        )
        XCTAssertEqual(AgentTemplate.strippingDshResumeFlags(""), "")
    }

    /// 分隔符不是词，却决定了整条命令行在做什么：只删 resume flag、把其它字符
    /// 原样留在原位。按词重新 join 会把 `&&` / `;` / `|` 一起吞掉，`cd web &&
    /// dsh-tui --continue` 就变成了另一条（能跑但意思全变）的命令。
    func testStrippingDshResumeFlagsKeepsShellSeparators() {
        XCTAssertEqual(
            AgentTemplate.strippingDshResumeFlags("cd web && dsh-tui --continue"),
            "cd web && dsh-tui"
        )
        XCTAssertEqual(
            AgentTemplate.strippingDshResumeFlags("dsh-tui --continue; echo done"),
            "dsh-tui; echo done"
        )
        XCTAssertEqual(
            AgentTemplate.strippingDshResumeFlags("dsh-tui --continue | tee log"),
            "dsh-tui | tee log"
        )
        // `--resume` 与它吃掉的 id 是两个相邻的删除区间，合起来只剩一份空白。
        XCTAssertEqual(
            AgentTemplate.strippingDshResumeFlags("dsh-tui --resume abc || true"),
            "dsh-tui || true"
        )
        // 同一个函数也用来清 opts（没有二进制名可认，所以不过 gate）。
        XCTAssertEqual(
            AgentTemplate.droppingResumeFlags("--continue && --model deepseek"),
            "&& --model deepseek"
        )
    }

    /// The tokenizer behind the strip has to keep quoted words whole — the
    /// launch line is eval'd, so splitting a quoted path would run something
    /// else.
    func testShellWordsKeepsQuotedWordsWhole() {
        let command = #"a "b c" 'd e' f\ g ; h"#
        let words = AgentTemplate.shellWords(in: command).map { String(command[$0]) }
        XCTAssertEqual(words, ["a", #""b c""#, "'d e'", #"f\ g"#, "h"])
    }

    // MARK: - DSH TUI brand identity

    /// dsh-tui is DeepSeek's own harness but has no builtin template to inherit
    /// a mark from, so `fromCustom` derives one from the command. Without this
    /// the row falls back to the generic `wand.and.stars` placeholder plus a
    /// neutral pip, which reads as "unrecognised agent" on every surface.
    func testCustomDshTuiGetsTheDeepSeekBrand() {
        let template = AgentTemplate.fromCustom(
            CustomAgentData(id: "dsh-tui", title: "DSH TUI", command: "dsh-tui --continue")
        )
        XCTAssertEqual(template.iconAsset, "deepseek")
        XCTAssertEqual(template.tintHex, "4D6BFE")
        XCTAssertEqual(template.symbol, "brain")
    }

    /// The alias and the package path are the same launch (`commandLaunchesDshTui`
    /// already answers all three), so the brand must not depend on which
    /// spelling the user typed.
    func testDshBrandRecognisesAliases() {
        for command in ["dst", "dsh-tui", "node /opt/x/@deepseek-harness-tui/bin/dsh-tui.js"] {
            XCTAssertEqual(
                AgentTemplate.fromCustom(CustomAgentData(id: "any", command: command)).iconAsset,
                "deepseek",
                command
            )
        }
    }

    /// A value the user set always wins — importing a logo in Settings has to
    /// keep working on a DSH tab, otherwise the derived mark becomes a lock-in.
    func testExplicitValuesBeatTheDshBrand() {
        let template = AgentTemplate.fromCustom(
            CustomAgentData(
                id: "dsh-tui",
                command: "dsh-tui --continue",
                iconAsset: "dsh-tui-deadbeef.png",
                symbol: "star",
                tintHex: "112233"
            )
        )
        XCTAssertEqual(template.iconAsset, "dsh-tui-deadbeef.png")
        XCTAssertEqual(template.tintHex, "112233")
        XCTAssertEqual(template.symbol, "star")
    }

    /// A chosen base supplies the mark before the brand derivation does: the
    /// user explicitly said which family this agent belongs to.
    func testBaseInheritanceBeatsTheDshBrand() {
        let template = AgentTemplate.fromCustom(
            CustomAgentData(id: "dsh", command: "dsh-tui", baseAgentId: "claude-code")
        )
        XCTAssertEqual(template.iconAsset, "claudecode")
        XCTAssertEqual(template.tintHex, "D97757")
    }

    /// Everything that isn't a DSH TUI keeps the old placeholder behaviour —
    /// the derivation must not leak onto arbitrary custom agents.
    func testNonDshCustomKeepsTheGenericPlaceholder() {
        let template = AgentTemplate.fromCustom(CustomAgentData(id: "mine", command: "my-agent --fast"))
        XCTAssertNil(template.iconAsset)
        XCTAssertNil(template.tintHex)
        XCTAssertEqual(template.symbol, "wand.and.stars")
    }

    /// The derived name is a bundled asset, not an imported file, so it must
    /// stay extension-less — otherwise `AgentIcon.nsImage` would append `.png`
    /// to a name that already carries one and miss the bundle.
    func testDshBrandAssetIsBundleShaped() {
        XCTAssertFalse(AgentTemplate.dshBrandIconAsset.contains("."))
        XCTAssertFalse(AgentIcon.isMonochrome(AgentTemplate.dshBrandIconAsset))
    }
}
