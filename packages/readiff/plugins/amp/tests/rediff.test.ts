import assert from 'node:assert/strict'
import { execFile, fork } from 'node:child_process'
import { createHash } from 'node:crypto'
import { once } from 'node:events'
import { access, chmod, mkdtemp, readFile, readdir, realpath, rm, stat, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { after, before, test } from 'node:test'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { promisify } from 'node:util'

import plugin from '../readiff.ts'

type Command = (ctx: any) => Promise<void>

class ObservableMock<T> {
  readonly observers = new Set<(value: T) => void>()
  private value: T
  private readonly failure?: Error
  constructor(value: T, failure?: Error) { this.value = value; this.failure = failure }
  get current(): T { return this.value }
  async get(): Promise<T> { if (this.failure) throw this.failure; return this.value }
  subscribe(observer: ((value: T) => void) | { next?: (value: T) => void }) {
    const next = typeof observer === 'function' ? observer : (value: T) => observer.next?.(value)
    this.observers.add(next)
    return { unsubscribe: () => this.observers.delete(next) }
  }
  emit(value: T) { this.value = value; for (const observer of this.observers) observer(value) }
}

let home: string
const originalHome = process.env.HOME
const originalState = process.env.XDG_STATE_HOME
before(async () => {
  home = await mkdtemp(join(tmpdir(), 'rediff-plugin-'))
  process.env.HOME = home
  process.env.XDG_STATE_HOME = join(home, 'state')
})
after(async () => {
  if (originalHome === undefined) delete process.env.HOME
  else process.env.HOME = originalHome
  if (originalState === undefined) delete process.env.XDG_STATE_HOME
  else process.env.XDG_STATE_HOME = originalState
  await rm(home, { recursive: true, force: true })
})

function fakeAmp(root = process.cwd()) {
  const commands = new Map<string, Command>()
  const events = new Map<string, (event: any, ctx: any) => any>()
  const disposers: Array<() => Promise<void>> = []
  const messages = new Map<string, any[]>()
  const notifications: string[] = []
  const threads = new Map<string, any>()
  const amp: any = {
    activeThread: new ObservableMock<{ id: string } | null>(null),
    threads: { get: (id: string) => threads.get(id) },
    helpers: { filePathFromURI: fileURLToPath, filesModifiedByToolCall: () => null },
    logger: { log() {} },
    on(event: string, handler: (event: unknown, ctx: any) => any) { events.set(event, handler); return { unsubscribe() {} } },
    registerCommand(id: string, _options: unknown, handler: Command) { commands.set(id, handler); return { unsubscribe() {} } },
    onDispose(handler: () => Promise<void>) { disposers.push(handler); return { unsubscribe() {} } },
  }
  const context = (id: string, append?: (...args: any[]) => Promise<void>) => ({
    thread: threads.get(id) ?? threads.set(id, {
      id, title: new ObservableMock<string | null>(null), state: new ObservableMock('idle'),
      messages: async ({ offset = 0, limit = 10 } = {}) => {
        const history = (messages.get(id) ?? []).map(([message], index) => ({
          id: index, role: 'user', content: [{ type: 'text', text: message.content }],
        }))
        const end = Math.max(0, history.length - offset)
        return history.slice(Math.max(0, end - limit), end)
      },
      appendUserMessage: async (...args: any[]) => {
        if (args[1]?.steer) await append?.(...args)
        const history = messages.get(id) ?? messages.set(id, []).get(id)!
        history.push(args)
      },
    }).get(id),
    system: { workspaceRoot: pathToFileURL(root) },
    ui: { notify: async (value: string) => { notifications.push(value) } },
  })
  return { amp, commands, events, disposers, messages, notifications, threads, context }
}

async function connect(f: ReturnType<typeof fakeAmp>, id: string, append?: (...args: any[]) => Promise<void>) {
  await f.commands.get('readiff-connect')!(f.context(id, append))
  const command = f.messages.get(id)!.at(-1)![0].content
  const path = command.match(/^Connection: (.+)$/m)![1]
  return { path, descriptor: JSON.parse(await readFile(path, 'utf8')) }
}

async function post(descriptor: any, body: unknown, options: { token?: string; origin?: string; raw?: string } = {}) {
  return fetch(descriptor.url, {
    method: 'POST',
    headers: {
      authorization: `Bearer ${options.token ?? descriptor.token}`,
      ...(options.origin ? { origin: options.origin } : {}),
    },
    body: options.raw ?? JSON.stringify(body),
  })
}

async function eventStream(descriptor: any) {
  const response = await fetch(descriptor.url.replace('/feedback', '/events'), {
    headers: { authorization: `Bearer ${descriptor.token}` },
  })
  assert.equal(response.status, 200)
  assert.equal(response.headers.get('content-type'), 'application/x-ndjson')
  const reader = response.body!.getReader()
  const decoder = new TextDecoder()
  let buffered = ''
  return {
    async next() {
      while (true) {
        const newline = buffered.indexOf('\n')
        if (newline >= 0) {
          const value = buffered.slice(0, newline)
          buffered = buffered.slice(newline + 1)
          if (value) return JSON.parse(value)
          continue
        }
        const chunk = await reader.read()
        assert.equal(chunk.done, false, 'activity stream closed unexpectedly')
        buffered += decoder.decode(chunk.value, { stream: true })
      }
    },
    cancel: () => reader.cancel(),
  }
}

test('connect posts editor instructions to its thread, reuses connections, and cleans up', async () => {
  const f = fakeAmp(); await plugin(f.amp)
  assert.deepEqual([...f.commands.keys()], [
    'readiff-connect', 'readiff-disconnect', 'readiff-branch-split-propose', 'readiff-branch-split-push',
  ])
  await Promise.all([
    f.commands.get('readiff-connect')!(f.context('T-a')),
    f.commands.get('readiff-connect')!(f.context('T-a')),
  ])
  assert.equal(f.messages.get('T-a')!.length, 2, 'each explicit connect shows the command')
  assert.deepEqual(f.notifications, [], 'the launch command must not be a transient popup')
  const [announcement, options] = f.messages.get('T-a')![0]
  assert.equal(announcement.type, 'user-message')
  assert.match(announcement.content, /:harness connect amp/)
  assert.match(announcement.content, /not a request for the agent to run commands/)
  assert.match(announcement.content, /select thread T-a/)
  assert.equal(options, undefined, 'setup is not steering feedback')
  const a = await connect(f, 'T-a'); const b = await connect(f, 'T-b')
  assert.notEqual(a.path, b.path); assert.notEqual(a.descriptor.token, b.descriptor.token)
  assert.deepEqual(Object.keys(a.descriptor), ['version', 'url', 'token', 'root', 'thread', 'capabilities'])
  assert.deepEqual(a.descriptor.capabilities, ['activity'])
  assert.equal(a.descriptor.thread, 'T-a'); assert.equal((await stat(a.path)).mode & 0o777, 0o600)
  const again = await connect(f, 'T-a'); assert.equal(again.path, a.path)
  assert.equal(f.messages.get('T-a')!.at(-1)![0].content, announcement.content)
  assert.ok(!announcement.content.includes(a.descriptor.token), 'never publish the authentication token')
  assert.ok(!f.messages.get('T-b')![0][0].content.includes(a.path), 'commands stay in their own threads')
  assert.deepEqual(f.notifications, [], 'repeated connect also avoids the popup')
  await f.commands.get('readiff-disconnect')!(f.context('T-a'))
  await assert.rejects(access(a.path)); assert.equal((await fetch(a.descriptor.url).catch(() => null)), null)
  await Promise.all(f.disposers.map((dispose) => dispose()))
  await assert.rejects(access(b.path))
})

for (const name of ['branch-split-propose', 'branch-split-push']) {
  test(`${name} delivers scoped guidance with incremental sizes and requires an active thread`, async (t) => {
    const f = fakeAmp()
    await plugin(f.amp)
    t.after(() => Promise.all(f.disposers.map((dispose) => dispose())))
    const command = f.commands.get(`readiff-${name}`)!

    await command(f.context('T-stack'))
    assert.equal(f.messages.size, 1)
    const messages = f.messages.get('T-stack')!
    assert.equal(messages.length, 1)
    const [message] = messages[0]
    assert.equal(message.type, 'user-message')
    assert.match(message.content, /human reviewability/)
    assert.match(message.content, /Orthogonal changes may form independent branches based on the target branch or a shared prerequisite/)
    assert.match(message.content, /every branch.*common task-specific prefix/)
    assert.match(message.content, /Load the stacked-prs skill/)
    assert.match(message.content, /incremental diff sizes as \+added \/ -deleted lines for every branch/)
    assert.match(message.content, /Measure each slice against its own parent, including in-scope uncommitted and untracked content/)
    assert.match(message.content, /label estimates explicitly, and report binary changes separately/)
    assert.match(message.content, /sum of incremental additions and deletions, counting each branch once/)
    assert.doesNotMatch(message.content, /250/)

    if (name === 'branch-split-propose') {
      assert.match(message.content, /read-only planning request/)
      assert.match(message.content, /Leave files, staging, branches, worktrees, and remote state unchanged/)
      assert.match(message.content, /Do not create commits, register branches, push, or open PRs/)
      assert.match(message.content, /Finish with the proposal only and wait for an execution request/)
      assert.doesNotMatch(message.content, /This command authorizes creating local branches|submit with gh stack/)
    } else {
      assert.match(message.content, /Reuse a proposal already agreed in this thread/)
      assert.match(message.content, /checks, lint, and tests using only that PR and its ancestors/)
      assert.match(message.content, /recoverable snapshot of both content and staging/)
      assert.match(message.content, /active checkout on a stack tip with no duplicate in-scope changes/)
      assert.doesNotMatch(message.content, /Temporary worktrees may be used/)
      assert.match(message.content, /For a branched stack, select one tip and report which in-scope work is on the other tips/)
      assert.match(message.content, /Before switching, verify that every in-scope staged, unstaged, and untracked change is represented/)
      assert.match(message.content, /Local completion requires registered gh stack branches/)
      assert.match(message.content, /If publication approval is missing, finish local preparation and ask for approval/)
      assert.match(message.content, /Open PRs as ready for review unless the user explicitly requests draft PRs/)
      assert.match(message.content, /After publication, verify PR descriptions and draft status/)
      assert.match(message.content, /Report measured diff sizes for the completed branches/)
      assert.match(message.content, /Include the active branch, remaining staged, unstaged, and untracked changes and their ownership/)
    }

    await command({ ui: f.context('T-stack').ui })
    assert.deepEqual(f.notifications, [`Start or open a thread before running ${name}.`])
    assert.equal(messages.length, 1)
  })
}

test('stacked PR phrases request the bundled skill without an editor connection', async (t) => {
  const f = fakeAmp()
  await plugin(f.amp)
  t.after(() => Promise.all(f.disposers.map((dispose) => dispose())))
  const skill = await readFile(new URL('../skills/stacked-prs/SKILL.md', import.meta.url), 'utf8')
  assert.match(skill, /^name: stacked-prs$/m)

  const start = f.events.get('agent.start')!
  const context = { ...f.context('T-stack'), system: {} }
  for (const message of [
    'Propose a stacked PR.',
    'Create stacked PRs for this work.',
    'Finish the already-pushed STACKED PRS.',
    'Use "stacked\nPRs" here.',
  ]) {
    const result = await start({ message }, context)
    assert.equal(result.message.display, false, message)
    assert.match(result.message.content, /Load the stacked-prs skill/, message)
  }
  for (const message of [
    'Fix this typo.',
    'The branches are pushed. Finish publishing.',
    'Explain unstacked PRs.',
    'Describe stacked processes.',
  ]) {
    assert.equal(await start({ message }, context), undefined, message)
  }
  const otherThread = { ...f.context('T-other'), system: {} }
  assert.equal(await start({ message: 'Fix this typo.' }, otherThread), undefined)
  assert.equal(f.messages.size, 0)
})

test('last started thread survives shutdown and is isolated by canonical worktree', async (t) => {
  const root = await realpath(await mkdtemp(join(home, 'history-')))
  const other = await realpath(await mkdtemp(join(home, 'other-')))
  const f = fakeAmp(root), g = fakeAmp(other)
  await plugin(f.amp); await plugin(g.amp)
  t.after(() => Promise.all([...f.disposers, ...g.disposers].map((dispose) => dispose())))
  const history = (path: string) => join(process.env.XDG_STATE_HOME!, 'rediff/amp', createHash('sha256').update(path).digest('hex') + '.json')
  await f.events.get('session.start')!({}, f.context('T-first'))
  await f.events.get('session.start')!({}, f.context('T-second'))
  await g.events.get('session.start')!({}, g.context('T-other'))
  await f.events.get('agent.start')!({}, f.context('T-first'))
  assert.deepEqual(JSON.parse(await readFile(history(root), 'utf8')), { root, thread: 'T-second' }, 'another turn must not rewrite launch order')
  await f.events.get('session.start')!({}, f.context('T-first'))
  await Promise.all(f.disposers.map((dispose) => dispose()))
  assert.deepEqual(JSON.parse(await readFile(history(root), 'utf8')), { root, thread: 'T-first' })
  assert.deepEqual(JSON.parse(await readFile(history(other), 'utf8')), { root: other, thread: 'T-other' })
  assert.equal((await stat(history(root))).mode & 0o777, 0o600)
})

test('thread titles are optional metadata and a failed lookup still connects', async (t) => {
  const f = fakeAmp(); await plugin(f.amp)
  t.after(() => Promise.all(f.disposers.map((dispose) => dispose())))
  for (const title of ['Review installer', null, new Error('title unavailable')]) {
    const id = `T-${title instanceof Error ? 'failed' : title ? 'titled' : 'untitled'}`
    const ctx = f.context(id)
    ctx.thread.title.get = async () => {
      if (title instanceof Error) throw title
      return title
    }
    await f.events.get('session.start')!({}, ctx)
    const { descriptor } = await connect(f, id)
    assert.equal(descriptor.thread, id)
    assert.equal(descriptor.title, typeof title === 'string' ? title : undefined)
    assert.equal((await post(descriptor, { id: 'review', content: 'still works' })).status, 204)
  }
})

test('valid feedback steers unchanged and enforces endpoint, auth, origin, and input bounds', async () => {
  const f = fakeAmp(); await plugin(f.amp); const c = await connect(f, 'T-a')
  assert.equal((await post(c.descriptor, { id: 'one', content: 'fix this' })).status, 204)
  const [message, options] = f.messages.get('T-a')![1]
  assert.equal(options.steer, true)
  assert.equal(message.content, 'fix this')
  assert.equal((await post(c.descriptor, {}, { token: 'bad' })).status, 401)
  assert.equal((await post(c.descriptor, {}, { origin: 'https://example.com' })).status, 403)
  assert.equal((await fetch(c.descriptor.url.replace('/feedback', '/other'), { method: 'POST' })).status, 404)
  assert.equal((await post(c.descriptor, { id: '', content: 'x' })).status, 400)
  assert.equal((await post(c.descriptor, { id: 'x'.repeat(257), content: 'x' })).status, 400)
  assert.equal((await post(c.descriptor, { id: 'x', content: ' ' })).status, 400)
  assert.equal((await post(c.descriptor, {}, { raw: '{' })).status, 400)
  assert.equal((await post(c.descriptor, {}, { raw: 'x'.repeat(1024 * 1024 + 1) })).status, 413)
  await Promise.all(f.disposers.map((dispose) => dispose()))
})

test('activity streams full safe snapshots to multiple clients and clean up', async () => {
  const f = fakeAmp(); await plugin(f.amp); const c = await connect(f, 'T-live')
  const eventsURL = c.descriptor.url.replace('/feedback', '/events')
  assert.equal((await fetch(eventsURL)).status, 401)
  assert.equal((await fetch(eventsURL, {
    headers: { authorization: `Bearer ${c.descriptor.token}`, origin: 'https://example.com' },
  })).status, 403)

  const first = await eventStream(c.descriptor)
  const second = await eventStream(c.descriptor)
  const initial = await first.next()
  assert.deepEqual(initial, {
    version: 1, root: c.descriptor.root, thread: 'T-live', sequence: 0,
    state: 'idle', title: '', tool: null, files_revision: 0,
  })
  assert.deepEqual(await second.next(), initial)

  const thread = f.threads.get('T-live')
  thread.title.emit('Live review')
  assert.equal((await first.next()).title, 'Live review')
  assert.equal((await second.next()).title, 'Live review')
  thread.state.emit('awaiting-approval')
  assert.equal((await first.next()).state, 'awaiting-approval')
  assert.equal((await second.next()).state, 'awaiting-approval')

  const secret = 'do-not-stream-this-input-or-output'
  const ctx = f.context('T-live')
  assert.deepEqual(await f.events.get('tool.call')!({
    thread: { id: 'T-live' }, toolUseID: 'one', tool: 'shell_command', input: { secret },
  }, ctx), { action: 'allow' })
  const approvalTool = await first.next()
  await second.next()
  assert.equal(approvalTool.state, 'awaiting-approval')
  assert.equal(approvalTool.tool, 'shell_command')
  assert.ok(!JSON.stringify(approvalTool).includes(secret))
  thread.state.emit('running')
  await first.next(); await second.next()
  await f.events.get('tool.call')!({
    thread: { id: 'T-live' }, toolUseID: 'two', tool: 'read_file', input: { secret },
  }, ctx)
  await first.next(); await second.next()
  await f.events.get('tool.result')!({
    thread: { id: 'T-live' }, toolUseID: 'two', tool: 'read_file', status: 'done', output: secret,
  }, ctx)
  const stillRunning = await first.next()
  await second.next()
  assert.equal(stillRunning.state, 'running', 'another outstanding tool keeps the agent running')
  assert.equal(stillRunning.tool, 'shell_command')
  assert.ok(!JSON.stringify(stillRunning).includes(secret))
  await f.events.get('tool.result')!({
    thread: { id: 'T-live' }, toolUseID: 'one', tool: 'shell_command', status: 'done', output: secret,
  }, ctx)
  const noTool = await first.next(); await second.next()
  assert.equal(noTool.state, 'running', 'tool completion does not invent an idle state')
  assert.equal(noTool.tool, null)
  thread.state.emit('idle')
  assert.equal((await first.next()).state, 'idle')
  assert.equal((await second.next()).state, 'idle')

  await f.events.get('tool.call')!({
    thread: { id: 'T-live' }, toolUseID: 'cancelled', tool: 'shell_command', input: {},
  }, ctx)
  await first.next(); await second.next()
  thread.state.emit('error')
  const failed = await first.next(); await second.next()
  assert.equal(failed.state, 'error')
  assert.equal(failed.tool, null, 'a failed turn clears tools without terminal result events')
  thread.state.emit('idle')
  assert.equal((await first.next()).state, 'idle')
  assert.equal((await second.next()).tool, null)

  await first.cancel()
  await new Promise((resolve) => setTimeout(resolve, 0))
  assert.equal(thread.state.observers.size, 1, 'one shared thread subscription remains for all clients')
  await f.commands.get('readiff-disconnect')!(ctx)
  assert.equal(thread.state.observers.size, 0)
  assert.equal(thread.title.observers.size, 0)
  await second.cancel().catch(() => {})
})

test('activity refreshes missed states, forgets detached tools, and preserves newer events', { timeout: 5000 }, async (t) => {
  t.mock.timers.enable({ apis: ['setInterval'] })
  const f = fakeAmp(); await plugin(f.amp)
  t.after(() => Promise.all(f.disposers.map((dispose) => dispose())))
  const c = await connect(f, 'T-refresh')
  const stream = await eventStream(c.descriptor)
  t.after(() => stream.cancel())
  assert.equal((await stream.next()).state, 'idle')
  const thread = f.threads.get('T-refresh')
  // The invocation handle may outlive the connection that originally supplied it.
  const current = { ...thread, state: new ObservableMock('running') }
  f.threads.set('T-refresh', current)
  const get = t.mock.method(current.state, 'get', async () => 'running')
  t.mock.timers.tick(15_000)
  assert.equal((await stream.next()).state, 'running', 'recover a missed subscription event')

  await f.events.get('tool.call')!({
    thread: { id: 'T-refresh' }, toolUseID: 'detached', tool: 'shell_command', input: {},
  }, f.context('T-refresh'))
  assert.equal((await stream.next()).tool, 'shell_command')
  get.mock.mockImplementation(async () => { throw new Error('thread.state is only available for connected threads') })
  t.mock.timers.tick(15_000)
  const detached = await stream.next()
  assert.equal(detached.state, 'unknown', 'a detached thread must not keep its last observed state')
  assert.equal(detached.tool, null)
  assert.equal(detached.thread, 'T-refresh', 'feedback stays bound to the selected thread')

  get.mock.mockImplementation(async () => 'idle')
  t.mock.timers.tick(15_000)
  assert.equal((await stream.next()).state, 'idle', 'resume observation when the thread reconnects')
  let resolve!: (state: string) => void
  get.mock.mockImplementation(() => new Promise<string>((done) => { resolve = done }))
  t.mock.timers.tick(15_000)
  thread.state.emit('running')
  assert.equal((await stream.next()).state, 'running')
  resolve('idle')
  await new Promise((done) => setImmediate(done))
  const reconnected = await eventStream(c.descriptor)
  t.after(() => reconnected.cancel())
  assert.equal((await reconnected.next()).state, 'running', 'a late poll cannot overwrite a newer event')
})

test('completed file tools invalidate only their worktree and survive reconnects', async (t) => {
  const f = fakeAmp(); await plugin(f.amp)
  t.after(() => Promise.all(f.disposers.map((dispose) => dispose())))
  const c = await connect(f, 'T-files')
  const other = await connect(f, 'T-other-files')
  const stream = await eventStream(c.descriptor)
  t.after(() => stream.cancel())
  assert.equal((await stream.next()).files_revision, 0)
  let paths: URL[] | null = [pathToFileURL(join(c.descriptor.root, 'space %.lua'))]
  const observed: unknown[] = []
  f.amp.helpers.filesModifiedByToolCall = (event: unknown) => { observed.push(event); return paths }
  const call = { thread: { id: 'T-files' }, toolUseID: 'edit', tool: 'apply_patch', input: { patch: 'private source' } }
  await f.events.get('tool.call')!(call, f.context('T-files'))
  assert.equal((await stream.next()).files_revision, 0, 'do not refresh before the tool edits')
  assert.deepEqual(observed, [])
  for (const status of ['done', 'error', 'cancelled']) {
    const result = { ...call, status, output: 'private output' }
    await f.events.get('tool.result')!(result, f.context('T-files'))
    const snapshot = await stream.next()
    assert.equal(snapshot.files_revision, observed.length)
    assert.equal(observed.at(-1), result, 'use the official helper on the terminal result')
    assert.ok(!JSON.stringify(snapshot).includes('private'))
    assert.ok(!JSON.stringify(snapshot).includes('space %'))
  }
  for (paths of [null, [], [pathToFileURL(c.descriptor.root + '-other/file.lua')]]) {
    await f.events.get('tool.result')!(call, f.context('T-files'))
  }
  // A new subscriber receives the retained revision, not just transient path events.
  const reconnected = await eventStream(c.descriptor)
  assert.equal((await reconnected.next()).files_revision, 3)
  await reconnected.cancel()
  const isolated = await eventStream(other.descriptor)
  assert.equal((await isolated.next()).files_revision, 0)
  await isolated.cancel()
})

test('activity changes during initial reads take precedence over stale snapshots', async (t) => {
  const f = fakeAmp(); await plugin(f.amp)
  t.after(() => Promise.all(f.disposers.map((dispose) => dispose())))
  const ctx = f.context('T-starting')
  ctx.thread.state.get = async () => {
    ctx.thread.state.emit('running')
    return 'idle'
  }
  const c = await connect(f, 'T-starting')
  const stream = await eventStream(c.descriptor)
  assert.equal((await stream.next()).state, 'running')
  await stream.cancel()
})

test('deduplicates concurrent feedback, detects conflicts, and caches ambiguous failures', async () => {
  let calls = 0; let release!: () => void
  const gate = new Promise<void>((resolve) => { release = resolve })
  const append = async () => { calls++; await gate }
  const f = fakeAmp(); await plugin(f.amp); const c = await connect(f, 'T-a', append)
  const p1 = post(c.descriptor, { id: 'same', content: 'note' })
  const p2 = post(c.descriptor, { id: 'same', content: 'note' })
  await new Promise((resolve) => setTimeout(resolve, 20)); assert.equal(calls, 1); release()
  assert.deepEqual([(await p1).status, (await p2).status], [204, 204])
  assert.equal((await post(c.descriptor, { id: 'same', content: 'other' })).status, 409)
  let failures = 0
  const bad = fakeAmp(); await plugin(bad.amp); const d = await connect(bad, 'T-b', async () => { failures++; throw new Error('unknown outcome') })
  assert.equal((await post(d.descriptor, { id: 'failed', content: 'note' })).status, 500)
  assert.equal((await post(d.descriptor, { id: 'failed', content: 'note' })).status, 500)
  assert.equal(failures, 1)
  await Promise.all([...f.disposers, ...bad.disposers].map((dispose) => dispose()))
})

for (const fullHistory of [true, false]) {
  test(`delivery requires a new transcript message with full history ${fullHistory ? 'available' : 'unavailable'}`, async (t) => {
    const f = fakeAmp()
    await plugin(f.amp)
    t.after(() => Promise.all(f.disposers.map((dispose) => dispose())))
    const c = await connect(f, 'T-queued')
    const thread = f.threads.get('T-queued')
    const content = 'Check this annotation'
    const old = [{ type: 'user-message', content }]
    f.messages.get(thread.id)!.push(old, [{ type: 'user-message', content: 'Later message' }])

    const readHistory = thread.messages
    let archivedHistoryVisible = false
    thread.messages = async (options: any = {}) => {
      if (options.full && !fullHistory) {
        if (!archivedHistoryVisible) return []
        return [{ id: 'archived-feedback', role: 'user', content: [{ type: 'text', text: content }] }]
      }
      if (!options.full && fullHistory) return []
      return readHistory(options)
    }

    let queued: any[] | undefined
    let appends = 0
    thread.appendUserMessage = async (...args: any[]) => {
      appends++
      queued = args
    }
    const body = { id: 'queued', content }
    assert.equal((await post(c.descriptor, body)).status, 202, 'old identical feedback leaves delivery pending')
    assert.equal((await post(c.descriptor, body)).status, 202, 'queued feedback remains pending')
    archivedHistoryVisible = true
    assert.equal((await post(c.descriptor, body)).status, 202, 'newly visible archived feedback leaves delivery pending')
    assert.equal(appends, 1, 'receipt checks preserve one append')

    const read = thread.messages
    thread.messages = async () => { throw new Error('disconnected') }
    assert.equal((await post(c.descriptor, body)).status, 500, 'a failed transcript read must retain notes')
    thread.messages = read
    f.messages.get(thread.id)!.push(queued!)
    for (let i = 0; i < 25; i++) f.messages.get(thread.id)!.push([{ content: `Unrelated ${i}` }])
    assert.equal((await post(c.descriptor, body)).status, 204, 'retry finds delivery beyond the newest page')
    assert.equal(appends, 1, 'delayed delivery preserves one append')
    thread.messages = async () => { throw new Error('disconnected again') }
    assert.equal((await post(c.descriptor, body)).status, 204, 'confirmed delivery remains idempotent')
  })
}

test('delivery is confirmed from the current transcript when full history stops updating', async (t) => {
  const f = fakeAmp()
  await plugin(f.amp)
  t.after(() => Promise.all(f.disposers.map((dispose) => dispose())))
  const c = await connect(f, 'T-stale')
  const thread = f.threads.get('T-stale')
  f.messages.get(thread.id)!.push([{ type: 'user-message', content: 'Earlier request' }])

  const readCurrentTranscript = thread.messages
  const staleFullHistory = await readCurrentTranscript({ limit: 20 })
  thread.messages = async (options: any = {}) => options.full ? staleFullHistory : readCurrentTranscript(options)

  assert.equal((await post(c.descriptor, { id: 'stale', content: 'Check this annotation' })).status, 204)
})

test('session start registers silently, probes authenticate, and disconnect stays disabled', async (t) => {
  const f = fakeAmp(); await plugin(f.amp)
  t.after(() => Promise.all(f.disposers.map((dispose) => dispose())))
  const ctx = f.context('T-auto')
  await Promise.all([
    f.events.get('session.start')!({}, ctx),
    f.events.get('agent.start')!({}, ctx),
  ])
  const registry = join(home, '.cache/rediff/amp')
  const entries = await readdir(registry)
  assert.equal(entries.length, 1, 'concurrent events share one registration')
  const directory = join(registry, entries[0])
  const path = join(directory, 'connection.json')
  const descriptor = JSON.parse(await readFile(path, 'utf8'))
  assert.equal((await stat(registry)).mode & 0o777, 0o700)
  assert.equal((await stat(directory)).mode & 0o777, 0o700)
  assert.equal((await stat(path)).mode & 0o777, 0o600)
  assert.equal(descriptor.root, await realpath(process.cwd()))
  assert.equal(f.messages.size, 0, 'automatic registration never starts an agent turn')
  assert.deepEqual(f.notifications, [])

  assert.equal((await fetch(descriptor.url)).status, 401)
  const headers = { authorization: `Bearer ${descriptor.token}` }
  assert.equal((await fetch(descriptor.url, { headers: { ...headers, origin: 'https://example.com' } })).status, 403)
  const probe = await fetch(descriptor.url, { headers })
  assert.equal(probe.status, 200)
  assert.deepEqual(await probe.json(), { version: 1, root: descriptor.root, thread: 'T-auto' })
  assert.equal(f.messages.size, 0, 'probing never appends feedback')
  const explicit = await connect(f, 'T-auto')
  assert.equal(explicit.path, path, 'manual connect reuses the automatic connection')
  assert.equal((await post(descriptor, { id: 'review', content: 'automatic feedback' })).status, 204)
  assert.match(f.messages.get('T-auto')!.at(-1)![0].content, /automatic feedback/)

  await f.commands.get('readiff-disconnect')!(ctx)
  await f.events.get('agent.start')!({}, ctx)
  await f.events.get('session.start')!({}, ctx)
  assert.deepEqual(await readdir(registry), [], 'disconnect suppresses automatic reconnect until manual connect or reload')
  await connect(f, 'T-auto')
  assert.equal((await readdir(registry)).length, 1)
})

test('automatic registration skips missing workspaces and rejects a public registry', async (t) => {
  const f = fakeAmp(); await plugin(f.amp)
  t.after(() => Promise.all(f.disposers.map((dispose) => dispose())))
  const registry = join(home, '.cache/rediff/amp')
  const ctx = { ...f.context('T-none'), system: { workspaceRoot: null } }
  await f.events.get('session.start')!({}, ctx)
  assert.deepEqual(await readdir(registry), [])
  await chmod(registry, 0o755)
  try {
    await f.events.get('session.start')!({}, f.context('T-unsafe'))
    assert.deepEqual(await readdir(registry), [])
    await assert.rejects(connect(f, 'T-unsafe'), /private directory/)
  } finally {
    await chmod(registry, 0o700)
  }
})

test('discovers and sends across independent terminal hosts and worktrees', { timeout: 15000 }, async (t) => {
  const root = await realpath(process.cwd())
  const otherRoot = await realpath(await mkdtemp(join(home, 'other-worktree-')))
  const hosts = []
  for (const [id, directory, terminal] of [
    ['T-terminal-one', root, 'Apple_Terminal'],
    ['T-terminal-two', otherRoot, 'iTerm.app'],
  ]) {
    const child = fork(fileURLToPath(new URL('./terminal-host.ts', import.meta.url)), [directory, id], {
      cwd: directory,
      env: { ...process.env, HOME: home, TERM_PROGRAM: terminal, TMUX: `/different-${id}`, XDG_CACHE_HOME: join(home, id),
        REDIFF_TERMINAL_ID: createHash('sha256').update(id).digest('hex'),
      },
      stdio: ['ignore', 'ignore', 'inherit', 'ipc'],
    })
    t.after(async () => {
      if (child.exitCode !== null) return
      const exited = once(child, 'exit')
      child.send('dispose')
      await exited
    })
    const [ready] = await once(child, 'message')
    assert.equal(ready.ready, true)
    hosts.push(child)
  }
  const bridge = process.env.REDIFF_TEST_BRIDGE ?? fileURLToPath(new URL('../../../nix/amp_live.py', import.meta.url))
  const run = async (...args: string[]) => JSON.parse((await promisify(execFile)('python3', ['-B', bridge, ...args], {
    cwd: root, env: { ...process.env, HOME: home, TERM_PROGRAM: 'WezTerm', TMUX: '', XDG_CACHE_HOME: join(home, 'editor-cache') },
  })).stdout)
  const all = await run('discover', '--all')
  assert.deepEqual(all.map((entry: any) => entry.session).sort(), ['T-terminal-one', 'T-terminal-two'])
  for (const entry of all) assert.equal(entry.terminal, createHash('sha256').update(entry.session).digest('hex'))
  assert.deepEqual((await run('discover', root)).map((entry: any) => entry.session), ['T-terminal-one'])
  const target = all.find((entry: any) => entry.session === 'T-terminal-two')
  const payload = join(home, 'cross-terminal.json')
  await writeFile(payload, JSON.stringify({
    submission_id: 'cross-terminal', repository: root, message: 'Review your own checkout.',
    sender: { instance: 'editor-one', pid: process.pid, app: 'rediff', directory: root, repository: root },
    recipient: { provider: 'amp', id: target.session, repository: otherRoot },
  }))
  const received = once(hosts[1], 'message')
  assert.equal((await run('send', target.connection, target.session, payload)).status, 'accepted')
  const [{ message }] = await received
  const content = JSON.parse(message.content)
  assert.equal(content.sender.directory, root)
  assert.equal(content.recipient.repository, otherRoot)
  assert.equal(content.message, 'Review your own checkout.')
  const exited = once(hosts[1], 'exit')
  hosts[1].send('dispose')
  await exited
  assert.deepEqual((await run('discover', '--all')).map((entry: any) => entry.session), ['T-terminal-one'])
})

test('terminal identity follows UI focus, not lifecycle events or manual connections', async (t) => {
  const previous = process.env.REDIFF_TERMINAL_ID
  process.env.REDIFF_TERMINAL_ID = 'a'.repeat(64)
  const f = fakeAmp()
  // Reloading a plugin need not replay session.start for the foreground thread.
  f.amp.activeThread.emit({ id: 'T-first' })
  try { await plugin(f.amp) } finally {
    if (previous === undefined) delete process.env.REDIFF_TERMINAL_ID
    else process.env.REDIFF_TERMINAL_ID = previous
  }
  t.after(() => Promise.all(f.disposers.map(dispose => dispose())))
  const first = await connect(f, 'T-first')
  const second = await connect(f, 'T-second')
  const identity = async (c: typeof first) => (await fetch(c.descriptor.url, {
    headers: { authorization: `Bearer ${c.descriptor.token}` },
  })).json()
  assert.equal((await identity(first)).terminal, 'a'.repeat(64))
  assert.equal((await identity(second)).terminal, undefined)
  await f.events.get('session.start')!({}, f.context('T-second'))
  await f.events.get('agent.start')!({}, f.context('T-second'))
  assert.equal((await identity(first)).terminal, 'a'.repeat(64), 'background events cannot take terminal ownership')
  assert.equal((await identity(second)).terminal, undefined)
  f.amp.activeThread.emit({ id: 'T-second' })
  assert.equal((await identity(first)).terminal, undefined)
  assert.equal((await identity(second)).terminal, 'a'.repeat(64), 'focus changes need no lifecycle event')
  f.amp.activeThread.emit(null)
  assert.equal((await identity(first)).terminal, undefined)
  assert.equal((await identity(second)).terminal, undefined, 'leaving the thread clears terminal ownership')
})

test('editor bridge sends rules once before annotations or message, without prose wrappers', async (t) => {
  const f = fakeAmp(); await plugin(f.amp)
  t.after(() => Promise.all(f.disposers.map((dispose) => dispose())))
  const id = 'T-editor'
  await f.events.get('session.start')!({}, f.context(id))
  const root = await realpath(process.cwd())
  const bridge = process.env.REDIFF_TEST_BRIDGE ?? fileURLToPath(new URL('../../../nix/amp_live.py', import.meta.url))
  const run = async (...args: string[]) => JSON.parse((await promisify(execFile)('python3', ['-B', bridge, ...args])).stdout)
  const found = await run('discover', root)
  assert.equal(found.length, 1)
  assert.equal(found[0].session, id)
  assert.ok(found[0].connection.includes('/.cache/rediff/amp/'))
  assert.equal(f.messages.size, 0, 'discovery must not send')
  const payload = join(home, 'message.json')
  const instruction = 'Stage and commit the changes, push, and open a PR.'
  await writeFile(payload, JSON.stringify({ submission_id: 'message-one', repository: root, message: instruction }))
  const ack = await run('send', found[0].connection, id, payload)
  assert.equal(ack.status, 'accepted')
  assert.deepEqual(await run('send', found[0].connection, id, payload), ack)
  assert.equal(f.messages.get(id)!.length, 1, 'retry must not deliver twice')
  const [message, options] = f.messages.get(id)![0]
  assert.equal(options.steer, true)
  const general = JSON.parse(message.content)
  assert.deepEqual(Object.keys(general), ['rules', 'repository', 'message'])
  assert.equal(general.message, instruction)
  assert.match(general.rules[0], /in this feedback or earlier messages in this conversation; do not ask again/)
  assert.match(general.rules[0], /A request to commit includes staging the relevant changes unless the user limits it to already-staged changes/)
  assert.match(general.rules[0], /only when not already authorized/)
  assert.match(general.rules[0], /does not extend to unrelated changes, other repositories, force-pushes, or additional Git\/PR actions/)

  const review = join(home, 'review.json')
  await writeFile(review, JSON.stringify({
    submission_id: 'review-one', repository: root,
    comments: [
      { file: 'demo.lua', side: 'new', line: 42, line_end: 42, text: 'Check this boundary', snapshot_id: 's',
        selection: { kind: 'character', spans: [{ line: 42, start_byte: 3, end_byte: 12 }], text: ['cache[key]'] } },
      { file: 'demo.lua', side: 'new', line: 51, line_end: 53, text: instruction, snapshot_id: 's' },
    ],
    snapshots: { s: { group: 'unstaged', old: 'UNRELATED OLD CONTENT'.repeat(100000), new: 'UNRELATED NEW CONTENT'.repeat(100000) } },
    snapshot_status: { s: 'current' },
  }))
  await run('send', found[0].connection, id, review)
  const feedback = f.messages.get(id)!.at(-1)![0].content
  const batch = JSON.parse(feedback)
  assert.deepEqual(Object.keys(batch), ['rules', 'repository', 'snapshot_archive', 'annotations'])
  assert.equal((feedback.match(/"rules":/g) ?? []).length, 1)
  assert.equal(batch.rules[0], general.rules[0])
  assert.equal(batch.rules[1], general.rules[1])
  assert.equal(batch.rules[2], general.rules[2])
  assert.deepEqual(batch.annotations, [
    { file: `${root}/demo.lua`, side: 'new', line: 42, line_end: 42, snapshot_id: 's',
      comparison: 'unstaged', snapshot_status: 'current', text: 'Check this boundary',
      selection: { kind: 'character', spans: [{ line: 42, start_byte: 3, end_byte: 12 }] }, selected_text: 'cache[key]' },
    { file: `${root}/demo.lua`, side: 'new', line: 51, line_end: 53, snapshot_id: 's',
      comparison: 'unstaged', snapshot_status: 'current', text: instruction },
  ])
  assert.ok(!feedback.includes('UNRELATED'))
  assert.ok(feedback.length < 3072, 'Guidance and bounded annotations fit within 3 KiB')
})
