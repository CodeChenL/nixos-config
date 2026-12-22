window.__ModuleLoader__.load({
  id: '@local/shell-to-background',
  factory(require) {
    const React = require('react')
    const h = React.createElement
    const NS = 'shell-to-background'
    const PROMOTABLE_ROUTE = 'shell-to-background/promotable'
    const PROMOTE_ROUTE = 'shell-to-background/promote'
    const NOTICE_VISIBLE_MS = 4000
    const CHECK_RETRY_MS = 600
    const MAX_CHECK_ATTEMPTS = 2

    const zh = {
      'move.button': '转后台',
      'move.aria': '把运行中的命令转到后台',
      'move.ariaWithCommand': '把运行中的命令转到后台：{command}',
      'move.pending': '转入中…',
      'move.pendingAria': '正在把运行中的命令转到后台',
      'move.starting': '仍在启动，尚未转入，请重试',
      'move.unavailable': '已不在前台',
      'move.failed': '无法转到后台',
      'move.checkFailed': '检查失败',
      'move.retry': '重试检查',
      'move.done': '已转到后台',
    }
    const en = {
      'move.button': 'To background',
      'move.aria': 'Move the running command to the background',
      'move.ariaWithCommand': 'Move the running command to the background: {command}',
      'move.pending': 'Moving…',
      'move.pendingAria': 'Moving the running command to the background',
      'move.starting': 'Still starting; not moved. Try again.',
      'move.unavailable': 'No longer in the foreground',
      'move.failed': 'Could not move to background',
      'move.checkFailed': 'Could not check',
      'move.retry': 'Retry check',
      'move.done': 'Moved to background',
    }

    const buttonStyle = {
      width: 'auto',
      margin: 0,
      padding: '0 4px',
      gap: 4,
      fontSize: 11,
      lineHeight: '16px',
      whiteSpace: 'nowrap',
    }
    const doneStyle = {
      display: 'inline-flex',
      alignItems: 'center',
      gap: 4,
      fontSize: 11,
      lineHeight: '16px',
      color: 'var(--dsw-alias-label-secondary)',
      whiteSpace: 'nowrap',
      borderRadius: 'var(--dsw-radius-xs)',
    }
    const noticeStyle = (tone) => ({
      color: tone === 'error' ? 'var(--dsw-alias-state-error-primary)' : 'var(--dsw-alias-label-secondary)',
      whiteSpace: 'nowrap',
    })

    function MoveIcon() {
      return h('svg', {
        width: 14, height: 14, viewBox: '0 0 16 16', fill: 'none', 'aria-hidden': true,
      },
      h('path', {
        d: 'M8 2.25v7.5', stroke: 'currentColor', strokeWidth: 1.5, strokeLinecap: 'round',
      }),
      h('path', {
        d: 'm4.75 6.75 3.25 3.25 3.25-3.25',
        stroke: 'currentColor', strokeWidth: 1.5, strokeLinecap: 'round', strokeLinejoin: 'round',
      }),
      h('path', {
        d: 'M3 13.25h10', stroke: 'currentColor', strokeWidth: 1.5, strokeLinecap: 'round',
      }))
    }

    function SpinnerIcon() {
      return h('svg', {
        width: 14, height: 14, viewBox: '0 0 16 16', fill: 'none', 'aria-hidden': true,
      },
      h('circle', {
        cx: 8, cy: 8, r: 5.25, stroke: 'currentColor', strokeOpacity: 0.25, strokeWidth: 1.5,
      }),
      h('path', {
        d: 'M8 2.75a5.25 5.25 0 0 1 5.25 5.25',
        stroke: 'currentColor', strokeWidth: 1.5, strokeLinecap: 'round',
      }, h('animateTransform', {
        attributeName: 'transform', type: 'rotate', from: '0 8 8', to: '360 8 8',
        dur: '0.9s', repeatCount: 'indefinite',
      })))
    }

    function CheckIcon() {
      return h('svg', {
        width: 14, height: 14, viewBox: '0 0 16 16', fill: 'none', 'aria-hidden': true,
        style: { color: 'var(--dsw-alias-state-success-primary)' },
      },
      h('path', {
        d: 'm3.25 8.5 3.25 3.25 6.25-7.25',
        stroke: 'currentColor', strokeWidth: 1.6, strokeLinecap: 'round', strokeLinejoin: 'round',
      }))
    }

    function RetryIcon() {
      return h('svg', {
        width: 14, height: 14, viewBox: '0 0 16 16', fill: 'none', 'aria-hidden': true,
      },
      h('path', {
        d: 'M13 8a5 5 0 1 1-1.6-3.7',
        stroke: 'currentColor', strokeWidth: 1.5, strokeLinecap: 'round',
      }),
      h('path', {
        d: 'M13.25 2.75v3h-3',
        stroke: 'currentColor', strokeWidth: 1.5, strokeLinecap: 'round', strokeLinejoin: 'round',
      }))
    }

    function MoveToBackgroundAction(props) {
      const { itemId, status, sessionId, t } = props
      const [availability, setAvailability] = React.useState('checking')
      const [label, setLabel] = React.useState('')
      const [busy, setBusy] = React.useState(false)
      const [promoted, setPromoted] = React.useState(false)
      const [notice, setNotice] = React.useState(null)
      const [checkNonce, setCheckNonce] = React.useState(0)
      const timer = React.useRef(null)
      const statusRef = React.useRef(null)

      React.useEffect(() => () => {
        if (timer.current !== null) clearTimeout(timer.current)
      }, [])

      const showNotice = React.useCallback((key, tone) => {
        setNotice({ key, tone })
        if (timer.current !== null) clearTimeout(timer.current)
        timer.current = setTimeout(() => {
          timer.current = null
          setNotice(null)
        }, NOTICE_VISIBLE_MS)
      }, [])

      React.useEffect(() => {
        if (status !== 'running') {
          setAvailability('no')
          return undefined
        }
        let cancelled = false
        let retryTimer
        let attempt = 0
        const controller = new AbortController()
        const params = new URLSearchParams({
          jobId: String(itemId),
          sessionId: String(sessionId),
        })
        setAvailability('checking')
        setLabel('')
        const check = async () => {
          try {
            const response = await fetch(`${PROMOTABLE_ROUTE}?${params.toString()}`, {
              signal: controller.signal,
              credentials: 'same-origin',
              cache: 'no-store',
            })
            if (cancelled) return
            if (response.status === 400 || response.status === 403) {
              setAvailability('no')
              return
            }
            if (!response.ok) throw new Error(`HTTP ${String(response.status)}`)
            const data = await response.json()
            if (cancelled) return
            if (data?.promotable === true) {
              setLabel(typeof data.label === 'string' ? data.label : '')
              setAvailability('yes')
            } else {
              setAvailability('no')
            }
          } catch {
            if (cancelled || controller.signal.aborted) return
            attempt += 1
            if (attempt < MAX_CHECK_ATTEMPTS) {
              retryTimer = setTimeout(() => {
                if (!cancelled) void check()
              }, CHECK_RETRY_MS)
            } else {
              setAvailability('error')
              showNotice('move.checkFailed', 'error')
            }
          }
        }
        void check()
        return () => {
          cancelled = true
          clearTimeout(retryTimer)
          controller.abort()
        }
      }, [checkNonce, itemId, sessionId, showNotice, status])

      React.useEffect(() => {
        if (promoted) statusRef.current?.focus({ preventScroll: true })
      }, [promoted])

      React.useEffect(() => {
        setPromoted(false)
        setBusy(false)
        setNotice(null)
      }, [itemId])

      const retry = React.useCallback(() => {
        setNotice(null)
        setCheckNonce((value) => value + 1)
      }, [])

      const move = React.useCallback(async () => {
        if (busy || promoted || availability !== 'yes') return
        setBusy(true)
        setNotice(null)
        try {
          const response = await fetch(PROMOTE_ROUTE, {
            method: 'POST',
            credentials: 'same-origin',
            headers: { 'content-type': 'application/json' },
            body: JSON.stringify({
              jobId: String(itemId),
              sessionId: String(sessionId),
            }),
          })
          let data = null
          try {
            data = await response.json()
          } catch {
            data = null
          }
          if (response.ok && data?.outcome === 'promoted') {
            setPromoted(true)
            return
          }
          if (!response.ok) {
            showNotice('move.failed', 'error')
            return
          }
          if (data?.outcome === 'starting') {
            showNotice('move.starting', 'status')
          } else if (data?.outcome === 'unavailable') {
            setAvailability('no')
            showNotice('move.unavailable', 'status')
          } else {
            showNotice('move.failed', 'error')
          }
        } catch {
          showNotice('move.failed', 'error')
        } finally {
          setBusy(false)
        }
      }, [availability, busy, itemId, promoted, sessionId, showNotice])

      if (status !== 'running') return null
      if (promoted) {
        return h('span', {
          ref: statusRef,
          role: 'status',
          tabIndex: -1,
          title: t('move.done'),
          style: doneStyle,
        }, h(CheckIcon), h('span', null, t('move.done')))
      }

      const command = label.trim()
      const aria = command ? t('move.ariaWithCommand', { command }) : t('move.aria')
      const children = []
      if (notice !== null) {
        children.push(h('span', {
          role: notice.tone === 'error' ? 'alert' : 'status',
          style: noticeStyle(notice.tone),
        }, t(notice.key)))
      }
      if (availability === 'error') {
        children.push(h('button', {
          type: 'button',
          title: t('move.retry'),
          'aria-label': t('move.retry'),
          onClick: retry,
          style: buttonStyle,
        }, h(RetryIcon), h('span', null, t('move.retry'))))
      } else if (availability === 'yes') {
        const buttonLabel = busy ? t('move.pending') : t('move.button')
        const buttonAria = busy ? t('move.pendingAria') : aria
        children.push(h('button', {
          type: 'button',
          title: buttonAria,
          'aria-label': buttonAria,
          'aria-busy': busy ? 'true' : undefined,
          'aria-disabled': busy ? 'true' : undefined,
          onClick: move,
          style: busy ? { ...buttonStyle, opacity: 0.65 } : buttonStyle,
          'data-shell-to-background-job': String(itemId),
        }, busy ? h(SpinnerIcon) : h(MoveIcon), h('span', null, buttonLabel)))
      }
      if (children.length === 0) return null
      return h(React.Fragment, null, ...children)
    }

    return {
      inject: ['slots', 'locale'],
      apply(ctx) {
        ctx.effect(() => ctx.locale.register(NS, { zh, en }), 'shell-to-background: dictionaries')
        ctx.slots.inject(
          'conversation.session.panel.activity.item.actions',
          () => ctx.slots.register({
            name: 'conversation.session.panel.activity.item.actions',
            key: 'background-jobs',
            locale: NS,
          }, MoveToBackgroundAction),
        )
      },
    }
  },
})
