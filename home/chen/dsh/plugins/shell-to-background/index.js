/**
 * Host half of the "shell to background" plugin.
 *
 * DSH 0.3 registers every local bash/pwsh command as a job, and a
 * foreground tool call waits on that job. Its only hand-over path is the
 * timeout: when the wait expires, the shell tool returns the job id and the
 * command keeps running. This plugin adds the same hand-over on the user's
 * request: a browser button releases the shell tool's wait without touching
 * the job, so the tool returns its normal "moved to background" result.
 *
 * The release is done by interposing on the job registry's `wait` only for
 * waits issued inside a foreground shell tool execution (tracked with
 * AsyncLocalStorage across the `tools/execute` hook). Other waiters, notably
 * `job_output`, are untouched. The shell executor's `execute` promise is
 * observed only to know when the process has actually been published, because
 * the shell tool treats an early release during sandbox preparation as a
 * preparation timeout and kills the job.
 */
import { AsyncLocalStorage } from 'node:async_hooks'

const PROMOTABLE_PATH = '/shell-to-background/promotable'
const PROMOTE_PATH = '/shell-to-background/promote'
const MAX_BODY_BYTES = 4096
const START_WAIT_MS = 10_000
const SHELL_TOOLS = new Set(['bash', 'pwsh'])
const PROMOTED_MARKER = /\[still running after \d+ms; moved to background job ([^\]]+)\]/g

function sendJson(res, status, body) {
  res.statusCode = status
  res.setHeader('content-type', 'application/json; charset=utf-8')
  res.setHeader('cache-control', 'no-store')
  res.end(JSON.stringify(body))
}

function validId(value) {
  return typeof value === 'string' && value.length > 0 && value.length <= 256
}

function summarizeLabel(label) {
  if (typeof label !== 'string') return ''
  const singleLine = label.replace(/\s+/g, ' ').trim()
  return singleLine.length > 160 ? `${singleLine.slice(0, 159)}…` : singleLine
}

async function readJsonBody(req) {
  const essence = String(req.headers['content-type'] ?? '').split(';', 1)[0].trim().toLowerCase()
  if (essence !== 'application/json') {
    const error = new Error('content-type must be application/json')
    error.statusCode = 415
    throw error
  }
  const chunks = []
  let bytes = 0
  for await (const chunk of req) {
    const buffer = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk)
    bytes += buffer.length
    if (bytes > MAX_BODY_BYTES) {
      const error = new Error('request body too large')
      error.statusCode = 413
      throw error
    }
    chunks.push(buffer)
  }
  let parsed
  try {
    parsed = JSON.parse(Buffer.concat(chunks).toString('utf8'))
  } catch {
    const error = new Error('body must be JSON')
    error.statusCode = 400
    throw error
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    const error = new Error('body must be a JSON object')
    error.statusCode = 400
    throw error
  }
  return parsed
}

/**
 * @param ctx - Cordis root context of the profile plugin.
 */
export function apply(ctx) {
  /** Foreground shell tool executions and their process-publication state. */
  const foreground = new AsyncLocalStorage()
  /** jobId -> active wait entry that the user may release. */
  const waiters = new Map()
  /** callId -> jobId moved by the user, used to correct the tool result wording. */
  const userPromoted = new Map()

  /** Mark the process behind an observed shell tool call as published or failed. */
  const settleStart = (store, state) => {
    if (store.startState !== 'pending') return
    store.startState = state
    const notify = [...store.startWaiters]
    store.startWaiters.clear()
    for (const listener of notify) listener()
  }

  /** Wait until the observed shell process is published, the start fails, or the bound expires. */
  const waitForStart = (store, timeoutMs) => {
    if (store.startState !== 'pending') return Promise.resolve(store.startState)
    return new Promise((resolve) => {
      let timer
      const notify = () => {
        clearTimeout(timer)
        store.startWaiters.delete(notify)
        resolve(store.startState)
      }
      timer = setTimeout(() => {
        store.startWaiters.delete(notify)
        resolve('pending')
      }, timeoutMs)
      store.startWaiters.add(notify)
    })
  }

  // Mark foreground shell tool executions without changing their dispatch.
  ctx.on('tools/execute', (exec, next) => {
    if (!SHELL_TOOLS.has(exec.name) || exec.agent === undefined) return next()
    const args = exec.arguments
    if (args !== null && typeof args === 'object' && args.run_in_background === true) return next()
    const store = {
      callId: String(exec.callId),
      sessionId: String(exec.agent.id),
      startState: 'pending',
      startWaiters: new Set(),
    }
    return foreground.run(store, () => next())
  })

  // Observe when the shell executor publishes the prepared process.
  ctx.inject(['shell'], (shellCtx) => {
    const shell = shellCtx.shell
    const originalExecute = shell.execute
    const patchedExecute = function execute(...args) {
      const store = foreground.getStore()
      let pending
      try {
        pending = originalExecute.apply(this, args)
      } catch (error) {
        if (store !== undefined) settleStart(store, 'failed')
        throw error
      }
      if (store !== undefined) {
        Promise.resolve(pending).then(
          () => settleStart(store, 'started'),
          () => settleStart(store, 'failed'),
        )
      }
      return pending
    }
    shell.execute = patchedExecute
    shellCtx.effect(() => () => {
      if (shell.execute === patchedExecute) shell.execute = originalExecute
    }, 'shell-to-background: observe shell execution')
  })

  // Interpose on job waits made from inside foreground shell tool executions.
  ctx.inject(['jobs'], (jobsCtx) => {
    const jobs = jobsCtx.jobs
    const originalWait = jobs.wait
    const patchedWait = function wait(id, timeoutMs, caller, signal) {
      const store = foreground.getStore()
      const pending = originalWait.call(this, id, timeoutMs, caller, signal)
      if (store === undefined) return pending
      const key = String(id)
      return new Promise((resolve, reject) => {
        let active = true
        let label = ''
        try {
          label = jobs.get(id, caller).label
        } catch {
          label = ''
        }
        const entry = {
          key,
          id,
          caller,
          store,
          label: summarizeLabel(label),
          get active() { return active },
          /** Release this wait with a fresh running view, leaving the job untouched. */
          release() {
            if (!active) return false
            let view
            try {
              view = jobs.get(id, caller)
            } catch {
              return false
            }
            if (view.status !== 'running') return false
            active = false
            waiters.delete(key)
            resolve(view)
            return true
          },
        }
        waiters.set(key, entry)
        pending.then(
          (view) => {
            if (!active) return
            active = false
            waiters.delete(key)
            resolve(view)
          },
          (error) => {
            if (!active) return
            active = false
            waiters.delete(key)
            reject(error)
          },
        )
      })
    }
    jobs.wait = patchedWait
    jobsCtx.effect(() => () => {
      if (jobs.wait === patchedWait) jobs.wait = originalWait
      waiters.clear()
    }, 'shell-to-background: interpose foreground waits')
  })

  // A user move shares the timeout promotion's result value; drop its false duration wording.
  ctx.on('tools/post-execute', async (exec, result, next) => {
    const decision = await next()
    const key = String(exec.callId)
    const expectedJobId = userPromoted.get(key)
    userPromoted.delete(key)
    if (expectedJobId === undefined) return decision
    if (decision.kind !== 'accept' || Object.hasOwn(decision, 'value')) return decision
    const content = decision.content ?? result.content
    let changed = false
    const rewritten = content.map((block) => {
      if (block.type !== 'text') return block
      let touched = false
      const text = block.text.replace(PROMOTED_MARKER, (match, jobId) => {
        if (jobId !== expectedJobId) return match
        touched = true
        return `[still running; moved to background job ${jobId}]`
      })
      if (!touched) return block
      changed = true
      return { ...block, text }
    })
    if (!changed) return decision
    return { ...decision, content: rewritten }
  })

  const promotableHandler = (req, res) => {
    const url = new URL(String(req.url ?? ''), 'http://localhost')
    const jobId = url.searchParams.get('jobId')
    const sessionId = url.searchParams.get('sessionId')
    if (!validId(jobId) || !validId(sessionId)) {
      sendJson(res, 400, { error: 'missing jobId or sessionId' })
      return
    }
    const entry = waiters.get(jobId)
    const promotable = entry !== undefined
      && entry.active
      && String(entry.caller) === sessionId
      && entry.store.startState !== 'failed'
    sendJson(res, 200, {
      promotable,
      ...(promotable && entry.label !== '' ? { label: entry.label } : {}),
    })
  }

  const promoteHandler = async (req, res) => {
    let body
    try {
      body = await readJsonBody(req)
    } catch (error) {
      sendJson(res, error.statusCode ?? 400, { outcome: 'unavailable', error: error.message })
      return
    }
    const { jobId, sessionId } = body
    if (!validId(jobId) || !validId(sessionId)) {
      sendJson(res, 400, { outcome: 'unavailable', error: 'missing jobId or sessionId' })
      return
    }
    const entry = waiters.get(jobId)
    if (entry === undefined || !entry.active || String(entry.caller) !== sessionId) {
      sendJson(res, 200, { outcome: 'unavailable' })
      return
    }
    if (entry.store.startState === 'pending') {
      const state = await waitForStart(entry.store, START_WAIT_MS)
      if (state === 'pending') {
        sendJson(res, 200, { outcome: 'starting' })
        return
      }
    }
    // Let the shell tool's own continuation see the published process.
    await Promise.resolve()
    if (!entry.active) {
      sendJson(res, 200, { outcome: 'unavailable' })
      return
    }
    if (entry.store.startState !== 'started') {
      sendJson(res, 200, { outcome: 'unavailable' })
      return
    }
    const callId = entry.store.callId
    userPromoted.set(callId, entry.key)
    if (!entry.release()) {
      userPromoted.delete(callId)
      sendJson(res, 200, { outcome: 'unavailable' })
      return
    }
    sendJson(res, 200, { outcome: 'promoted', jobId: entry.key })
  }

  const registerRoute = (method, path, handler, label) => {
    ctx.inject(['webServer'], (webCtx) => {
      webCtx.effect(() => webCtx.webServer.register({
        kind: 'exact',
        auth: 'required',
        path,
        handler: async (req, res, peer) => {
          if (peer?.principal?.kind !== 'owner') {
            sendJson(res, 403, { error: 'owner access required' })
            return
          }
          if (req.method !== method) {
            res.setHeader('allow', method)
            sendJson(res, 405, { error: 'method-not-allowed' })
            return
          }
          try {
            await handler(req, res)
          } catch (error) {
            ctx.logger.warn(`shell-to-background: ${String(error)}`)
            if (!res.writableEnded) sendJson(res, 500, { outcome: 'unavailable', error: 'internal error' })
          }
        },
      }), label)
    })
  }
  registerRoute('GET', PROMOTABLE_PATH, promotableHandler, 'shell-to-background: promotable route')
  registerRoute('POST', PROMOTE_PATH, promoteHandler, 'shell-to-background: promote route')
}
