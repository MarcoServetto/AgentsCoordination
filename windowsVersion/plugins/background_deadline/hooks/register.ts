import { atom, read, update } from 'claude-code'
import type { Register } from 'claude-code'

import type { Deadline } from '../types/state'

const deadlines = atom({ plugin: 'background_deadline', key: 'deadlines' } as const, [], {
  shape: 'deadlines-1',
})

let check: any

async function stop($: any, d: Deadline) {
  const stopped = await $.tool.call({ tool: 'TaskStop', task_id: d.taskId })
  if (stopped.deny !== undefined || stopped.isError) { return }
  void $.prompt.submit({ text: `The background command ${d.taskId}${d.description && ` ("${d.description}")`} reached its timeout of ${d.timeout} ms and was stopped.` })
}

async function sweep($: any) {
  const now = await $.clock.now()
  if (!(await read($, deadlines)).some(d => d.at <= now)) { return }
  let due: Deadline[] = []
  await update($, deadlines, list => { due = list.filter(d => d.at <= now); return list.filter(d => d.at > now) })
  for (const d of due) { await stop($, d).catch(() => undefined) }
}

function sweeping($: any) {
  check?.cancel()
  check = $.clock.every(1000, () => sweep($))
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
  return ran
}

function refused($: any, e: any, next: any) {
  return next.called ? next(e) : { deny: `${$.plugin.name}: its check of the command failed.` }
}

function started($: any, e: any, next: any) {
  sweeping($)
  return next(e)
}

async function swapped($: any, e: any, next: any) {
  const kept = await read($, deadlines)
  const loaded = await next(e)
  await update($, deadlines, list => [...list, ...kept.filter(k => !list.some(d => d.taskId === k.taskId))])
  sweeping($)
  return loaded
}

export const register: Register = on => {
  on('tool.call', { tool: 'PowerShell' }, deadlined).catch(refused)
  on('tool.call', { tool: 'Bash' }, deadlined).catch(refused)
  on('session.start', started)
  on('session.load', swapped)
}
