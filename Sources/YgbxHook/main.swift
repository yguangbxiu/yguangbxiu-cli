import Darwin
import Foundation
import YgbxHookKit

// ygbx-hook: invoked by an agent's hook system (Claude Code's `--settings`
// hooks, Codex equivalents, …) and the shell precmd hook (`env` mode) to
// ping the running ygbx app over a unix socket. Payload building +
// stdin parsing live in `YgbxHookKit` so they're unit-testable; this
// file stays a thin dispatcher.
//
// Exit codes:
//   0 — IPC succeeded, OR caller is outside ygbx (no surface id) / args
//       malformed (programmer error). Both are "no retry needed."
//   1 — IPC failed (ygbx not listening, socket gone, write error). Shell
//       callers use this to keep their dedup cache un-advanced so the next
//       prompt re-attempts. Without this distinction, a single transient
//       failure (ygbx restarting, socket recreated) would freeze the env
//       cache permanently.
//
// Usage: ygbx-hook <agent> <event>
//   <agent> ∈ claude | codex | pi (or any AgentTemplate.id)
//   <event> ∈ running | attention | idle | done | ended
//           | PreToolUse | PostToolUse      (Claude tool events — stdin JSON)
//           | conversation <id>             (extension-reported resume id — Pi)
//           | tool <pre|post> <id> <name> <identifier> [ok|fail]
//                                            (extension-reported tool call — Pi)
// Usage: ygbx-hook env <VIRTUAL_ENV> <CONDA_DEFAULT_ENV> <NVM_BIN> <NVM_DIR> <NODE_VERSION> <https_proxy> <http_proxy> <all_proxy>
// Reads:  $YGBX_CLI_SURFACE_ID       UUID of the originating session
// Reads:  stdin                   Hook commands carrying --hook-stdin pipe a
//                                 JSON object. The helper extracts that
//                                 agent's exact session/conversation id and
//                                 mirrors it as `kind: conversationId`.

let surface = ProcessInfo.processInfo.environment["YGBX_CLI_SURFACE_ID"] ?? ""
guard !surface.isEmpty else { exit(0) }

let socketPath = YgbxHookKit.socketPath

// Do not read stdin here: it belongs to the shell editor and may already
// contain the user's next keystrokes. The reply travels over the socket.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "shell-command" {
    guard let surface = UUID(uuidString: surface),
          let pid = Int32(CommandLine.arguments[2]),
          let command = YgbxHookKit.fetchShellCommand(surface: surface, shellPID: pid) else { exit(1) }
    print(command)
    exit(0)
}

// Drain stdin once up-front so the tool parser and conversation-id mirror
// don't double-read a single-pass stream. The explicit marker is essential:
// bracket-wrapper pings inherit the agent invocation's stdin, which may be a
// user-supplied pipe. Reading merely because `isatty == 0` would consume that
// input before the real agent sees it.
let agentArg = CommandLine.arguments.count >= 2 ? CommandLine.arguments[1] : ""
let readsHookStdin = CommandLine.arguments.contains(YgbxHookKit.hookStdinMarker)
let stdinData: Data = (readsHookStdin && isatty(fileno(stdin)) == 0)
    ? ((try? FileHandle.standardInput.readToEnd()) ?? Data())
    : Data()

let payloadObject: [String: String]
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "env" {
    let envArgs = Array(CommandLine.arguments.dropFirst(2))
    payloadObject = YgbxHookKit.buildEnvPayload(surface: surface, args: envArgs)
} else if CommandLine.arguments.count >= 3 {
    let agent = CommandLine.arguments[1]
    let event = CommandLine.arguments[2]
    if event == "conversation" {
        // Extension-reported conversation id (Pi): the agent's extension hands
        // ygbx the session id directly as argv[3] — no stdin JSON to parse
        // (unlike Claude's hook mirror below). Reuses the same conversationId
        // payload, so WorkspaceStore persists it + prepends `--session <id>`
        // on next launch.
        let id = CommandLine.arguments.count >= 4 ? CommandLine.arguments[3] : ""
        guard !id.isEmpty else { exit(0) }
        let payload = YgbxHookKit.buildConversationIdPayload(surface: surface, conversationId: id)
        exit(YgbxHookKit.sendPayload(payload, to: socketPath) ? 0 : 1)
    }
    if event == "tool" {
        // Extension-reported tool call (Pi): the extension hands the already-
        // extracted fields as argv — no stdin JSON to parse (unlike Claude's
        // `parseToolEventPayload`). Funnels through the same
        // `buildToolEventPayload` so the `kind:"tool"` wire shape is identical
        // across agents. argv layout:
        //   ygbx-hook <agent> tool pre  <toolCallId> <toolName> <identifier>
        //   ygbx-hook <agent> tool post <toolCallId> <toolName> <identifier> <ok|fail>
        let args = CommandLine.arguments
        func at(_ i: Int) -> String { args.indices.contains(i) ? args[i] : "" }
        let phase = at(3)
        let toolName = at(5)
        guard phase == "pre" || phase == "post", !toolName.isEmpty else { exit(0) }
        // Any value other than "fail" (incl. missing) is treated as success —
        // the extension sends "ok"/"fail" off pi's `isError`.
        let success: Bool? = phase == "post" ? (at(7) != "fail") : nil
        let toolUseId = at(4)
        let payload = YgbxHookKit.buildToolEventPayload(
            surface: surface,
            agent: agent,
            toolName: toolName,
            identifier: at(6),
            event: phase,
            toolUseId: toolUseId.isEmpty ? nil : toolUseId,
            success: success
        )
        exit(YgbxHookKit.sendPayload(payload, to: socketPath) ? 0 : 1)
    }
    if event == "PreToolUse" || event == "PostToolUse" || event == "PostToolUseFailure" {
        // Tool event: stdin JSON is mandatory. Bail silently if it's
        // missing or malformed — pill UI just won't render this call.
        guard let tool = YgbxHookKit.parseToolEventPayload(
            from: stdinData,
            surface: surface,
            agent: agent
        ) else { exit(0) }
        payloadObject = tool
    } else {
        payloadObject = YgbxHookKit.buildLifecyclePayload(
            agent: agent,
            event: event,
            surface: surface,
            notification: CommandLine.arguments.count >= 4 ? CommandLine.arguments[3] : nil
        )
    }
} else {
    exit(0)
}

let eventSent = YgbxHookKit.sendPayload(payloadObject, to: socketPath)

// Bonus payload: hook stdin carries the exact session id for Claude, Gemini,
// Copilot, Cursor, Kimi, Kiro, Droid, and Antigravity. Mirror it through the
// same agent-neutral wire message that Pi/OpenCode/Amp use via argv.
if YgbxHookKit.shouldMirrorConversationId(
    agent: agentArg,
    payload: payloadObject,
    environment: ProcessInfo.processInfo.environment
),
   let conversationId = YgbxHookKit.parseConversationId(from: stdinData, agent: agentArg) {
    let payload = YgbxHookKit.buildConversationIdPayload(
        surface: surface,
        conversationId: conversationId
    )
    _ = YgbxHookKit.sendPayload(payload, to: socketPath)
}

// The opening user prompt becomes the task's title. Only UserPromptSubmit
// carries a top-level `prompt`; other hook events parse to nil, so this is
// one extra fire-and-forget line on the turn that already runs a hook.
if readsHookStdin,
   let prompt = YgbxHookKit.parseUserPrompt(from: stdinData, agent: agentArg) {
    let payload = YgbxHookKit.buildUserPromptPayload(surface: surface, prompt: prompt)
    _ = YgbxHookKit.sendPayload(payload, to: socketPath)
}

exit(eventSent ? 0 : 1)
