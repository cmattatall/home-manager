import type { PluginAPI } from '@ampcode/plugin'
import { cleanupRequest, guidance } from '../shared/desloppify.ts'

export const description = 'Loads readable-code and plain-English guidance on every turn and adds a desloppify command.'

export default function (amp: PluginAPI): void {
  // Every turn keeps the preferences available after compaction or reconnecting.
  amp.on('agent.start', () => ({
    message: { content: guidance, display: false },
  }))

  amp.registerCommand('desloppify', {
    category: 'code', title: 'desloppify', description: 'Simplify the current work without changing its behavior.',
  }, async (ctx) => {
    if (!ctx.thread) {
      await ctx.ui.notify('Start or open a thread before running desloppify.')
      return
    }
    await ctx.thread.appendUserMessage({ type: 'user-message', content: cleanupRequest })
  })
}
