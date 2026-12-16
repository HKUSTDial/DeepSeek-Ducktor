// A helper plugin for tests/dsh/check.mjs, loaded by a home-level cordis.patch.yml row next to
// deepseek-ducktor. At the first step of a headless run it sends one tool call through the host's
// own tool path (ctx.tools.execute, which runs tools/pre-execute and so the checkpoint) and writes
// the result and the tool names the agent was given to the file in DUCK_PROBE_OUT.
//   DUCK_PROBE_CALL  JSON { name, arguments } of the call to send
//   DUCK_PROBE_OUT   file for the JSON result
import { writeFileSync } from 'node:fs'

export const name = 'ducktor-checkpoint-probe'

export function apply(ctx) {
  const out = process.env.DUCK_PROBE_OUT
  const call = process.env.DUCK_PROBE_CALL
  if (!out || !call) return
  let done = false
  ctx.on('agent/pre-step', async (payload, next) => {
    const decision = await next()
    if (done) return decision
    done = true
    const report = {}
    try {
      const { agent } = payload
      const tools = ctx.get('tools')
      // dsh 0.3 lists them with getAll, 0.2.2 with definitions.
      report.tools = (typeof tools.getAll === 'function' ? tools.getAll(agent) : tools.definitions(agent)).map(t => t.name)
      const { name: tool, arguments: args } = JSON.parse(call)
      if (report.tools.includes(tool)) {
        report.result = await tools.execute({ calls: [{ id: 'duck-probe-1', name: tool, arguments: JSON.stringify(args) }], signal: AbortSignal.timeout(20000), agent })
      }
    } catch (error) {
      report.error = String(error?.stack ?? error)
    }
    writeFileSync(out, JSON.stringify(report))
    return decision
  })
}
