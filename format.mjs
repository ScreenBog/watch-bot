const graphemes = new Intl.Segmenter('ru', {granularity:'grapheme'});

export function watchMode(text) {
  return /(?:^|[^\p{L}\p{N}_])для\s+часов(?![\p{L}\p{N}_])/iu.test(text);
}

// Telegram entity offsets are UTF-16. Counting the same units is conservative.
function splitLine(line, limit) {
  if (line.length <= limit) return [line];
  const out = [];
  let current = '';
  // Keep bracketed math and expressions containing spaced operators together.
  const tokens = line.match(/\$[^$]+\$|\\\(.*?\\\)|\S+(?:\s+[=+*/×÷−<>≤≥^-]\s+\S+)+|\S+/gu);
  for (const token of tokens) {
    if (token.length > limit) {
      if (limit === 50) throw new RangeError('oversize');
      if (current) out.push(current);
      current = '';
      for (const {segment} of graphemes.segment(token)) {
        if (segment.length > limit) throw new RangeError('oversize');
        if (current.length + segment.length > limit) {
          out.push(current);
          current = '';
        }
        current += segment;
      }
    } else if (current.length + 1 + token.length <= limit) {
      current += (current ? ' ' : '') + token;
    } else {
      if (current) out.push(current);
      current = token;
    }
  }
  if (current) out.push(current);
  return out;
}

export function formatAnswer(answer, watch) {
  const limit = watch ? 50 : 4096;
  let text = answer.replace(/\r\n?/g, '\n').trim();
  if (!text) throw new Error('empty');
  if (!watch && text.length <= limit) return [text];
  if (watch) {
    const blocks = text.split(/^[ \t]*```[a-z0-9_-]*[ \t]*$/gim).filter(s=>s.trim());
    if (blocks.length > 1) return blocks.flatMap(block=>formatAnswer(block,true));
    text = (blocks[0] ?? '')
      .replaceAll('`', '').replace(/\*\*(.+?)\*\*/g, '$1')
      .replace(/\p{Extended_Pictographic}|[\uFE0F\u200D]|\p{Emoji_Modifier}|\p{Regional_Indicator}/gu, '');
  }
  const parts = [];
  let buffer = '';
  for (const raw of text.split('\n')) {
    const line = watch ? raw.trim() : raw;
    if (watch && !line) continue;
    for (const piece of splitLine(line, limit)) {
      if (buffer && buffer.length + 1 + piece.length > limit) {
        parts.push(buffer);
        buffer = '';
      }
      buffer += (buffer ? '\n' : '') + piece;
    }
  }
  if (buffer) parts.push(buffer);
  if (!parts.length || parts.some(p => p.length > limit || !p.trim())) throw new Error('invalid');
  return parts;
}
