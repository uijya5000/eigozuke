import { captureSpeech, voiceAvailable } from './voice.js'

export const canListen = voiceAvailable

// Recognition runs in English. Only accept complete commands, so e.g.
// "We shouldn't stop testing" remains an answer. Japanese is best effort.
const commands = new Set([
  'stop', 'please stop', 'stop please', 'stop stop',
  '止めて', 'とめて', 'トメテ', 'やめて', 'ストップ', 'すとっぷ',
  '止めてください', 'とめてください', 'ストップしてください',
  'tomete', 'to mete', 'to me te', 'tomete kudasai',
])

export function stopRequested(text) {
  const words = text.normalize('NFKC').toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, ' ').trim()
  return commands.has(words)
}

export function listen({ onStart, onResult, onError }) {
  return captureSpeech({
    onStart,
    onError,
    onResult: result => onResult({ ...result, stop: stopRequested(result.text) }),
  }, 9000)
}
