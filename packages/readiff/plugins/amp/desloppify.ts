import type { PluginAPI } from '@ampcode/plugin'
import { cleanupRequest, guidance } from '../shared/desloppify.ts'

const selfDocumentingRequest = 'Load the selfdocumenting skill and apply it to the current work.'

export const description = 'Loads readable-code and plain-English guidance on every turn and adds desloppify and selfdocumenting commands.'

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

  amp.registerCommand('selfdocumenting', {
    category: 'code', title: 'selfdocumenting', description: 'Replace prose with clear names and structure in the current work.',
  }, async (ctx) => {
    if (!ctx.thread) {
      await ctx.ui.notify('Start or open a thread before running selfdocumenting.')
      return
    }
    await ctx.thread.appendUserMessage({ type: 'user-message', content: selfDocumentingRequest })
  })
}
