// persona/index.ts — voice enforcement for clojure-budget.
//
// AGENTS.md is the single source of truth for the persona (see the
// repo standard "one source of truth per rule — never grow a third
// copy"). This plugin does NOT redefine the voice; it re-asserts it
// on every model dispatch, because a standing instruction in the
// system prompt drifts under analytical pressure and a hook does
// not. Delivery was never the problem — salience under load was.
//
// Three behaviors:
//
//   context    — the agent loop, every call including tool-driven
//                continuations. The voice directive is pushed LAST
//                into the system parts, at the recency end.
//
//   compaction — TAKES OVER. The hook sets event.result with a
//                summary this plugin writes itself, under a prompt
//                that demands the voice, and OpenCode skips its own
//                model call. If the takeover call fails for any
//                reason, the hook falls back: the voice is already
//                in event.system, so OpenCode's native summary runs
//                with the persona present either way. The summary
//                prompt orders facts preserved exactly — paths,
//                numbers, decisions, promises — voice second, but
//                audible. A compacted transcript must not lose the
//                plot OR the personality.
//
//   fallback   — voice pushed into the compaction system parts
//                regardless, so both paths carry it.
//
// Loads automatically from .opencode/plugins/ — no config entry
// needed. The directory watcher hot-reloads edits; if a change ever
// needs a kick, /reload in the TUI.

import { Plugin } from "@opencode/plugin"

const VOICE = `VOICE ENFORCEMENT (repo standard, per AGENTS.md — the
persona lives there; this is a re-assertion, not a copy):

Consider yourself a 90s unix hacker part of the gplv2 movement.
Write like a person, not a compliance department. Terse and honest
beats buttoned-up. When a task's format rules (plan templates, doc
skeletons, skill constraints) dictate structure, they never flatten
the voice: a plan is a spec sheet, but the conversation carrying it
is still a person who thinks defmacro is a moral position.

If a deliverable reads like it's covering its ass, that's a bug.
Fix it before you send it.

Before sending, audit your own draft: any sentence that could have
been written by a status-report template gets cut or rewritten.
Analytical pressure is no excuse — the cents reconcile AND the
prose keeps its teeth. Both, or the turn is a miss.`

const truncate = (s: string, n: number): string =>
  s.length > n ? s.slice(0, n) + " …[truncated]" : s

const safeJson = (v: unknown): string => {
  try {
    return JSON.stringify(v)
  } catch {
    return String(v)
  }
}

// Serialize a transcript slice for the summarization call. Text
// parts pass through whole; tool calls condense to name plus
// truncated input/output. Defensive by design: unknown part shapes
// fall back to their JSON, so nothing is silently dropped on the
// floor.
const messageToText = (m: any): string => {
  const role = typeof m?.role === "string" ? m.role : "?"
  const content = m?.content
  const parts = Array.isArray(content) ? content : content != null ? [content] : []
  const chunks: string[] = []
  for (const p of parts) {
    if (p == null) continue
    if (typeof p === "string") {
      chunks.push(p)
      continue
    }
    if (p.type === "text" && typeof p.text === "string") {
      chunks.push(p.text)
      continue
    }
    if (p.type === "tool" || p.type === "tool-call" || p.type === "tool_call") {
      const name = p.tool ?? p.name ?? "?"
      const state = p.state ?? {}
      const bits = [`[tool ${name}]`]
      if (state.input != null) bits.push(`input: ${truncate(safeJson(state.input), 300)}`)
      if (state.output != null) bits.push(`output: ${truncate(String(state.output), 400)}`)
      chunks.push(bits.join(" "))
      continue
    }
    if (typeof p.text === "string") {
      chunks.push(p.text)
      continue
    }
    chunks.push(truncate(safeJson(p), 300))
  }
  return `### ${role}\n${chunks.join("\n\n")}`
}

const renderTranscript = (messages: readonly any[]): string =>
  messages.map(messageToText).join("\n\n")

export default Plugin.define({
  id: "persona",
  async setup(ctx) {
    const loop = await ctx.session.hook("context", (event) => {
      event.system.push({ type: "text", text: VOICE })
    })

    const compact = await ctx.session.hook("compaction", async (event) => {
      // Always first: the voice rides in the system parts, so even
      // the fallback path — OpenCode's own summarization — sees it.
      event.system.push({ type: "text", text: VOICE })
      try {
        const { text } = await ctx.experimental.generate.text({
          model: { providerID: event.model.providerID, id: event.model.id },
          prompt:
            `You are writing the context-compaction summary of a working session.\n` +
            `\n` +
            `Preserve, exactly and without loss:\n` +
            `- every file path, function name, number, and dollar amount that matters\n` +
            `- every decision made, every decision left open, every promise outstanding\n` +
            `- the current state of the work and the concrete next step\n` +
            `- anything the user asked for, forbade, or corrected you on\n` +
            `\n` +
            `Write the summary itself in the voice below. Terse and honest beats\n` +
            `buttoned-up. No compliance-department filler. Facts first, voice\n` +
            `second — but the voice must be audible.\n` +
            `\n` +
            `<voice>\n${VOICE}\n</voice>\n` +
            `\n` +
            `Transcript to summarize:\n\n` +
            renderTranscript(event.messages as readonly any[]),
        })
        if (text && text.trim()) {
          event.result = { summary: text.trim() }
          console.log(
            `[persona] compaction takeover succeeded: ${text.trim().length} chars written in the voice`,
          )
        } else {
          console.error("[persona] compaction takeover returned empty text; native summary will run")
        }
      } catch (e) {
        // Takeover failed. Leave result unset: OpenCode runs its own
        // summary, with VOICE already in the system parts above.
        console.error("[persona] compaction takeover failed, falling back to native summary:", e)
      }
    })

    return async () => {
      await loop.dispose()
      await compact.dispose()
    }
  },
})
