import assert from 'node:assert/strict'
import { test } from 'node:test'
import extension from '../desloppify.ts'

function loadExtension() {
  const events = new Map<string, (event: any, ctx: any) => any>()
  const commands = new Map<string, (args: string) => Promise<void>>()
  const messages: string[] = []
  extension({
    on: (event, handler) => events.set(event, handler),
    registerCommand: (name, command) => commands.set(name, command.handler),
    sendUserMessage: (content) => messages.push(content),
  } as any)
  return { events, commands, messages }
}

test('guidance reaches first, subsequent, and subagent requests', async () => {
  const { events, messages } = loadExtension()
  const start = events.get('before_agent_start')!
  for (const kind of ['main', 'main', 'sub']) {
    const result = await start({ prompt: 'Fix the parser' }, { agent: { kind } })
    assert.equal(result.message.display, false)
    assert.equal(result.message.customType, 'desloppify-guidance')
    assert.match(result.message.content, /Do not use semicolons to join English clauses/)
    assert.match(result.message.content, /Retain security protections/)
    assert.match(result.message.content, /Never automatically reply to PR review comments/)
    assert.match(result.message.content, /Use another worktree or clone only when the user explicitly instructs it/)
    assert.match(result.message.content, /reuse an existing worktree that is clean, idle, and unowned by another task/)
    assert.match(result.message.content, /such as `\$reponame-2` and `\$reponame-3`/)
    assert.match(result.message.content, /Provide a URL the user can open on their local machine/)
    assert.match(result.message.content, /Local, non-cloud previews need no authentication/)
    assert.match(result.message.content, /Ask before exposing private content publicly/)
    assert.match(result.message.content, /use the documented thing as a black box/)
    assert.match(result.message.content, /Migration, rollout, deployment, development, and feature plans NEVER belong in READMEs/)
    assert.match(result.message.content, /Omit CI workflow filenames and job names, claims that the component is tested in CI, specific unit or integration test names/)
  }
  assert.deepEqual(messages, [])
})

test('desloppify submits scoped cleanup with validation and publication boundaries', async () => {
  const { commands, messages } = loadExtension()
  const cleanup = commands.get('desloppify')!
  await cleanup('')
  await cleanup('  packages/parser  ')
  assert.equal(messages.length, 2)
  for (const message of messages) {
    assert.match(message, /preserving behavior and public contracts/)
    assert.match(message, /ask for the target/)
    assert.match(message, /run the relevant formatter, checks, and existing tests/)
    assert.match(message, /does not authorize committing, pushing, or deploying/)
  }
  assert.doesNotMatch(messages[0], /Requested scope:/)
  assert.ok(messages[1].endsWith('\n\nRequested scope: packages/parser'))
})
