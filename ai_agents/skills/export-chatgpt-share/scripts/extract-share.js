() => {
  if (location.hostname !== 'chatgpt.com' || !location.pathname.startsWith('/share/')) {
    throw new Error('Expected a chatgpt.com/share/ page');
  }
  const candidates = [];
  for (const script of document.scripts) {
    const pattern = /streamController\.enqueue\(\s*("(?:\\.|[^"\\])*")\s*\)/g;
    for (const match of (script.textContent || '').matchAll(pattern)) {
      let flat;
      try { flat = JSON.parse(JSON.parse(match[1])); } catch { continue; }
      if (!Array.isArray(flat)) continue;
      const cache = new Map();
      function decode(index) {
        if (index === -5) return null;
        if (!Number.isInteger(index) || index < 0 || index >= flat.length) {
          throw new Error('Unsupported hydration reference: ' + index);
        }
        if (cache.has(index)) return cache.get(index);
        const value = flat[index];
        if (value === null || typeof value !== 'object') return value;
        const result = Array.isArray(value) ? [] : Object.create(null);
        cache.set(index, result);
        if (Array.isArray(value)) value.forEach(ref => result.push(decode(ref)));
        else for (const [key, ref] of Object.entries(value)) {
          if (!/^_\d+$/.test(key)) throw new Error('Unsupported hydration key: ' + key);
          result[decode(Number(key.slice(1)))] = decode(ref);
        }
        return result;
      }
      // Decode only conversation objects, avoiding unrelated router special types.
      for (let i = 0; i < flat.length; i++) {
        const value = flat[i];
        if (!value || Array.isArray(value) || typeof value !== 'object') continue;
        const entries = Object.entries(value);
        const entry = entries.find(([key]) => /^_\d+$/.test(key) && flat[Number(key.slice(1))] === 'linear_conversation');
        if (entry) {
          const title = entries.find(([key]) => /^_\d+$/.test(key) && flat[Number(key.slice(1))] === 'title');
          candidates.push({nodes: decode(entry[1]), title: title ? decode(title[1]) : document.title});
        }
      }
    }
  }
  if (candidates.length !== 1) throw new Error('Expected one conversation; found ' + candidates.length + '. Check loading or schema.');
  const messages = [];
  for (const node of candidates[0].nodes) {
    const m = node.message;
    if (!m || m.metadata?.is_visually_hidden_from_conversation) continue;
    if (!['user', 'assistant'].includes(m.author?.role)) continue;
    if (m.channel && !['final', 'commentary'].includes(m.channel)) continue;
    if (['thoughts', 'reasoning_recap', 'model_editable_context'].includes(m.content?.content_type)) continue;
    if (m.content?.content_type !== 'text' || !Array.isArray(m.content.parts) || m.content.parts.some(p => typeof p !== 'string')) {
      throw new Error('Non-text message requires explicit handling: ' + node.id);
    }
    const text = m.content.parts.join('\n');
    if (!text.length) continue;
    messages.push({id: node.id, role: m.author.role, channel: m.channel || null, text});
  }
  if (!messages.some(m => m.role === 'user') || !messages.some(m => m.role === 'assistant')) {
    throw new Error('Incomplete conversation: missing user or assistant text');
  }
  const counts = {
    user: messages.filter(m => m.role === 'user').length,
    assistant: messages.filter(m => m.role === 'assistant' && m.channel !== 'commentary').length,
    commentary: messages.filter(m => m.channel === 'commentary').length
  };
  return {schema: 'chatgpt-share-export-v1', title: candidates[0].title, source: location.origin + location.pathname, counts, messages};
}
