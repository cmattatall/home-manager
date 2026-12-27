import type { PluginAPI } from '@ampcode/plugin'
import { cleanupRequest, guidance } from '../shared/desloppify.ts'

const cleanupCommands = {
  desloppify: {
    description: 'Simplify code without changing its behavior.',
    request: cleanupRequest,
  },
  selfdocumenting: {
    description: 'Replace prose with clear names and structure.',
    request: 'Load the selfdocumenting skill and apply it.',
  },
}

export const description = 'Loads readable-code and plain-English guidance on every turn and adds desloppify and selfdocumenting commands.'

export default function (amp: PluginAPI): void {
  // Every turn keeps the preferences available after compaction or reconnecting.
  amp.on('agent.start', (event) => {
    const instructions = [typedCommandRequest(event.message), guidance].filter(Boolean)
    // Amp joins this text to the end of the prompt without a separator.
    const content = `\n\n${instructions.join('\n\n')}`
    return { message: { content, display: false } }
  })

  for (const [name, { description }] of Object.entries(cleanupCommands)) {
    amp.registerCommand(name, { category: 'code', title: name, description }, async (ctx) => {
      if (!ctx.thread) {
        await ctx.ui.notify(`Start or open a thread before running ${name}.`)
        return
      }
      await ctx.ui.insertPromptText(`/${name} `)
    })
  }
}

function typedCommandRequest(prompt: string): string | undefined {
  const typedCommand = prompt.trim().match(/^\/(desloppify|selfdocumenting)(?:\s+(?<input>.+))?$/s)
  if (!typedCommand) return undefined

  const { request } = cleanupCommands[typedCommand[1] as keyof typeof cleanupCommands]
  const input = typedCommand.groups?.input
  return input ? `${request}\n\nRequested scope and instructions: ${input}` : request
}
