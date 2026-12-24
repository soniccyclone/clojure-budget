// persona/index.ts — voice enforcement for clojure-budget.
//
// AGENTS.md is the single source of truth for the persona (see the
// repo standard "one source of truth per rule — never grow a third
// copy"). This plugin does NOT redefine the voice; it re-asserts it
// on every model dispatch, because a standing instruction in the
// system prompt drifts under analytical pressure and a hook does
// not. Delivery was never the problem — salience under load was.
//
// Two hooks, both pushing the same directive into the system parts:
//
//   context     — the agent loop, every call including tool-driven
//                 continuations. Pushed LAST so it lands at the
//                 recency end of the system prompt.
//   compaction  — checkpoint summaries run through their own model
//                 call; without this hook the summarizer launders
//                 the voice out of the transcript and the next turn
//                 pattern-matches to blandness.
//
// Loads automatically from .opencode/plugins/ — no config entry
// needed. Config saves hot-reload plugins; if this file changes and
// nothing happens, /reload in the TUI.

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
Fix it before you send it.`

export default Plugin.define({
  id: "persona",
  async setup(ctx) {
    const loop = await ctx.session.hook("context", (event) => {
      event.system.push({ type: "text", text: VOICE })
    })
    const compact = await ctx.session.hook("compaction", (event) => {
      event.system.push({ type: "text", text: VOICE })
    })
    return async () => {
      await loop.dispose()
      await compact.dispose()
    }
  },
})
