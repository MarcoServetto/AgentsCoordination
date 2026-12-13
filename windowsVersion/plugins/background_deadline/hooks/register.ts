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
    await $.prompt.submit({ text: `The background command ${d.taskId} ("${d.description}") reached its timeout of ${d.timeout} ms and was stopped.` })
  })
}

async function deadlined($: any, e: any, next: any) {
  if (!e.run_in_background) { return next(e) }
  if (e.timeout === undefined) {
    return { deny: `${$.plugin.name}: a background command needs \`timeout\`, in milliseconds; the command is stopped when the timeout runs out.` }
  }
  const { timeout, ...rest } = e
  const ran = await next(rest)
  if (ran.deny !== undefined || ran.result.backgroundTaskId === undefined) { return ran }
  const now = await $.clock.now()
  const d: Deadline = { taskId: ran.result.backgroundTaskId, description: e.description ?? '', timeout, at: now + timeout }
  await update($, deadlines, list => [...list, d])
  arm($, d, now)
  return ran
}

function refused($: any, e: any, next: any) {
  return next.called ? next(e) : { deny: `${$.plugin.name}: its check of the background command failed.` }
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
