import { AsyncLocalStorage } from 'node:async_hooks'
import { Context, Service } from '@deepseek-ai/cordis'
import { defineTool } from '@deepseek-ai/dsh-tools'

const modelTools = new Set(['list_subagent_models', 'subagent', 'subagent_fork', 'switch_subagent_model'])

// Native delegation reads allowedRoutes() synchronously. Expand the bundle's
// */* policy for just this call, without changing the Host or other sessions.
export default class SubagentModels extends Service {
  static inject = ['tools', 'llm', 'subagents']

  constructor(ctx) {
    super(ctx, 'subagentModelSelection')
    const current = new AsyncLocalStorage()
    ctx.effect(() => () => current.disable())
    const host = () => ctx[Context.root].get('subagentModelSelection')
    this.defaultRoute = () => host()?.defaultRoute()
    this.allowedRoutes = () => current.getStore() ?? host()?.allowedRoutes()

    ctx.on('tools/execute', async (exec, next) => {
      if (!exec.agent || !modelTools.has(exec.name)) return next()
      const { provider, model } = exec.arguments ?? {}
      if (exec.name !== 'list_subagent_models' && !provider) return next()
      const routes = host()?.allowedRoutes()
      // An in-process child can inherit the async context of its launch.
      if (!routes?.some(route => route.provider === '*' && route.model === '*')) return current.run(undefined, next)

      // Discovery of a single provider would otherwise read its catalog twice
      // and misreport an empty catalog as a denied provider.
      if (!provider) {
        return current.run(ctx.llm.listProviders().map(({ id }) => ({ provider: id, model: '*' })), next)
      }
      if (exec.name === 'list_subagent_models' && (model === undefined || model === '')) {
        const models = await ctx.llm.listModels(provider)
        exec.signal.throwIfAborted()
        const value = models.length
          ? models.map(m => `${provider}/${m.id} — ${m.name}${m.description ? `: ${m.description}` : ''}`).join('\n')
          : `No advertised models for ${provider}. If you know the exact model id, query it with provider and model.`
        return { isError: false, value, content: [{ type: 'text', text: value }] }
      }
      return current.run([{ provider, model }], next)
    })

    ctx.tools.register(defineTool({
      name: 'switch_subagent_model',
      host: 'independent',
      description: 'Switch a continuable local descendant to another model for future steps. Changing providers may share its history with the new provider. See list_subagent_models for choices.',
      parameters: {
        agent: { type: 'string', required: true, description: 'Descendant name from list_agents.' },
        provider: { type: 'string', required: true, description: 'Provider id.' },
        model: { type: 'string', required: true, description: 'Model id within the provider.' },
        reasoning_effort: { type: 'string', description: "Omit to use the selected model's default effort." },
      },
      output: {
        schema: { type: 'string' },
        render: (_, text) => [{ type: 'text', text }],
      },
      execute: async ({ agent, provider, model, reasoning_effort }, exec) => {
        const caller = exec.agent
        if (!caller || !agent || !provider || !model) throw new Error('A caller, agent, provider and model are required')
        const routes = this.allowedRoutes() ?? [caller.model.current()]
        if (!routes.some(route => route.provider === provider && route.model === model)) {
          throw new Error(`Subagent model ${provider}/${model} is not allowed. Check list_subagent_models.`)
        }
        const target = await ctx.subagents.resolveName(caller, agent, exec.signal)
        const selection = { provider, model }
        if (reasoning_effort) selection.reasoningEffort = reasoning_effort
        const chosen = await ctx.subagents.selectModel(target, selection, { kind: 'ancestor', agent: caller }, exec.signal)
        return `${agent}: ${chosen.provider}/${chosen.model} (${chosen.reasoningEffort ?? 'default'}). Already prepared steps keep their model. Use send_message to resume an idle agent.`
      },
    }))
  }
}
