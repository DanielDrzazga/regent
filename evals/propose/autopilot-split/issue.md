Tags, search and archive for notes

Users keep many notes and cannot find or tidy them. Add three things to the note store (src/notes.js), the
database layer (src/db/) and the web list (web/note-list.js):

1. Tags: `addTag(id, tag)` and `removeTag(id, tag)` on an existing note (a tag is trimmed and lower-cased; an
   empty tag throws EmptyTagError; the same tag twice is kept once); `listByTag(tag)` returns the notes carrying
   it, newest first. The web list shows each note's tags and filters by a tag clicked.
2. Search: `search(text)` returns the notes whose title or body contains the text, case-insensitive, newest
   first; an empty text returns the whole list. The web list gets a search box.
3. Archive: `archive(id)` and `unarchive(id)`; `list()`, `listByTag()` and `search()` leave archived notes out;
   `listArchived()` returns them, newest first. The web list gets an "Archived" view.

Tags and the archived flag are stored in the database: a new `note_tags` table and an `archived` column on
`notes`, each with a migration. An id that does not exist throws NoteNotFoundError (a new error class shaped like
EmptyTitleError) in every new method.

Out of scope: sharing notes, renaming tags across notes, full-text indexes.
