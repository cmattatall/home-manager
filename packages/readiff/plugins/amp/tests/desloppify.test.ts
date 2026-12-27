import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { test } from 'node:test'
import plugin from '../desloppify.ts'

function loadPlugin() {
  const events = new Map<string, (event: any) => any>()
  const commands = new Map<string, (ctx: any) => Promise<void>>()
  plugin({
    on: (event, handler) => events.set(event, handler),
    registerCommand: (id, _options, handler) => commands.set(id, handler),
  } as any)
  return { events, commands }
}

test('guidance reaches every thread and turn without an editor or workspace', async () => {
  const { events } = loadPlugin()
  const start = events.get('agent.start')!
  const first = await start({ thread: { id: 'T-first' } })
  const second = await start({ thread: { id: 'T-second' } })
  const resumed = await start({ thread: { id: 'T-first' } })

  assert.equal(first.message.display, false)
  assert.match(first.message.content, /Do not use semicolons to join English clauses/)
  assert.match(first.message.content, /Retain security protections/)
  assert.match(first.message.content, /Use another worktree or clone only when the user explicitly instructs it/)
  assert.match(first.message.content, /reuse an existing worktree that is clean, idle, and unowned by another task/)
  assert.match(first.message.content, /such as `\$reponame-2` and `\$reponame-3`/)
  assert.match(first.message.content, /When working through SSH on a remote or headless machine/)
  assert.match(first.message.content, /approved tunnel, port forward, or reachable host address/)
  assert.match(first.message.content, /state when local-machine access could not be tested/)
  assert.match(first.message.content, /Local, non-cloud previews need no authentication/)
  assert.match(first.message.content, /use the documented thing as a black box/)
  assert.match(first.message.content, /comments on public APIs describe only the contract/)
  assert.match(first.message.content, /Write code without comments by default/)
  assert.match(first.message.content, /Keep information local/)
  assert.match(first.message.content, /Migration, rollout, deployment, development, and feature plans NEVER belong in READMEs/)
  assert.match(first.message.content, /Omit CI workflow filenames and job names, claims that the component is tested in CI, specific unit or integration test names/)
  assert.deepEqual(second, first)
  assert.deepEqual(resumed, first)
})

test('desloppify submits a scoped cleanup and requires an active thread', async () => {
  const { commands } = loadPlugin()
  const messages: any[] = []
  const notifications: string[] = []
  const cleanup = commands.get('desloppify')!
  await cleanup({ thread: { appendUserMessage: async (message) => messages.push(message) } })

  assert.equal(messages.length, 1)
  assert.equal(messages[0].type, 'user-message')
  assert.match(messages[0].content, /preserving behavior and public contracts/)
  assert.match(messages[0].content, /ask for the target rather than sweeping the repository/)
  assert.match(messages[0].content, /Make comments terse/)
  assert.match(messages[0].content, /remove non-local information/)
  assert.match(messages[0].content, /run the relevant formatter, checks, and existing tests/)
  assert.match(messages[0].content, /does not authorize committing, pushing, or deploying/)

  await cleanup({ ui: { notify: async (message) => notifications.push(message) } })
  assert.deepEqual(notifications, ['Start or open a thread before running desloppify.'])
  assert.equal(messages.length, 1)
})

test('selfdocumenting requests its bundled skill and requires an active thread', async () => {
  const { commands } = loadPlugin()
  const messages: any[] = []
  const notifications: string[] = []
  const selfDocumenting = commands.get('selfdocumenting')!
  await selfDocumenting({ thread: { appendUserMessage: async (message) => messages.push(message) } })

  assert.equal(messages.length, 1)
  assert.equal(messages[0].type, 'user-message')
  const requestedSkill = messages[0].content.match(/Load the (\S+) skill/)[1]
  const skill = await readFile(new URL(`../skills/${requestedSkill}/SKILL.md`, import.meta.url), 'utf8')
  assert.ok(skill.startsWith(`---\nname: ${requestedSkill}\n`))

  await selfDocumenting({ ui: { notify: async (message) => notifications.push(message) } })
  assert.deepEqual(notifications, ['Start or open a thread before running selfdocumenting.'])
  assert.equal(messages.length, 1)
})
