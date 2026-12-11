Rename a note

Users mistype note titles and have no way to fix them. Add renaming to the note store: `rename(id, title)`
sets a new title on an existing note and returns the updated note. The new title is trimmed the same way as
on create. An empty or whitespace-only title throws EmptyTitleError; an id that does not exist throws
NoteNotFoundError, a new error class in src/notes.js shaped like EmptyTitleError.

Out of scope: the web UI, a history of old titles, anything in the database.
