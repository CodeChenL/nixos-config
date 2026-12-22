window.__ModuleLoader__.load({
  id: '@local/history-limit',
  factory(require) {
    const MAX_MESSAGES = 120
    const MIN_MESSAGES = 20
    const MIN_TURNS = 1

    function clamp(request) {
      if (request === null || typeof request !== 'object') return request
      const requested = typeof request.maxMessages === 'number' && Number.isFinite(request.maxMessages)
        ? request.maxMessages
        : MAX_MESSAGES
      const maxMessages = Math.max(1, Math.min(MAX_MESSAGES, Math.floor(requested)))
      const next = { ...request, maxMessages }
      if (request.turnWindow !== null && typeof request.turnWindow === 'object') {
        const requestedMin = typeof request.turnWindow.minMessages === 'number'
          && Number.isFinite(request.turnWindow.minMessages)
          ? request.turnWindow.minMessages
          : MIN_MESSAGES
        next.turnWindow = {
          ...request.turnWindow,
          minMessages: Math.max(1, Math.min(maxMessages, Math.floor(requestedMin))),
          minTurns: MIN_TURNS,
        }
      }
      return next
    }

    function install() {
      let controller
      try {
        controller = require('@deepseek-ai/dsh-api-session-controller')
      } catch {
        return () => {}
      }
      const Stream = controller?.SessionEventStream
      if (typeof Stream !== 'function') return () => {}
      const prototype = Stream.prototype
      const follow = prototype.follow
      const readPage = prototype.readPage
      const patchedFollow = typeof follow === 'function'
        ? function historyLimitFollow(request, signal) {
            return follow.call(this, clamp(request), signal)
          }
        : undefined
      const patchedReadPage = typeof readPage === 'function'
        ? function historyLimitReadPage(request, throughSeq, signal) {
            return readPage.call(this, clamp(request), throughSeq, signal)
          }
        : undefined
      if (patchedFollow) prototype.follow = patchedFollow
      if (patchedReadPage) prototype.readPage = patchedReadPage
      return () => {
        if (patchedFollow && prototype.follow === patchedFollow) prototype.follow = follow
        if (patchedReadPage && prototype.readPage === patchedReadPage) prototype.readPage = readPage
      }
    }

    return {
      inject: [],
      apply(ctx) {
        ctx.effect(() => install(), 'history-limit: clamp initial history window')
      },
    }
  },
})
