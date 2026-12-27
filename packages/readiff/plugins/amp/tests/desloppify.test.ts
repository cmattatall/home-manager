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
  const first = await start({ message: 'Fix the parser', thread: { id: 'T-first' } })
  const second = await start({ message: 'Fix the parser', thread: { id: 'T-second' } })
  const resumed = await start({ message: 'Fix the parser', thread: { id: 'T-first' } })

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
  assert.match(first.message.content, /Make invalid states unrepresentable/)
  assert.match(first.message.content, /Parse input once, at the boundary/)
  assert.match(first.message.content, /Write code without comments by default/)
  assert.match(first.message.content, /Keep information local/)
  assert.match(first.message.content, /Migration, rollout, deployment, development, and feature plans NEVER belong in READMEs/)
  assert.match(first.message.content, /Omit CI workflow filenames and job names, claims that the component is tested in CI, specific unit or integration test names/)
  assert.deepEqual(second, first)
  assert.deepEqual(resumed, first)
})

async function hiddenInstructions(message: string): Promise<string> {
  const { events } = loadPlugin()
  const result = await events.get('agent.start')!({ message, thread: { id: 'T-first' } })
  return result.message.content
}

test('typing a cleanup command adds its request and input to the guidance', async () => {
  const guidance = await hiddenInstructions('Fix the parser')
  assert.ok(guidance.startsWith('\n\n'), 'hidden text stays separate from the prompt')

  const cleanup = await hiddenInstructions('/desloppify')
  assert.ok(cleanup.endsWith(guidance))
  assert.match(cleanup, /preserving behavior and public contracts/)
  assert.match(cleanup, /ask for the target rather than sweeping the repository/)
  assert.match(cleanup, /Identify and remove implicit state machines/)
  assert.match(cleanup, /Make comments terse/)
  assert.match(cleanup, /remove non-local information/)
  assert.match(cleanup, /run the relevant formatter, checks, and existing tests/)
  assert.match(cleanup, /does not authorize committing, pushing, or deploying/)
  assert.doesNotMatch(cleanup, /Requested scope and instructions/)

  const selfDocumenting = await hiddenInstructions('  /selfdocumenting carl/fix-parser\nskip the tests \n')
  assert.ok(selfDocumenting.endsWith(guidance))
  assert.match(selfDocumenting, /\nRequested scope and instructions: carl\/fix-parser\nskip the tests\n\n/)
  assert.doesNotMatch(selfDocumenting, /Desloppify the current work/)
  const requestedSkill = selfDocumenting.match(/Load the (\S+) skill/)![1]
  const skill = await readFile(new URL(`../skills/${requestedSkill}/SKILL.md`, import.meta.url), 'utf8')
  assert.ok(skill.startsWith(`---\nname: ${requestedSkill}\n`))
})

test('mentioning a command elsewhere or extending its name does not run it', async () => {
  const guidance = await hiddenInstructions('Fix the parser')
  for (const prompt of ['What does /desloppify do?', '/desloppify-all', '/selfdocumentingcode src', 'desloppify src']) {
    assert.equal(await hiddenInstructions(prompt), guidance, prompt)
  }
})

test('palette commands start a prompt for the user to finish and require a thread', async () => {
  const { commands } = loadPlugin()
  for (const name of ['desloppify', 'selfdocumenting']) {
    const inserted: string[] = []
    const notifications: string[] = []
    const ui = {
      insertPromptText: async (text: string) => inserted.push(text),
      notify: async (text: string) => notifications.push(text),
    }
    await commands.get(name)!({ thread: { id: 'T-first' }, ui })
    assert.deepEqual(inserted, [`/${name} `])
    assert.deepEqual(notifications, [])

    await commands.get(name)!({ ui })
    assert.deepEqual(inserted, [`/${name} `])
    assert.deepEqual(notifications, [`Start or open a thread before running ${name}.`])
  }
})
