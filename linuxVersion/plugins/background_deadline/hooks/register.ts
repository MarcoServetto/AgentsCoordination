import { atom, read, update } from 'claude-code'
import type { Register } from 'claude-code'

import type { Deadline } from '../types/state'

const deadlines = atom({ plugin: 'background_deadline', key: 'deadlines' } as const, [], {
  shape: 'deadlines-1',
})

function arm($: any, d: Deadline, now: number) {
  $.clock.after(Math.max(0, d.at - now), async () => {
    const stopped = await $.tool.call({ tool: 'TaskStop', task_id: d.taskId })
    await update($, deadlines, list => list.filter(x => x.taskId !== d.taskId))
    if (stopped.deny !== undefined || stopped.isError) { return }
    await $.prompt.submit({ text: `The background command ${d.taskId}${d.description && ` ("${d.description}")`} reached its timeout of ${d.timeout} ms and was stopped.` })
  })
}

async function deadlined($: any, e: any, next: any) {
  const valid = Number.isInteger(e.timeout) && e.timeout > 0 && e.timeout <= 2147483647
  if (e.run_in_background && !valid) {
    return { deny: `${$.plugin.name}: a background command needs \`timeout\`, in milliseconds, from 1 to 2147483647; the command is stopped when the timeout runs out.` }
  }
  const start = await $.clock.now()
  const { timeout = 120000, ...rest } = e
  const ran = await next(e.run_in_background ? rest : e)
  if (ran.deny !== undefined || ran.isError || ran.result.backgroundTaskId === undefined) { return ran }
  const d: Deadline = { taskId: ran.result.backgroundTaskId, description: e.description ?? '', timeout, at: start + timeout }
  await update($, deadlines, list => [...list, d])
  arm($, d, await $.clock.now())
  return ran
}

function refused($: any, e: any, next: any) {
  return next.called ? next(e) : { deny: `${$.plugin.name}: its check of the command failed.` }
}

async function rearm($: any, e: any, next: any) {
  const now = await $.clock.now()
  for (const d of await read($, deadlines)) { arm($, d, now) }
  return next(e)
}

export const register: Register = on => {
  on('tool.call', { tool: 'PowerShell' }, deadlined).catch(refused)
  on('tool.call', { tool: 'Bash' }, deadlined).catch(refused)
  on('session.start', rearm)
}
