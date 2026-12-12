// An older server with no provider field can only send text to OpenAI.
const names = { openai: 'OpenAI', deepseek: 'DeepSeek', kimi: 'Kimi（Moonshot AI）' }

export function textService(data) {
  const id = data.provider ?? 'openai'
  if (!Object.hasOwn(names, id)) throw new Error('作問の送信先を確認できません。')
  return {
    id, name: names[id], news: id !== 'openai',
    label: names[id] + (data.model ? ' · ' + data.model : '')
  }
}
