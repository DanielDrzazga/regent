// Import notatek z pliku innej aplikacji (REQ-052).
export function importNotes(store, items) {
  return items.map(({ title, body }) => store.create({ title, body }));
}
