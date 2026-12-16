# SPEC: A voice interface for the assistant you already run

- **Status:** The owner said what the feature is and settled every functional question between 2026-11-26 and 2026-12-04 (*What it is*, *Decided by the owner*); no functional question is open, and the owner agreed the spec on 2026-12-13. Left for later on purpose (*Left open*): how the window looks, and everything only an installed assistant can answer (*Tried on an installed assistant*). The design was checked against the code at `12e5303` and against the assistants' own documentation and source between 2026-11-25 and 2026-11-27 (*What the assistants offer*, *Sources*). Nothing is built.
- **Date:** 2026-11-25, rewritten 2026-11-26, settled 2026-12-04, widened 2026-12-11, agreed 2026-12-13
- **Issues:** none yet. One for the feature with its spec stage follows the owner's sign-off of 2026-12-13, then one for each step when its turn comes. Its later steps build on #65 *Notetaker* ([its spec](2026-11-25-notetaker.md)).
- **Base revision:** `12e5303`
- **Scope:**
  - **New:** a connection to an assistant; a client for the Agent Client Protocol, which talks to an assistant's own command-line program started on this Mac; an adapter for Hermes's HTTP API; the assistant window; the shortcut that talks to it; a record of what was said through SpeechText. Later steps: a skill file, and a helper executable inside the app bundle that speaks MCP.
  - **Used as it is:** `ServerEndpoint` and the address rules of *Your own model server*, for Hermes; the dictation engine, which records a spoken message as it records Edit selection's instruction; the Notetaker's notes folder and its contract.
  - **Changed:** `ShortcutAction` and `HotkeyManager` (a fifth shortcut); `App.swift` (the flow from the shortcut to the window); `TranscriptionHistory` (a spoken message's record); `APIKeyStore` (an entry for each connected assistant's key, loaded at launch with the others); `SettingsKeys` with docs/settings-keys.md; `Info.plist` with `InfoPlist.xcstrings` (the local network's reason names the assistant too); Settings, docs/privacy.md and docs/architecture.md.
- **Does not touch:** AI Rewrite; dictation and Edit selection, which go on working exactly as now; `InlineDelivery` and the one write at the stop; the recognition path; the Notetaker's capture.

## What it is

The owner's words, 2026-11-26: the user talks to their own AI assistant with a shortcut, inside SpeechText. They speak and read the answer as text, without opening the app they usually chat with the assistant in. Conversations are **sessions**, each on some topic: the user can start a new one or continue one that exists — including one that also lives in the assistant's own app, to which SpeechText only adds a voice. A spoken answer is a separate feature that can be added; without it the assistant answers in text.

People who want an assistant increasingly already run one — OpenClaw, Hermes Agent, Claude Code — with its own memory, tools and chat channels. SpeechText does not become an assistant: the sessions are the assistant's, and SpeechText is a window onto them with a microphone, which keeps only what was said through it.

The names. The UI says *assistant*, the word people use for the thing they talk to; *agent* is the field's word for a program that acts with tools, and these projects use both. A *session* is what the assistants call one conversation. This spec's file keeps its first name.

OpenClaw's own Mac app already offers push-to-talk and a spoken conversation with the assistant (on macOS 26.2 and later), for OpenClaw alone. What SpeechText adds is the same shortcut-and-window for whichever assistant the user runs, beside dictation, on the Macs dictation supports, and later the assistant's reach into calls and notes.

## Decided by the owner

1. **One product** (2026-11-25). The separate *Vade* name and fork are retired; these ideas belong to SpeechText.
2. **OpenClaw first** (2026-11-25), since the owner runs it; Hermes Agent is checked against the same window and shortcut, through its own adapter (decision 15), before anything is called done.
3. **The feature is spoken sessions with the assistant** (2026-11-26): a shortcut, the user's voice in, text out, without the assistant's own app; sessions are started new or continued, and a session may also exist in the assistant's own app.
4. **A spoken answer is a separate, optional feature** (2026-11-26), and is not thought about until the core exists. Without it the assistant answers in text.
5. **The assistant may be on this Mac or on another machine** (2026-11-25). The owner's OpenClaw runs both ways, on this Mac and on a server reached over Tailscale; each step is tried against both before it is called done.
6. **The order** (2026-11-25): the Notetaker through its stage 2 first, then this feature's core (A0 and A1 below), then the rest of both.
7. **SpeechText keeps what was said through it, and no more** (2026-12-04). On 2026-11-26 the answer had been that it keeps nothing; the owner thought again, for the sake of a window that opens on something. Which sessions exist, their titles and anything said elsewhere still come from the assistant (*Keeping the conversations*).
8. **The shortcut talks to the current session** (2026-11-26); another one is picked, or a new one started, in the window.
9. **The answer is read in SpeechText's window, and where the assistant makes it possible it also appears in the chat the session lives in** — Telegram, Discord, whatever the user uses (2026-11-26). Only where that is realistic.
10. **A spoken message's recording is kept in History as a recording, with a link to its session** (2026-11-26, 2026-11-27). The conversation is a flow of its own and is not History's.
11. **The MCP server is a helper executable in the app's bundle,** with no listener on a port (2026-11-26). It is tried against the OpenClaw on the server before it is relied on there.
12. **Dictation and Edit selection are not sent through the assistant** (2026-11-26, confirmed 2026-11-27). Talking to the assistant is a mode of its own, as the Notetaker is; the only words that go to the assistant are the ones the user speaks to it, and the call lines or notes the user sends with them or the assistant's tools are let read.
13. **Each assistant is used as far as it allows, within reason** (2026-11-26, 2026-11-27). Where an assistant forbids something and there is no way round it, SpeechText works within that and says so in the window, instead of offering every assistant only what all of them can do. A way round that costs more than it gives is left alone.
14. **Claude Code and its kind are on the list** (2026-11-27): starting and continuing their sessions from the shortcut, without leaving the work in front. Claude Code is third, after OpenClaw and Hermes; Codex, OpenCode and Goose are tried on the same client.
15. **The connection is the protocol the assistants share** (2026-11-27): SpeechText starts the assistant's own command on this Mac and speaks the Agent Client Protocol to it, OpenClaw's first. Hermes gets an adapter of its own, over its HTTP API. If OpenClaw's bridge falls short in A0, its WebSocket is the fallback.
16. **The assistant is its own setting** (2026-11-27), not AI Rewrite's server, and SpeechText holds no key where the assistant's own command already has it.
17. **A request for permission is shown in the window** (2026-11-27); nothing is approved unseen.
18. **The three later steps** (2026-11-27): `ask_user` answers within the client's patience or hands back a ticket; the app writes beside the assistant's memory and never into it, and a button installs the skill; "a note is ready" goes through the assistant's narrow door.
19. **Several assistants can be connected at once** (2026-11-27).
20. **A turn streams, and is ended by the user, not by a clock** (2026-12-04).
21. **Open WebUI is not added** (2026-12-04), until someone asks for it.

## What the assistants offer

Read in each project's repository on 2026-11-26: OpenClaw at `main` `4cb16b3` (latest release v2026.11.10), Hermes Agent at `main` `fd482f8` (latest release v0.23.4), the Agent Client Protocol at `927e318`. All move fast, and `main` is well ahead of each release; every row is tried on an installed assistant before anything is built on it.

**One protocol that many assistants speak.** The Agent Client Protocol (ACP) is a small protocol spoken over a program's standard input and output: a client starts the assistant's own command-line program and exchanges messages with it. Its stable version has what this feature needs under the same names for everyone — list the sessions, load or resume one, start one, send a prompt whose answer streams, cancel — and it carries session titles. OpenClaw and Hermes both ship such a program, and so do Claude Code, Codex, OpenCode, Goose and most other agents: the protocol's own daily check finds 31 of 42 listed agents answering the session list. It runs only on the machine the client is on; a version over the network is still a draft.

**OpenClaw's three doors.**

| | Its ACP bridge, `openclaw acp` | Its WebSocket | Its HTTP endpoints |
|---|---|---|---|
| What a session is | One conversation the Gateway owns, under a key like `agent:<id>:…`. By default **every direct chat on every channel — Telegram, WhatsApp, the web chat — is one session**, `agent:<id>:main`; a group chat has its own. Nothing resets a session unless the user configured it | the same | the same |
| List them | Every session, with titles | `sessions.list` | The `sessions_list` tool through `/tools/invoke`; untried on a default setup |
| Read one | Loading a session replays its messages; the docs call the replay partial | `chat.history` | The `sessions_history` tool |
| Continue one | By the session's key: the main one and the channels' included | `chat.send`, `agent` | A chat completion with the key in a header |
| Start one | Yes; one that is to last is given a key of ours | `sessions.create` | A key nobody used yet |
| Its title | The assistant's own, read with the list and sent when it changes; cannot be set | Can also be set | Read only |
| The answer | Streams | Streams | Streams |
| **The answer in the chat as well** | **Yes, when the prompt asks for it** | **Yes, when asked**, for a client that declares itself a command-line one | **Never**; it is switched off in the code |
| Stop | Cancel | `chat.abort` | Closing the connection |
| A Gateway on another machine | The bridge on this Mac dials it; this Mac is approved once on the host | The same approval | A secure address and the token |
| What it needs | The `openclaw` command installed on this Mac | A device identity the app keeps and signs with, and a protocol to keep up with | The endpoint turned on in the Gateway |

In every door the Gateway's key is full operator access; there is no narrower one for this. Messages sent these three ways reach the assistant as the user's own. A fourth door, the Gateway's hooks, can also deliver an answer into a chat, but it hands the assistant the message as untrusted outside data in an unattended run and never returns the answer to the caller, so it does not fit a conversation.

**Hermes's doors.**

| | Its HTTP API | Its gateway WebSocket | Its ACP program |
|---|---|---|---|
| List and read | Every session, whatever surface it came from | Not established | Only sessions ACP started |
| Continue one | **Only a session the API itself started**; another surface's is refused with 409 | Any, a Telegram one included | Its own |
| The answer in the chat as well | No | Yes: the turn runs as the chat's own, and the answer goes to the chat and to the client | No |
| From another machine | Yes, with the key | No: it opens with a ticket that lasts 30 seconds and is given only on the host itself | No |
| What it needs | `API_SERVER_ENABLED=true` and a key | The `hermes` command on the same machine | The `hermes` command on the same machine |

**The rest**, for the later steps.

| | OpenClaw | Hermes Agent |
|---|---|---|
| Uses MCP servers | `mcp.servers` in `openclaw.json`; stdio or a URL. A URL is taken as the old SSE transport unless `transport: "streamable-http"` is written. A tool call times out after 60 s. A machine paired to a remote Gateway — a *node* — can offer its own MCP servers to the assistant | `mcp_servers` in `config.yaml`; stdio or a URL. A tool call times out after 300 s |
| Skills | `SKILL.md` folders in `<workspace>/skills`, `~/.agents/skills`, `~/.openclaw/skills`; the Agent Skills format | `~/.hermes/skills`, and other folders it is told about; the same format. The assistant may rewrite a skill |
| Memory | Markdown in `~/.openclaw/workspace`. `memory/*.md` is indexed for its memory search. Its root `MEMORY.md` and `USER.md` are left out of the assistant's context once another program has written to them | Two small files it keeps itself, and a search over its past sessions. No folder of notes is indexed |
| A task from outside | `POST /hooks/agent`, with a token of its own that can be limited to chosen agents | `POST /v1/runs` with the same key; a webhook with a signed body |

What follows.

1. **A message can be sent from outside into the chat's own conversation, and the answer can arrive in that chat.** The owner expected this and an earlier pass of this spec denied it. It holds for both assistants: on OpenClaw through its WebSocket and everything built on it, the ACP bridge included; on Hermes through its gateway WebSocket, on the machine Hermes runs on.
2. **OpenClaw's HTTP endpoints are out.** They can do everything else, but decision 9 asks for the answer in the chat where it can be had, and they never deliver.
3. **What appears in the chat is the answer alone.** A bot cannot post as the person, so the user's spoken words are not a message of theirs there; having the bot post them first would write them into the conversation as the assistant's own words.
4. **"The conversation I have in Telegram" is, by default, OpenClaw's main session.** Continuing it by voice puts both sides of the exchange into that session, so the assistant remembers it when the user is back in Telegram.
5. **One client can reach many assistants,** as long as it is the protocol they all speak and the assistant's command is on this Mac.

## Which assistants

The owner asked what belongs on the list beyond OpenClaw and Hermes. An assistant qualifies only if it keeps the sessions itself and lets another program list, continue and start them; one that only answers single requests would leave SpeechText the only keeper of the whole conversation, which is the assistant it does not mean to become.

| | Why | The door | What it will not do |
|---|---|---|---|
| **OpenClaw** | Decided; the owner's own | ACP bridge, or its WebSocket | — |
| **Hermes Agent** | Decided; second | Its HTTP API | Continue a session another surface started; its gateway WebSocket would, on Hermes's own machine, and is not planned |
| **Claude Code** | The largest audience among people who already treat a terminal agent as their assistant | The same ACP client, through its adapter | Anything on another machine; and SpeechText never handles its sign-in, only starts the command the user installed |
| **Codex, OpenCode, Goose** | The same kind of user; each answers the same protocol | The same ACP client | Tried, not promised: their sessions are kept per project folder, which a voice client does not have |


**A coding agent is a little different** from an assistant that lives in a chat, in four ways the window has to know.

- **A session belongs to a project folder.** The list is every folder's sessions, each row saying which; a new session has to be started in one, so the window offers the folders the agent already has sessions in. How that is asked is the design stage's.
- **It works for minutes and says what it is doing.** The window shows the answer as it is written and, above it, one line for what the agent is doing at the moment — reading a file, running a command — not the whole log.
- **It asks permission often** (decision 17).
- **A session that is open in a terminal at the same moment is not shared.** Continuing it from SpeechText starts a second copy of the agent on the same history, and the terminal does not see what was said. So the feature is for sessions that are not open anywhere else, and for starting new ones; into a session that is running in a terminal the user already dictates, with the ordinary shortcut. What exactly happens when both are open is tried in A0, and the window says so when a session looks open elsewhere.

**Left out,** each for one reason. Open WebUI, the most used self-hosted chat: it speaks none of the protocols above and would need an adapter of its own, so the owner left it out until someone asks (decision 21). The ChatGPT, Claude and Gemini apps: no way for another program to list or continue a person's chats. Plain model servers — Ollama, LM Studio, anything that only answers one request: no sessions of their own. The vendors' developer APIs: a conversation can be continued by its id but not listed, so the app would have to remember ids. Workflow builders and home-assistant platforms: their conversations are a few minutes long or invisible from outside. Smaller relatives of OpenClaw: looked at, and either their sessions are not reachable from outside or they are too small yet; ZeroClaw and QwenPaw are the two to look at again.

## Left open

No functional question in this spec is open. What is left, on purpose:

- **How it looks.** The assistant window, its list of sessions, how a new session is started and in which folder, how an answer is delivered to a chat — always, or by a switch — are the design stage's, on prototypes.
- **What only an installed assistant can say.** Every row of *What the assistants offer* was read, not run. The experiments in *Tried on an installed assistant* come before the first line of code, and the door OpenClaw is reached through is theirs to confirm.
- **Not planned yet, in no order:** Hermes's gateway WebSocket, for the sessions its HTTP API refuses; a spoken answer (decision 4).

## Sessions

**What the user sees.** A list of the assistant's conversations: each with its title, when it was last active, and where it lives — a chat channel of the assistant's, its own app, or SpeechText. The user picks one and goes on with it, or starts a new one. For OpenClaw the first row is the main session, the one conversation the user has with it across Telegram, WhatsApp and its web chat.

**Whose they are.** The assistant's: which sessions exist, their titles and what was said in them elsewhere come from the assistant, and a session's title is the assistant's own, written by itself from the first exchange. SpeechText remembers which session is current, so the shortcut knows where to speak, and what was said through it (*Keeping the conversations*).

**Continuing one.** The picked session's last messages are shown, so the user sees where it stopped, and the next spoken message goes into it. The assistant answers with that conversation's memory and its own tools behind it.

**Starting one.** A new session comes into being on the assistant's side with its first message. It then appears wherever the assistant lists its sessions, its own app included.

**A session that lives in a chat (decision 9).** Speaking into it gives the assistant the context, and the answer is always read in SpeechText. It can also be sent to the chat: the same request asks the assistant to deliver its answer to the channel the session lives in, and the answer still streams back to the window. What lands in the chat is the answer alone (*What follows*, 3). Where the answer goes is named, not guessed: the main session is shared by every chat app the user has, and "the last one used" may be the wrong one. Whether delivery is always on for such a session or a switch in the window is the design stage's.

**What an assistant does not allow (decision 13).** Hermes refuses, over its HTTP API, to continue a session that another surface started, so in its list those rows open read-only, with a line saying so and a button that starts a new session. When Hermes runs on this Mac its gateway WebSocket would lift that limit; it is not planned yet (*Left open*). Sessions an assistant keeps for its own machinery — scheduled jobs, sub-agents — are left out of the list.

## Keeping the conversations

SpeechText keeps a record of what was said through it — each spoken message, the answer it got, and the session and assistant it belongs to — and nothing else of a conversation (decision 7).

**What it is for.** The window opens at once on the last exchange instead of waiting for the assistant. What was said by voice can be scrolled and searched even where the assistant gives back only part of a session's history, or none. And History's entry for a spoken message opens the conversation it was part of.

**What it is not.** It is not a copy of the session. The assistant stays the only source for which sessions exist, what they are called and what was said in them anywhere else; where it returns a session's history, the window shows the assistant's, and the local record fills in where it cannot. A session that also goes on in Telegram is whole only on the assistant's side, and the window says when it is showing its own record. The two alternatives were to keep nothing — a window that is empty until the assistant answers, and blank without a connection — and to keep whole sessions, which would be a second home for the assistant's memory, stale the moment the session moved on elsewhere.

**How it is kept.** In the app's own folder, apart from History, since a conversation is not a dictation (decision 10); with History's retention for the text, and cleared with it — *this session only* clears it at quit; a message's recording is kept only when its transcription or sending failed, for as long as History keeps a failed dictation's; removed for an assistant when that assistant is disconnected; never logged.

## The shortcut and the window

**The shortcut** is the app's fifth global shortcut and follows *Hold to talk* as the Edit shortcut does. It records a message, which is never pasted anywhere, and sends it to the current session (decision 8). With no assistant connected it opens the place in Settings where one is, except during a call or with a call window in front, where it asks the app's own model in that window (Notetaker spec, *Ask*).

**The window** is new: a small one that floats beside the user's work and does not take the keyboard when it appears, so the user stays in the app they were in. It shows the session's title, its last messages, the user's words as they are recognised, and the answer as it is written. Clicked, it takes the keyboard: the answer can be selected and copied, the list of sessions opened, another session picked, a new one started. It stays until it is closed, and the shortcut pressed again speaks the next message into the same session.

**A request for permission (decision 17).** An assistant with tools sometimes stops in the middle of a turn to ask whether it may do something — run a command, change a file. The protocol sends that question to the client, and a turn whose question is never answered hangs. The window shows it with the assistant's own choices, and nothing is allowed that the user did not see; closing the window answers no.

The dictation overlay cannot be this window: it never takes the keyboard and holds six lines. How the window looks, in which skins, and whether starting a new session gets a shortcut of its own are settled in the design stage, on the running app.

**During a call.** The same shortcut, the same window. A message spoken while the Notetaker is recording can carry the call's last minutes with it, as data, when the user turns that on in the window; that is how "what did he just say about the deadline" reaches an assistant that was not in the call. With a call window in front, the message is about that call: it carries the lines selected there or the call's last minutes, and the question and its answer go into that call's Questions section as well as into the record of what was said. With no assistant connected, a question during a call goes to the app's own model, in the call window (Notetaker spec, *Ask*), and is kept in History as a spoken message is.

## The connection

**One client for the protocol, and what it starts (decision 15).** The adapter starts the assistant's own command-line program on this Mac — `openclaw acp` for OpenClaw — and speaks ACP to it over its input and output. The window and the shortcut know five verbs: list sessions, read one, start one, send a message into one, stop. The client is written by hand over Foundation; the protocol's stable part is a dozen messages, and no package is added. Nothing of an assistant's is bundled: the app starts the command the user installed, where the user's shell finds it or where a path in Settings says.

Why this door for OpenClaw, when its WebSocket can do the same and needs nothing installed on this Mac: the bridge is OpenClaw's own, so the Gateway's protocol is theirs to keep up with, not ours; it asks for the answer in the chat and lists every session; and the client written for it is the one that later reaches Claude Code and the rest. Its costs are known: the command has to be on this Mac even when the Gateway is on a server, the replay of an old session's messages may be partial, and a session opened by two clients at once is served best-effort. A0 tries the bridge against the owner's two Gateways. If it falls short, OpenClaw gets a client for its WebSocket instead, behind the same five verbs.

**Hermes, over HTTP (decision 15).** Its sessions endpoints for the list and the history, its streamed chat endpoint for a turn, its stop. The address follows the rules *Your own model server* measured: plain `http://` to this Mac or an address on the local network, `https://` anywhere else — a Tailscale address included, which macOS refuses over plain HTTP, as that spec found.

**Its settings (decision 16).** Settings gets an *Assistant* beside the AI model: which one, and for an assistant on another machine, where. Several can be connected at once (decision 19): the list of sessions says which assistant each belongs to, and the shortcut goes on talking to the current session, whichever assistant's it is. For OpenClaw the intent is that SpeechText holds no key at all: its command already knows its Gateway, the one on this Mac or a remote one set in OpenClaw's own configuration, and the key stays there. Where that does not hold, the address and the token are entered and the token is kept in the keychain like the others. Hermes's key is kept in the keychain. Whatever holds the key, it is as strong as the assistant: Settings says, in those words, that SpeechText can then do whatever the assistant can. A test button lists the sessions, which proves the whole path in one step and sends nothing of the user's. An assistant that cannot be reached keeps its rows in the list, from the local record and marked as out of reach, and the others work as usual.

**A turn (decision 20).** The spoken message goes as the user's message, and nothing else is added to it: the assistant has its own instructions. The answer streams in as it is written, so a turn that takes two minutes is two minutes of visible work, and it runs until it ends or the user stops it. An assistant's command that exits is said so at once in the window and is started again with the next message. A turn that has gone quiet shows for how long, and only the user stops it.

**When it fails.** An assistant that cannot be reached, a command that is not installed, a key that is refused, a session that has gone: the window says which, the spoken message stays in the window to be sent again, and its recording is in History (*The recording*). Nothing is retried silently, since a second copy of a message to an assistant with tools is a second action.

## The recording

A spoken message is recorded by the dictation engine, as Edit selection's instruction is, with the engine and the languages dictation uses. Its recording is kept in History as a recording — what was said, when, and that it went to the assistant — so that a message whose transcription or sending failed is not lost and can be sent again (decision 10). Its entry in History opens the session it belongs to. The conversation is not History's: the answer is kept in the record of *Keeping the conversations*, and the session stays with the assistant.

## Where it shows

| Surface | What changes |
|---|---|
| The assistant window | New. Its look, and whether both skins draw it, are the design stage's |
| The shortcut | A fifth row in Settings' shortcuts, with the conflict check the other four have. Its default keys are chosen with the design, in the family of the four, and it follows *Hold to talk* |
| The dictation overlay | Not shown for a spoken message; the assistant window shows the words as they are recognised |
| Settings | An *Assistant* page: the connected assistants, each one's kind, where it is and its test; the skill's button; the switch that lets assistants read a call while it is recorded. How an answer's delivery to a chat is chosen is the design stage's |
| Settings › Privacy & Data | What goes to an assistant, and that the assistant may pass it on |
| History | A spoken message is a kind of its own, marked as sent to an assistant, and opens its session. Retry transcribes it again and puts the text in the assistant window to send; it never sends by itself |
| Home and Usage | Spoken messages count as cost and minutes of speech, never as words typed or time saved |
| The menu bar | An item that opens the assistant window |
| Setup | Nothing |
| The Notetaker | The same shortcut during a call, and the call window's chat (*The shortcut and the window*) |
| Three languages | Every string goes through the String Catalogs in English, Spanish and Ukrainian, and the window joins the window-snapshot run |

## The assistant's reach into calls and notes

These wait for the Notetaker's notes to exist. They are the other direction of the same idea: the assistant gets our ears, not only our microphone.

### Files and a skill

The Notetaker writes one Markdown note per call, and its shape is a contract: the front matter keys, the section headings, the line format and the states, versioned by `schema: 1` (Notetaker spec, *The note*). For an assistant on this Mac that is most of an integration.

**Where the folder is (decision 18).** The *AI assistant's folder* starting point writes the *Plain* style of the Notetaker's notes — front matter an assistant can read, names written out, no links and no embeds — into a folder of the app's own inside the assistant's space: for OpenClaw `memory/speechtext/` in its workspace, so its memory search finds the notes; for Hermes any folder, named in the skill, since Hermes indexes none. The app never writes an assistant's own memory files: OpenClaw sets aside a root memory file that another program touched. An assistant on another machine does not see this Mac's folders, and the app does not sync; a user who already syncs the folder has an integration, and otherwise the MCP helper below is the way in.

**The skill.** SpeechText ships one `SKILL.md` in the Agent Skills format, kept to what the format itself defines — a `name` that matches its folder, a `description`, no vendor's own fields — so one file serves OpenClaw, Hermes and Claude Code: where the notes are, what the front matter means, how to find a call by person or date, and which MCP tools exist when the helper is installed. It names the markers the sections carry, not their headings, which follow the call's language. A button in Settings copies it to where the chosen assistant looks (`~/.agents/skills` for OpenClaw, `~/.hermes/skills`, `~/.claude/skills`) and says whether the copy there still matches, since Hermes may edit a skill. That is the app writing into another program's folder: it does so only on that button, and shows the path first.

### An MCP server

This is the other direction: the assistant asks SpeechText for something — to find a call, to read what is being said now, to put a question to the user.

**A helper, not a listener (decision 11).** The app ships a small executable in its bundle that speaks MCP over stdio. An assistant on this Mac starts it like any local MCP server — Claude Code, Claude Desktop, OpenClaw and Hermes all do — and it needs no port, no token, and no defence against a web page calling `localhost`. For the notes it reads the folder itself, finding it in the app's preferences, so search works when the app is not running. For anything live it talks to the running app over a socket in the app's own folder that only the user can open. The protocol is written by hand over Foundation: the official Swift SDK is before its 1.0 and brings three packages with it, and what the helper speaks is a few dozen messages. An assistant on another machine reaches the helper through its own bridge to this Mac — OpenClaw's node. Whether that works is the experiment the server's OpenClaw is there for; if it does not, a listener for that one case is taken up then, as its own decision.

| Tool | What | Needs the app |
|---|---|---|
| `search_calls(query, since?)` | Front matter and text of the notes | no |
| `get_call(id)` | One note's front matter, summary and action items | no |
| `get_transcript(id)` | The whole transcript, behind its own tool because it is long | no |
| `current_transcript(seconds)` | The last minutes of a call being recorded, while the user's switch for it is on (*Privacy*); otherwise nothing | yes |
| `offer_notes()` | Shows the Notetaker's offer at the assistant's request. What the user set to answer a call that begins is not consulted: with *Take notes* set the offer is still a question, and with *Do nothing* set it is still shown. A person accepts, and the tool never starts a recording | yes |
| `ask_user(question)` | Shows the assistant's question in the window; the user answers by voice, and the transcript is returned, or a ticket | yes |
| `get_answer(ticket)` | The answer to an earlier `ask_user`, or that there is none yet | yes |

A call is named by the `id` in its note's front matter, never by its path. The first four change nothing and are marked read-only, so an assistant that asks before every tool call does not ask for them.

**`ask_user` (decision 18)** is the voice interface in the assistant's direction: an assistant halfway through a task asks "send it to Oksana or the whole team?" and hears the answer. A person takes longer than a tool call is given: OpenClaw waits 60 s unless told otherwise, Hermes 300 s. So `ask_user` waits a bounded time, under the shortest of those, and when the user has not answered returns a ticket; `get_answer` collects the answer later. The question stays on screen, and is never spoken, until the user looks at it.

### A note is ready

When a call's note reaches `final`, SpeechText can send the assistant one message: the note's path and an instruction the user wrote once ("add the action items to my task list, link the people"). Off by default. It goes through the assistant's door for outside tasks, not into a session (decision 18): OpenClaw's `/hooks/agent`, whose token is separate from the operator token and can be limited to chosen agents; for Hermes a run. A path means something only to an assistant that can open it, so for one on another machine the message carries the summary and action items instead.

## Privacy

What goes to the assistant is what the user says to it, the call lines or notes the user sends with a message, and what the assistant reads through the MCP helper. The helper's reads are the assistant's own to make: once the user has added the helper to an assistant, that assistant can search and read the notes whenever it chooses, with no question each time, and adding it is the user's consent to that. A call that is being recorded is held apart: `current_transcript` answers only while a switch in Settings is on, *Let assistants read a call while it is recorded*, which is off until the user turns it on. The assistant may pass all of it to its own model provider; Settings says each of these in those words. A remembered voice's voiceprint (the Notetaker's *Remembered voices*) is never part of any of it: no message carries one and no tool returns one. An answer delivered to a chat goes there through the assistant's own channel, and only for a session that lives in a chat, as the window shows. An assistant's command is started as the user, from where they installed it, and is theirs: nothing of it ships with SpeechText, and its sign-in is never handled here. A key SpeechText does hold is kept in the keychain and is never logged, and neither is an address: the log says whether it is this Mac, the network or the internet, as for a model server. What is stored on this Mac of a conversation is the spoken message's record in History and the record of what was said through SpeechText (*Keeping the conversations*); both follow History's retention, and neither is ever sent anywhere. The helper opens no port; its socket is the user's alone. Each step below is a new place data goes, so each starts as its own issue and changes `docs/privacy.md` and Settings › Privacy & Data.

## Order of work

Decided: the Notetaker through its stage 2, then A0 and A1, then the rest of both. What each step waits for:

| Step | What | Waits for | Size |
|---|---|---|---|
| A0 | The experiments in *Tried on an installed assistant*, on this Mac's OpenClaw and on the server's | — | A day |
| A1 | The core: the protocol's client with OpenClaw's bridge, the setting, the shortcut, the window with its sessions, the answer in the chat as well, the recording's entry in History and the record of what was said | A0 | Large |
| A2 | Hermes's adapter | A1 | Small |
| A3 | Claude Code on the same client, with Codex, OpenCode and Goose tried on it | A1 | Small |
| A4 | A call's last minutes with a message | A1; Notetaker stage 2 | Small |
| A5 | The skill file and the *AI assistant's folder* starting point | Notetaker stage 2, when the note's shape is real | Small |
| A6 | The MCP helper: first the three tools that read notes, then the four that need the app | A5; `current_transcript` needs Notetaker stage 2, `offer_notes` stage 3, `ask_user` the window of A1 | Medium |
| A7 | A note is ready | Notetaker stage 5, when a `final` note has its summary | Small |

The Notetaker's stage 1 writes the whole shape of a note, with empty sections, so A5 and A6 are built against it; `get_call` returns empty sections until the Notetaker's stage 5. What A4 and A6 do in a call is shown to a user only when the Notetaker's switch comes off, after its stage 5; until then `current_transcript` returns nothing and `offer_notes` says the Notetaker is off.

A1 needs nothing from the Notetaker beyond the order. Like the Notetaker it is built in slices behind a switch no screen shows: first the client and its tests, then the shortcut and the recording, then the window. Each slice is a pull request in the project's usual way (the Notetaker's decision 7), and like the Notetaker's it is merged to `main` once the owner has run a build that holds it (the Notetaker's decision 13).

## Tried on an installed assistant

Before any step is built on it. Each is one small experiment, on the owner's two OpenClaws, then on Hermes.

1. **The bridge, on this Mac.** `openclaw acp` started by a test program: the opening exchange; the session list — whether the main session and the chats are there, with titles; a session loaded — how much of its history comes back; a prompt and its stream; a cancel.
2. **The answer in the chat.** A prompt into the main session with delivery asked for, the chat named: whether the answer lands in Telegram and how it reads there without the question; whether it still streams to the client; and whether the session's remembered route — where the assistant's own messages go — is the same afterwards.
3. **The server.** The same through the bridge on this Mac to the Gateway on the server: with the remote Gateway set in OpenClaw's own configuration and nothing passed, then with an address and a token passed; and the approval of this Mac on the host.
4. **A new session.** One started with a key of ours: whether it gets a title by itself, how it looks in OpenClaw's own app, and whether the assistant's cleanup would prune it.
5. **A long turn.** A prompt that makes the assistant use tools for more than two minutes; a cancel halfway; a permission request, if one comes, and its answer.
6. **The fallback, only if 1 to 5 fall short.** The Gateway's WebSocket from this Mac: the list, the history, a streamed turn with delivery.
7. **Hermes.** Over HTTP: the list with every surface's sessions; a Telegram session refused with 409; a session started through the API, continued, streamed and stopped. And on Hermes's own machine, its gateway WebSocket: a prompt into the Telegram session, the answer in Telegram and on the socket.
8. **The coding agents.** Claude Code's adapter, and Codex, OpenCode and Goose if installed: the session list with no folder given, and what comes back; a session started in the terminal and closed there, resumed; the same with the session still open in the terminal — what each side then sees and what is written to the history; a new session in a chosen folder; a permission request and its answer; what the stream says while the agent works.
9. **The helper.** A test MCP server over stdio whose tool sleeps 70, 200 and 320 s, on OpenClaw, Hermes and Claude Code: what each returns, and what the ticket looks like to each. And which program macOS asks when a helper started by an assistant reads a notes folder in Documents or iCloud Drive.
10. **The helper from the server.** With OpenClaw on the server, whether its node on this Mac can start the helper, and what the assistant then sees (decision 11).
11. **The MCP version.** The specification of 2026-07-28 drops the opening handshake that the 2025 revisions and the clients read here still use; the helper is written to the 2025-11-25 revision, and each client is tried against it.
12. **The hook, the memory folder, the skill.** A call to `/hooks/agent` with the hook token; a file with a unique word under `memory/speechtext/` and the assistant's search for it; one spec-plain `SKILL.md` installed for all three.

## How it is tested

**Unit tests, in SpeechTextCore.** The protocol's client over recorded exchanges from the real programs: the opening, the list, a session loaded, a streamed answer, a cancel, a permission request, a program that dies halfway. Hermes's requests pinned the way the chat clients' bodies are, and its stream's reader over recorded streams. Which session is current after each thing the user can do; what the list shows and hides; the record of what was said — what goes in, what a cleared History and a disconnected assistant take out; the MCP messages and each tool over a temporary notes folder; the skill file checked against the format's rules and against the note's contract.

**A stand-in assistant** — the protocol's client driven over pipes inside the test by a scripted peer, and canned HTTP answers in Hermes's shape — carries the replay tests: a spoken message into the current session, a session picked and continued, a new one started, a Hermes session that refuses, an answer cut off halfway, a permission asked and denied. Each asserts that nothing was pasted anywhere, that what was written to disk of the conversation is what *Keeping the conversations* allows and no more, and that a failed message is still there to send again. A dictation and an edit are replayed beside them, asserting that nothing reaches the assistant. Which press of which shortcut goes to the assistant, to a dictation or to a call's Ask is a table in SpeechTextCore, as the dictation shortcuts' is, and the replays assert over it.

**The helper's** handling of messages is in SpeechTextCore and is tested there over pipes, with no app and no assistant; the built helper is run as a process only in the e2e run.

**By hand,** against the installed assistants: the experiments above become the checklist, once per release of this feature and again when an assistant's version moves, since the vendor watch cannot read these projects' behaviour.

## Deliberately excluded

- An assistant of our own: an agent loop, tools, a planner, or a memory it answers from.
- Sending dictations or selections through the assistant (decision 12).
- An assistant that keeps no sessions of its own, since SpeechText would then be the only keeper of the conversation.
- A copy of whole sessions on this Mac; only what was said through SpeechText is kept.
- Open WebUI (decision 21).
- Bundling an assistant's command-line program, or handling an assistant's sign-in.
- An MCP *client* that calls tools on the user's behalf.
- A listener on a port.
- Chat channels of our own (Telegram, Slack, …); they are the assistant's.
- Posting the user's spoken words into a chat as a message of theirs; only the assistant's answer can appear there.
- Syncing the notes folder to another machine.
- A wake word; macOS offers no public API, and a shortcut does the job.
- Voice into a call.

## Sources

Read between 2026-11-25 and 2026-11-27.

- OpenClaw, `openclaw/openclaw` at `4cb16b3`, `115f229` and `8aace0e`: `docs/concepts/session.md` and `main-session.md`, `docs/cli/acp.md`, `docs/cli/agent.md`, `docs/gateway/clients.md`, `docs/gateway/external-apps.md`, `docs/gateway/protocol/` (session control, operator methods, auth), `docs/gateway/openai-http-api.md`, `docs/gateway/remote.md`, `docs/automation/cron-jobs/webhooks.md`, `docs/cli/mcp/transports.md` and `serve.md`, `docs/tools/skills.md`, `docs/concepts/memory.md` with `memory-provenance.md`, `docs/nodes/mcp-and-skills.md`, `docs/platforms/mac/voicewake.md`; `src/acp/translator.ts` and `translator.prompt-stream.ts`, `src/gateway/server-methods/chat-origin-routing.ts`, `src/gateway/agent-turn/agent-delivery-phase.ts`, `src/gateway/openai-compatible-agent-run.ts`, `src/gateway/hooks.ts`, `src/security/external-content.ts`, `src/routing/session-key.ts`, `packages/gateway-protocol/src/schema/`.
- Hermes Agent, `NousResearch/hermes-agent` at `fd482f8`, `04be1bc` and `b4db484`: `website/docs/user-guide/features/api-server.md`, `website/docs/developer-guide/session-storage.md`, `features/memory.md`, `features/skills.md`, `reference/mcp-config-reference.md`; `gateway/platforms/api_server.py`, `gateway/platforms/webhook.py`, `gateway/session_ingress.py`, `persistence/sqlite/authority/_binding_api.py`, `acp_adapter/`.
- The Agent Client Protocol, `agentclientprotocol/agent-client-protocol` at `927e318` (`schema/v1/meta.json`, `docs/protocol/v1/transports.mdx`), its registry's daily protocol matrix, and `agentclientprotocol/claude-agent-acp` v0.113.0.
- The other assistants: Claude Code's [sessions](https://code.claude.com/docs/en/agent-sdk/sessions), CLI and [skills](https://code.claude.com/docs/en/skills) pages; `openai/codex`, `anomalyco/opencode`, `aaif-goose/goose` and `open-webui/open-webui` at their `main` on 2026-11-26.
- The Model Context Protocol specification, `modelcontextprotocol/modelcontextprotocol` at `2bbace5` (revisions 2025-11-25 and 2026-07-28), and `modelcontextprotocol/swift-sdk` 0.12.1.
- The Agent Skills format, [agentskills.io/specification](https://agentskills.io/specification).
