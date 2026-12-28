# Settings keys

The `UserDefaults` keys the app reads: what each holds and its default. A setting that is
added, renamed, retired or given a new default changes its row here in the same pull
request (the `add-setting` skill walks it); CI's *Settings keys* step fails when a key and
the rows disagree. A key in `SettingsKeys.portable` is carried
across a bundle-identifier rename.

| Key | Purpose | Default |
|-----|---------|---------|
| `sttProvider` | STT backend (`"apple"`, `"groq"`, `"elevenlabs"`, `"openai"`, `"local"`, `"server"` — `local` covers both on-disk engines, chosen by `localSTTModel`) | `"apple"` |
| `groqAPIKey` | Groq API key — like every `…APIKey`, held by `APIKeyStore`: the keychain in a build with the profile, UserDefaults otherwise; never in `portable` | empty |
| `groqModel` | Groq Whisper model ID | `"whisper-large-v3-turbo"` |
| `localSTTModel` | Model ID for the local engine — a WhisperKit variant or a Parakeet build (`parakeet-tdt-0.6b-v3`, `parakeet-ultra`, `parakeet-redux`, `phonon-2`, `bark-3.0`, `bark-3.0-clean`), the catalogue entry's `engine` deciding which runtime gets it (an ID the catalogue does not know is cleared at launch) | `"parakeet-tdt-0.6b-v3"` |
| `elevenLabsAPIKey` / `elevenLabsModel` | ElevenLabs key and Scribe model (`scribe_v2`, `scribe_v3`; `"scribe_v2_realtime"` streams) | empty / `"scribe_v2"` |
| `openAISTTModel` | OpenAI transcription model (`"gpt-live-transcribe"` streams). Separate from `openAIModel`, the chat model; the two tiers share only `openAIAPIKey` | `"gpt-transcribe"` |
| `removeDisfluencies` | Clean hesitation sounds, stretched letters and trailing `...` out of transcripts | `true` |
| `dashStyle` | How em dashes in transcripts and AI output are drawn (`"enDash"` `–`, `"hyphen"` `-`, `"emDash"` unchanged) | `"enDash"` |
| `customVocabulary` | The Settings › Speech › Vocabulary list an earlier release shipped (JSON `[VocabularyTerm]`). Read once at launch by `CustomVocabulary.migrateLegacyStoreIfNeeded`, moved into `vocabulary` and deleted | absent |
| `textReplacements` | The Dictionary page's Replacements table: JSON-encoded `[TextReplacementPair]`. In `portable`; written only by that page | absent |
| `sendVocabularyToEngine` | Send the Dictionary's words to the speech engine — every model that takes a word list, and Groq's prompt; the switch on the Dictionary page | `true` |
| `spokenLanguages` | The languages the user says they speak, ISO-639-1 joined by commas (`"uk,en"`). Empty means none stated. Exactly one is *forced* on every engine; two or more leave detection to the model and only narrow Apple's keyboard-layout guess | `""` (migrated from `selectedLanguage`) |
| `selectedLanguage` | Pre-list single choice. Read once by `migrateSelectedLanguageIfNeeded()`, then never again; stays in `portable` so the migration keeps its source across a rename | `"auto"` |
| `hotkeyKeyCode` / `hotkeyModifierFlags` | Inline recording hotkey. In this and the three hotkey pairs below, key code `63` with no modifiers is fn on its own (`FnKey.shortcut`) | `12` (Q) / Control+Shift |
| `recordWindowHotkeyKeyCode` / `recordWindowHotkeyModifierFlags` | Record window hotkey | `13` (W) / Control+Shift |
| `aiHotkeyKeyCode` / `aiHotkeyModifierFlags` | AI recording hotkey | `0` (A) / Control+Shift |
| `holdToTalk` | Holding a dictation shortcut records until it is let go (a lone tap cancels, a double tap locks it on hands-free); for the Edit shortcut, a hold is the instruction and a double tap sends none. Setup stores `true` when the key is absent, so a new install starts on hold | `false` |
| `escapeCancelsDictation` | ⎋ cancels a dictation or an edit while the overlay is up; global for that time, so ⎋ reaches no other app | `false` |
| `editHotkeyKeyCode` / `editHotkeyModifierFlags` | Edit-selection-with-AI hotkey | `14` (E) / Control+Shift |
| `hotkeyLayoutVersion` | Shortcut-layout migration marker | `0` (unmigrated) |
| `llmProvider` | LLM backend (`"groq"`, `"anthropic"`, `"openai"`, `"local"`, `"server"`); a stored `"ollama"` moves to `"local"` at launch | `"groq"` |
| `groqLLMModel` | Groq chat model ID | `"openai/gpt-oss-120b"` |
| `serverChatAddress` | AI Rewrite through the user's own server: its base address, stored once a test has passed, in Settings or at setup's Continue (`ServerEndpoint`). In `portable` | absent |
| `serverChatModel` | The model that server listed and the user picked. In `portable`; never normalized, since the server's list is the user's | absent |
| `serverChatAPIKey` | That server's key, only if it asks for one. Held by `APIKeyStore` in the keychain; never in `portable` | absent |
| `serverSpeechAddress` | Dictation through the user's own server, often another program than AI Rewrite's: its base address, stored once a test has passed, in Settings or at setup's Continue. In `portable` | absent |
| `serverSpeechModel` | The model that server listed or the user typed. In `portable`; never normalized | absent |
| `serverSpeechAPIKey` | That server's key, only if it asks for one. Held by `APIKeyStore` in the keychain; never in `portable` | absent |
| `anthropicAPIKey` / `anthropicModel` | Anthropic key and model | empty / `"claude-sonnet-5-6"` |
| `openAIAPIKey` / `openAIModel` | OpenAI key and chat model. The key is shared with the speech engine, as Groq's is | empty / `"gpt-6-luna"` |
| `localLLMModel` | The chat model AI Rewrite runs on this Mac — a `LocalChatModel` id, normalised against `localChatModels` | `"gemma-4-12b-it-qat-q4_0"` |
| `promptPresets` | JSON-encoded `[PromptPreset]` | built-in defaults |
| `defaultPresetID` | UUID of the fallback preset | Clean-up |
| `promptPresetsVersion` | One-shot marker: the built-in prompts' version `promptPresets` was last moved to (`PromptPresetStore.migrateIfNeeded`; 1 = the three modes of 2026-11, 2 = Message's greeting and sign-off and Structured's Markdown headings of #115). Not in `portable`: the move is idempotent | `0` (unmigrated) |
| `aiModeInRecordWindow` | Record Window ✨ toggle state | `false` |
| `appSkin` | Appearance (`"techno"` or `"minimal"`) | `"techno"` |
| `dockIconMode` | When the app shows a Dock / ⌘Tab icon (`"never"`, `"whileWindowOpen"`, `"always"`) — an agent's Settings window is otherwise unfindable once covered | `"always"` |
| `AppleLanguages` | The language of the app's own windows, as a one-item list: the system's per-app key, written by Setup, Settings › General and System Settings › Language & Region › Applications alike. Absent follows the system. Read at launch, so a change restarts the app | absent |
| `accentColor` | Minimal skin's tint, `#RRGGBB`; empty means neutral | `""` |
| `glassTransparency` | The minimal skin's Transparency (`GlassTransparency`: `"most"`, `"more"`, `"standard"`, `"less"`, `"least"`); anything else reads as the default. In `portable` | `"standard"` |
| `technoPhosphor` | Techno skin's display colour: a recommended set (`"green"`, `"amber"`, `"cyan"`, `"white"`) or any colour as `#RRGGBB`; anything else reads as green | `"green"` |
| `holdTipFollowedCount` | Hold recordings in which the hold tip was followed (⌃⇧ let go, the letter still down), plus one once its switch hint was shown; `HoldTip.stage` reads it. Machine-local, not in `portable` | `0` |
| `homeIntroHidden` | The main window's Home has its intro card hidden, from Settings › Appearance. Machine-local, not in `portable` | `false` |
| `promptsIntroHidden` | The Prompts page has its card on how AI Rewrite picks a prompt hidden, from Settings › Appearance (it shows while AI Rewrite has no provider whatever this says). Machine-local, not in `portable` | `false` |
| `modelsPageShortcut` / `modelsPageRole` | Settings › Models: the shortcut tab (`dictate`, `aiRewrite`) and the frame (`speech`, `aiRewrite`) it was left on, read through `ModelsPageSelection`; choosing a tab opens its last frame, and a link to one model's frame stores it before the page opens. A stored `edit`, from the tab that was dropped, reads as absent. Machine-local, not in `portable` | absent (AI Rewrite, on its own frame) |
| `historyRetention` | How long History keeps dictations (`HistoryRetention`: `"none"` — this session only — `"7d"`, `"30d"`, `"3m"`, `"6m"`, `"1y"`, `"forever"`); anything else, the old `"300"` / `"1000"` included, reads as forever. Machine-local, not in `portable` | `"forever"` |
| `failedAudioRetention` | How long a failed dictation's audio is kept for a retry, on the same scale; never longer than its record. Machine-local | `"7d"` |
| `vocabulary` | The Dictionary: JSON-encoded `[VocabularyEntry]` (term, the spellings replaced by it). In `portable`; written only by the page and the one-time move of `customVocabulary` | absent |
| `typingWordsPerMinute` | The user's typing speed, which Usage's and Home's time saved weigh dictation against; below 10 or absent means 40 wpm, an average | absent |
| `microphone` | The microphone a dictation records from, and a call when no call app names one: empty for Automatic, `"system"` for System Default, otherwise a Core Audio device UID. Machine-local, not in `portable` | `""` |
| `microphoneName` | The picked device's name, so the picker can name it while it is not connected. Machine-local | absent |
| `modelMigrations` | Stored model choices the launch moved to a replacement or cleared (JSON `[ModelMigration]`, newest last, at most 20): a move is told once, at the next dictation; a cleared choice refuses each dictation with a notice until the user picks a model. Machine-local, not in `portable` | absent |
| `modelNoticesShown` | The IDs of lifecycle notices already shown (`ModelNotice.id`, such as `moved:<key>:<old model>`), so each is told once. Machine-local | absent |
| `microphoneNoticeShown` | The one-time notice that Automatic recorded with the Mac's microphone instead of Bluetooth headphones was shown. Machine-local | `false` |
| `overlayOrigin` | Where the user dragged the inline overlay: the strip's bottom-left corner as `"x,y"` in screen coordinates; empty means the bottom-right corner. Machine-local, not in `portable` | `""` |
| `notetaker` | The Notetaker, half built: no screen shows this switch, and with it off nothing of the Notetaker runs. Read once, at launch. Machine-local, not in `portable` | `false` |
| `notesFolder` | The folder call notes are saved in, as its path; absent until one is chosen, and notes wait on this Mac meanwhile. In `portable`, as the nine rows below: the user's own choices. Read and written only with `notetaker` on, as they all are, but for `callEngine`, which every launch reads to pin its model | absent |
| `noteStyle` | How a note is written (`NoteStyle`: `"obsidian"`, `"markdown"`, `"plain"`); empty is *Automatic*, Obsidian when the folder or one above it is a vault and Markdown otherwise | `""` |
| `noteLayout` | Where a note goes in the folder (`NoteLayout`: `"oneFolder"`, `"byYear"`, `"byYearAndMonth"`) | `"byYearAndMonth"` |
| `noteFileName` | The pattern a note's file is named by, from `{date}`, `{time}`, `{app}` and `{title}`; empty is the default one | `""` (`{date} {time} {title}`) |
| `callAudio` | What becomes of a call's audio (`NoteAudio`: `"besideNote"`, `"attachmentsFolder"`, `"deleteWhenFinal"`, `"doNotKeep"`). Settings offers the first two, and the other two read as the default, until there is a final pass (`NoteAudio.offered`). A call keeps the choice it began with | `"attachmentsFolder"` |
| `callEngine` | The engine that transcribes calls (`"groq"`, `"elevenlabs"`, `"openai"`, `"local"`, `"server"`), each with the model stored for it, a stream's through its upload model. Empty, unknown or `"apple"` is dictation's engine. One that cannot be used leaves calls without a transcript and is never replaced by another (`CallEngine`). A call keeps the one it began with | `""` |
| `yourNameInNotes` | How notes name the user; empty is "Me", in the note's language | `""` |
| `consentReminder` | How often the user is asked to tell the others before a call is recorded (`ConsentReminder`: `"once"`, `"beforeEveryRecording"`) | `"once"` |
| `callSummary` | Summarize a call by itself once its transcript is ready, with AI Rewrite's model. In `portable`, as the row below; read only with `notetaker` on | `true` |
| `callSummaryPrompt` | What a call's summary is to be, for every call, as the user wrote it; empty is the app's own prompt (`CallSummaryPrompt.standard`) | `""` |
| `consentGiven` | The button of that question was pressed; *Cancel* stores nothing. Not in `portable`: an app under a new identifier asks once more | `false` |
| `recordDictationTraces` | Debug Log › Record traces: save each streamed inline dictation to `Traces/` (dictated text in plain text); machine-local, not in `portable` | `false` |
| `hasRegisteredLaunchAtLogin` | One-shot marker: on the launch it is not set, the app registers itself as a login item (default ON) and sets it, so a user who later switches it off is not re-registered. While setup is showing, its Permissions step does this instead | `false` |
| `onboardingCompleted` | Setup was finished, or the install predates it. Absent on a new install until its first launch decides: `false` while setup is unfinished; not in `portable` | absent |
| `onboardingStep` | `OnboardingStep.rawValue` an unfinished setup was left on | absent |
| `didAdoptPreRenameDefaults` | One-shot marker for `adoptPreRenameDefaults()`; stays out of `SettingsKeys.portable`, or the copy would mark itself done | `false` |
