// Only complete lessons explicitly saved by the learner belong here.
// Wait for the transaction, not just the request, so quota errors reach the UI.
async function transact(mode, operation) {
  const db = await new Promise((resolve, reject) => {
    const open = indexedDB.open('eigozuke.lessons', 1)
    open.onupgradeneeded = () => open.result.createObjectStore('decks', { keyPath: 'id' })
    open.onerror = () => reject(open.error)
    open.onsuccess = () => resolve(open.result)
  })
  try {
    return await new Promise((resolve, reject) => {
      const transaction = db.transaction('decks', mode)
      const request = operation(transaction.objectStore('decks'))
      transaction.oncomplete = () => resolve(request.result)
      transaction.onabort = () => reject(transaction.error)
    })
  } finally {
    db.close()
  }
}

export const savedDecks = () => transact('readonly', store => store.getAll())
export const saveDeck = deck => transact('readwrite', store => store.put(deck))
export const deleteDeck = id => transact('readwrite', store => store.delete(id))
