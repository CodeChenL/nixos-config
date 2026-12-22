// A preset override replaces the whole declaration. Preserve the shipped YAML
// nodes, including !!js conditions, and edit only the delegation group.
import { readFile, writeFile } from 'node:fs/promises'

const modules = process.argv[2]
const yaml = await import(`${modules}/yaml/dist/index.js`)
const patch = new yaml.Document([
  {
    id: 'subagent-model-selection-settings',
    name: '@deepseek-ai/dsh-tool-subagent/model-selection-settings',
    config: { enabled: true, allowedModels: [{ provider: '*', model: '*' }] },
  },
])

for (const id of ['standard', 'ptc', 'cordis']) {
  const file = `${modules}/@deepseek-ai/dsh-web-app/presets/${id}.patch.yml`
  const doc = yaml.parseDocument(await readFile(file, 'utf8'))
  if (doc.errors.length) throw doc.errors[0]
  const preset = doc.getIn([0, 'insert', 0])
  if (preset.get('id') !== `preset-${id}`) throw new Error(`Unexpected preset in ${file}`)
  const group = preset.getIn(['config', 'plugins']).items.find(row => row.get('id') === 'delegation')
  group.setIn(['isolate', 'subagentModelSelection'], true)
  const tools = group.get('config').items
  const fork = tools.find(row => row.get('id') === 'tool-subagent-fork')
  fork.setIn(['config', 'modelSelection'], true)
  tools.unshift(patch.createNode({ id: 'subagent-models', name: '@local/subagent-models' }))
  patch.contents.items.push(preset)
}

await writeFile(new URL('./cordis.patch.yml', import.meta.url), patch.toString({ lineWidth: 0 }))
