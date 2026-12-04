import type { ExtensionAPI } from '@oh-my-pi/pi-coding-agent'
import { cleanupRequest, guidance } from '../shared/desloppify.ts'

export default function desloppify(pi: ExtensionAPI): void {
  pi.on('before_agent_start', () => ({
    message: { customType: 'desloppify-guidance', content: guidance, display: false },
  }))

  pi.registerCommand('desloppify', {
    description: 'Simplify the current work without changing its behavior.',
    handler: async (args) => {
      const scope = args.trim()
      pi.sendUserMessage(scope ? `${cleanupRequest}\n\nRequested scope: ${scope}` : cleanupRequest)
    },
  })
}
