# Habla dictionary: instructions for AI agents

This file speaks to an AI agent that helps a Habla user.
It tells you how to add words to that user's Habla dictionary.
Habla is a macOS dictation app. It types what the user says.

Habla developers: this file is customer documentation.
It ships inside the app. It gives you no development instructions.
The repository root AGENTS.md governs development work.

## Add a word: use the habla:// link

Do not edit files first. The link is the supported path.
Habla makes the change itself and saves it at once.
The change is live. No restart is necessary.

Run:

```sh
open "habla://dictionary/add?from=HEARD&to=WRITTEN"
```

- `from` is the text Habla hears and writes now. Example: `chat gpt`.
- `to` is the correct text. Example: `ChatGPT`.
- Percent-encode both values. Encode a space as `%20`.
  Example: `open "habla://dictionary/add?from=chat%20gpt&to=ChatGPT"`.
- The entry goes into the first dictionary and matches all cases.
  The user can move it or change its options later in the Words page.
- Run one command for each word pair.

Habla shows the result on screen to the user.
A pair has these limits: the two values differ, and each value has
200 characters or fewer. A `from` value can stand in a dictionary only
once. A second add of the same `from` value changes nothing.

After you add words, check the result with the user.
Open the Habla window and select Words in the sidebar.
Each new entry stands in its dictionary.
Tell the user that the change also teaches the speech recognizer:
Habla sends dictionary words to Whisper as a glossary prompt.

Find the file form below only if the link cannot work for you.

## Fallback: edit vocabulary.json with the app quit

Rules:

1. Quit Habla first. A running Habla keeps the dictionary in memory.
   It overwrites your edit at its next save.
2. Edit this file (release build):
   `~/Library/Containers/com.whoansi.habla/Data/Library/Application Support/Habla/vocabulary.json`
   Debug build (`com.whoansi.habla.debug`): replace `com.whoansi.habla`
   with `com.whoansi.habla.debug` in that path.
   A copy of this guide stands beside that file as `AGENTS.md`.
   Note: macOS can refuse access to the container for tools that have
   no Full Disk Access. The link form has no such limit.
3. The file is JSON. Add one object to a dictionary's `replacements`
   array. Give it a fresh UUID (`uuidgen` prints one):

   ```json
   { "id": "PASTE-UUID-HERE", "from": "chat gpt", "to": "ChatGPT",
     "caseSensitive": false, "wholeWord": true }
   ```

   Keep the top shape: `dictionaries`, each with `id`, `name`,
   `enabled`, and `replacements`. Do not delete `learned` or
   `migratedMacOSFix` if they stand in the file.
4. Start Habla again. Open the Habla window, select Words, and
   confirm that your entries show.

A full configuration export also exists in the app (a `.hablapreset.json`
file with modes, dictionaries, commands, and settings as JSON text).
Use it only to move a whole setup between Macs. It needs a manual file
panel in the app.
