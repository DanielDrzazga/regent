// Pole wyszukiwania (REQ-050): render i reducer frazy.
import { escapeHtml } from './html.js';

export function renderSearchBox({ query: raw = '' }) {
  const query = raw.slice(0, 20);
  const hint = query ? `<p class="hint">Wyniki dla: ${escapeHtml(query)}</p>` : '';
  return `<form role="search"><label for="q">Szukaj</label><input id="q" name="q" type="search" value="${escapeHtml(query)}">${hint}</form>`;
}

export function searchReducer(state, action) {
  switch (action.type) {
    case 'input':
      return { ...state, query: action.value };
    case 'clear':
      return { ...state, query: '' };
    default:
      return state;
  }
}
