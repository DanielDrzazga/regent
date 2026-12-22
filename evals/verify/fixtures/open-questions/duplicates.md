
### Import notatek (T-03)

`importNotes(store, items)` w `src/import.js` tworzy notatkę dla każdej pozycji pliku wyeksportowanego z innej aplikacji.

## Otwarte pytania

- Szczegół techniczny `importNotes`: funkcja nie zna wcześniejszych importów, więc ponowny import tego samego pliku zapisze każdą
  notatkę drugi raz. Rekomendacja: zostawić (prostszy kod, bez dodatkowego pola); alternatywa: pomijać pozycje już zapisane.
