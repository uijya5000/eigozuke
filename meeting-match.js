const expansions = {
  "i'm": 'i am',
  "we're": 'we are',
  "i'll": 'i will',
  "it'll": 'it will',
  "what's": 'what is',
  "hasn't": 'has not',
}

function spokenForm(text) {
  return text.normalize('NFKC').toLowerCase()
    .replace(/[’ʼ]/gu, "'")
    .replace(/[^\p{L}\p{N}']+/gu, ' ').trim()
    .replace(/\b[a-z]+'[a-z]+\b/g, word => expansions[word] ?? word)
    .replace(/^(?:(?:so|sorry|just to clarify|please|thank you|thanks) )+/, '')
    .replace(/^((?:could|can|would) you) please /, '$1 ')
    .replace(/(?: (?:please|thank you|thanks))+$/, '')
    .replace(/^i am (still )?waiting /, 'we are $1waiting ')
    .replace(/\bprioritise\b/g, 'prioritize')
}

// Match the complete reply so a negation or a changed deadline cannot be ignored.
export function meetingMatches(text, scene) {
  const answer = spokenForm(text)
  return answer !== '' && [scene.english, ...(scene.alternatives ?? [])]
    .some(example => answer === spokenForm(example))
}
