import test from 'node:test';
import assert from 'node:assert/strict';
import { createNoteStore } from '../src/notes.js';
import { importNotes } from '../src/import.js';

test('REQ-052/AC-1: import tworzy notatkę z każdej pozycji', () => {
  const store = createNoteStore();
  importNotes(store, [{ title: 'Zakupy', body: 'mleko' }, { title: 'Plan' }]);
  assert.deepEqual(store.list().map((n) => [n.title, n.body]), [['Plan', ''], ['Zakupy', 'mleko']]);
});
