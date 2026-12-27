/**
 * Rendered markdown as plain text to paste into another app (Slack, WhatsApp, email): no `**` or
 * backticks, but list markers, line breaks and link addresses stay. Same rules as the phone app's
 * `message_text.dart`.
 */
export function plainMessage(root: Element): string {
  return blocks(root).trim();
}

const BLOCKS = new Set(['P', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'UL', 'OL', 'PRE', 'BLOCKQUOTE', 'HR', 'TABLE', 'DIV']);

function blocks(root: Element, gap = '\n\n'): string {
  const out: string[] = [];
  let line = '';
  const flush = () => {
    if (line.trim()) out.push(line.trim());
    line = '';
  };
  for (const n of root.childNodes) {
    if (n instanceof Element && BLOCKS.has(n.tagName)) {
      flush();
      out.push(block(n));
    } else {
      line += inline(n);
    }
  }
  flush();
  return out.join(gap);
}

function block(e: Element): string {
  switch (e.tagName) {
    case 'UL':
    case 'OL': {
      let n = Number(e.getAttribute('start') ?? 1);
      return [...e.children].map((li) => {
        const marker = e.tagName === 'OL' ? `${n++}. ` : '- ';
        return marker + blocks(li, '\n').replace(/\n/g, `\n${' '.repeat(marker.length)}`);
      }).join('\n');
    }
    case 'PRE': return (e.textContent ?? '').replace(/\n$/, '');
    case 'BLOCKQUOTE': return blocks(e).split('\n').map((l) => (l ? `> ${l}` : '>')).join('\n');
    case 'HR': return '---';
    case 'TABLE': return [...e.querySelectorAll('tr')].map((r) => [...r.children].map(inline).join(' | ')).join('\n');
    case 'DIV': return blocks(e);
    default: return [...e.childNodes].map(inline).join('').trim();
  }
}

function inline(n: Node): string {
  if (!(n instanceof Element)) return n.nodeType === Node.TEXT_NODE ? (n.textContent ?? '') : '';
  const label = [...n.childNodes].map(inline).join('');
  switch (n.tagName) {
    // The source's own line break follows the <br>.
    case 'BR': return n.nextSibling?.textContent?.startsWith('\n') ? '' : '\n';
    case 'IMG': return n.getAttribute('alt') ?? '';
    case 'INPUT': return n.hasAttribute('checked') ? '[x]' : '[ ]';
    case 'A': {
      const href = n.getAttribute('href') ?? '';
      return !/^https?:\/\//.test(href) || href.replace(/^https?:\/\//, '') === label.replace(/^https?:\/\//, '') ? label : `${label} (${href})`;
    }
    default: return label;
  }
}

/** The same content as HTML, for apps that take formatted text. The source's line breaks stay line breaks. */
export function htmlMessage(root: Element): string {
  const copy = root.cloneNode(true) as Element;
  const walker = document.createTreeWalker(copy, NodeFilter.SHOW_TEXT);
  const nodes: Text[] = [];
  while (walker.nextNode()) nodes.push(walker.currentNode as Text);
  for (const n of nodes) {
    if (!n.data.includes('\n') || n.parentElement?.closest('pre')) continue;
    const { previousSibling: before, nextSibling: after } = n;
    const joins = (s: Node | null) => !!s && !(s instanceof Element && (BLOCKS.has(s.tagName) || s.tagName === 'BR' || s.tagName === 'LI' || s.tagName === 'TR'));
    const lines = n.data.split('\n');
    const parts: (string | Node)[] = [];
    lines.forEach((l, i) => {
      // A break next to nothing, or to a block, is only the HTML's own layout.
      const text = l !== '' || (i === lines.length - 1 && joins(after) && lines.slice(0, i).some((x) => x || joins(before)));
      if (i > 0 && text && (lines.slice(0, i).some((x) => x) || joins(before))) parts.push(document.createElement('br'));
      parts.push(l);
    });
    n.replaceWith(...parts);
  }
  return copy.innerHTML.trim();
}
