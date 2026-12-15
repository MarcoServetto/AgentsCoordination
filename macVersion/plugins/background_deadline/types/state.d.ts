export type Deadline = { taskId: string; description: string; timeout: number; at: number }

declare module 'claude-code' {
  interface PluginState {
    'background_deadline': { deadlines: Shaped<Deadline[]> }
  }
}
