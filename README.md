# AgentX

A native macOS command center for Claude: your regular Claude chats (synced with the Claude app on your phone), Claude Code sessions you can run, approve and continue from your phone, ChatGPT in the same chats as Claude, a Mac assistant with a ⌥Space launcher, search over your own files and notes, a system dashboard, GitHub, automations and desktop widgets. Powered by the Claude Agent SDK, using the Claude Code login on this Mac.

## Install it, and keep developing

There are two copies of AgentX, and they run side by side:

| | **AgentX** (installed) | **AgentX Dev** |
|---|---|---|
| Build it with | `scripts/install.sh` | `scripts/run-dev.sh` |
| Built from | a committed state (HEAD, or `--ref <tag>`), in a temporary git worktree | your working copy, edits included |
| Lives in | `/Applications/AgentX.app` | `build/AgentX Dev.app` |
| agent-core | embedded in the app bundle (production dependencies only) | runs from `agent-core/` in the repo |
| Data | `~/Library/Application Support/AgentX` | `~/Library/Application Support/AgentX Dev` |
| Hotkey, links | ⌥Space, `agentx://` | ⌃⌥Space, `agentx-dev://` |
| Automations | as you set them | paused by default, so nothing runs twice |

```bash
scripts/install.sh            # build HEAD, check it, install to /Applications, relaunch
```

```bash
scripts/install.sh --rollback # put the previous version back
```

`install.sh` refuses to build uncommitted changes (use `--allow-dirty` to test the script itself, or `--build-only` to check a build without installing). It runs `npm ci --omit=dev --ignore-scripts` and `npm audit` on agent-core, checks that the Claude Code engine is signed by Anthropic, builds with `Config/Stable.xcconfig`, and keeps the old app for `--rollback`.

**Signing (one-time, recommended):** builds are ad-hoc signed by default, so macOS forgets permissions like Accessibility and Screen Recording after every rebuild. Add your Apple ID in Xcode → Settings → Accounts (free), then copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and put your team id in it.

## Run the Dev copy

```bash
scripts/run-dev.sh
```

That generates the Xcode project, builds an optimized (Release) **AgentX Dev** and its widgets with `xcodebuild`, puts it at `build/AgentX Dev.app`, and opens it. Use `scripts/run-dev.sh --debug` for a Debug build to attach the debugger to. To work in Xcode instead (it builds AgentX Dev too):

```bash
xcodegen generate && open AgentX.xcodeproj
```

The first time, Xcode asks you to trust SwiftTerm's build plugin. Click **Trust & Enable**. `swift build --package-path AgentXKit` still builds and tests all the app code quickly, but without the widgets.

**Requirements:** macOS 26+, Xcode, XcodeGen (`brew install xcodegen`), Node 22.18+, and `npm ci` in `agent-core/`. You also need a Claude Code login: in AgentX, use **Sign In…**, then type `/login`.

## Security

AgentX lets Claude read your mail, calendar, notes and files and act on your Mac, so it treats everything Claude *reads* as possibly hostile. [SECURITY.md](SECURITY.md) has the threat model. In short:

- **Untrusted content.** Once a conversation has read a web page, email, note, calendar invite, clipboard or a file outside your projects, anything that could send data out (fetching a URL, opening a link, the clipboard) asks first, and "Always allow" isn't offered for sending or deleting. Scheduled runs start that way.
- **Protected files.** The assistant, tasks and automations can never read or change credentials, keys, cookies, the Keychain or browser profiles, even through a symlink or a shell command.
- **Stop everything** (menu bar, ⌃⌥⌘.) interrupts every session, denies what's waiting and pauses automations.
- **Activity log** (Settings → Activity): every action that changed something, every approval and every security decision, kept 30 days.
- Links that do something (`agentx://run/…`) need a secret token, so web pages can't trigger them. The app talks to agent-core only over pipes and opens no ports. The installed app runs only its own embedded, signed agent-core, and checks Anthropic's signature on the Claude Code engine before using it.

## How it fits together

```
AgentX.app (SwiftUI)  ── JSON lines over stdin/stdout ──  agent-core (Node + @anthropic-ai/claude-agent-sdk)  ─┬─  Claude Code
                                                                                                               └─  Codex (ChatGPT, if you connect it)
```

| Path | What |
|---|---|
| `AgentXKit/Sources/AgentXKit/App` | Scenes (window, menu bar, settings), dashboard, `AppModel` |
| `AgentXKit/Sources/AgentXKit/Home` | The home screen: where the bubbles are, what they say, and how one opens into its page |
| `AgentXKit/Sources/AgentXKit/Island` | The island around the camera: its window, its pages, what's playing, meetings, the file shelf, brightness, the volume and brightness keys, and each app's sound |
| `NowPlayingHelper` | A small library that reads what's playing. macOS only tells its own programs, so AgentX runs it inside one of them |
| `AgentXKit/Sources/AgentXKit/Claude` | Chats section: Mac conversations and claude.ai (web view, chat-only) |
| `AgentXKit/Sources/AgentXKit/ChatGPT` | Your ChatGPT account, finding and checking Codex, what's shared when you switch in a chat |
| `AgentXKit/Sources/AgentXKit/Library` | The search index over your files, notes and conversations |
| `AgentXKit/Sources/AgentXKit/Sessions` | Session list, conversation view, tool cards, approvals, phone sync |
| `AgentXKit/Sources/AgentXKit/Core` | `AgentClient` (RPC to the sidecar), transcript parsing, models, `AppChannel` (installed vs Dev) |
| `AgentXKit/Sources/AgentXKit/Security` | Path guard, activity log, kill switch, link tokens, signature checks, Settings → Security |
| `agent-core/src` | Sidecar: `sessions.ts` (query / resume / approvals), `policy.ts` (security policy), `codex.ts` and `codexSession.ts` (ChatGPT), `rpc.ts` (wire format) |
| `Config/` | `Base`, `Dev` and `Stable` build settings; your git-ignored `Local.xcconfig` for signing |
| `App/` | Thin Xcode app target, Info.plist, entitlements |
| `Widgets/` | WidgetKit extension (Claude, Mac Vitals, GitHub Activity) |
| `AgentXKit/Sources/AgentXShared` | The widget snapshot format, shared by the app and the widgets |
| `project.yml` | XcodeGen spec (the `.xcodeproj` is generated, not committed) |

### Home

AgentX opens on its home screen: six bubbles that float in the window, one per section. Click one and it opens into its page; the **Home** button (⌘0) takes you back. ⌘1 to ⌘6 open **Sessions**, **Chats**, **GitHub**, **System**, **Dashboard** and **Automations** from anywhere. Each page glows in its bubble's colour: Sessions blue, Chats orange, GitHub purple, System green, Dashboard pink, Automations teal.

A bubble shows only its name while all is quiet. When something is going on, it says so, with a ring around it:

| Bubble | Says |
|---|---|
| Sessions, Chats | Work in AgentX, and for Sessions in other apps too: "1 needs you" (an approval or a question), "2 working", or how far a long task is ("3 of 12 done") |
| GitHub | Pull requests to review, or your checks that are failing |
| System | Only trouble: running hot, low on memory, a nearly full disk, a low battery, or a CPU that stays busy |
| Dashboard | A plan limit that's 80% used |
| Automations | The one that's running |

The bubbles, the rings and the opening are moved by macOS itself (Core Animation), so they stay smooth while a page is being built. They rest while you're working in another app, and with **Reduce Motion** on.

### The island

A small island sits around the camera at the top of your screen, over every app. **Point at it and it opens**; move away and it closes. While all is quiet you only see the camera. When something is going on it shows a little on each side of it: the cover and moving bars for music, a ring for Claude at work, an orange hand when something needs you, the minutes until your next meeting. When several things go on at once, what comes first stays beside the camera and each of the others gets a round bubble next to it, as on an iPhone: the video in the middle, say, and Claude's ring in a bubble. Point at a bubble to open that one. When Claude finishes or needs you while you're in another app, or a meeting is about to start, it grows for a moment to say so.

Each page glows in its own light from below: music in its cover's colours, Claude warm, your calendar green, files violet, sound blue. The top stays black, so it's still one with the camera. While something's going on, a faint edge of that light shows around it when it's closed too. The menu bar's panel has the same look and glows in whatever light the island has right now.

Claude counts wherever it works on this Mac: in AgentX, in the Claude app, in a terminal or in an editor. A click on something that runs in another app opens that app.

| Page | What's on it |
|---|---|
| **Now Playing** | Whatever plays on this Mac, in any app or browser: cover, title, a bar you can drag, play and pause, next and previous. Where the player has no next one (most videos on a website), those two buttons skip some seconds instead |
| **Claude** | What needs your OK (with Allow and Deny when all of the request fits), what's running and how far along it is, your plan's limits, and buttons to ask, start a chat or a session, or stop everything. **You can answer Claude right here** |
| **Calendar** | Your next meeting, how long until it starts, a **Join** button if it's a video call, and the rest of the next day |
| **Files** | A shelf for files you're moving around |
| **Sound and Display** | Brightness of the screen and the keyboard, the volume, where sound plays, and **a volume and an output for each app** |

**The page you clicked.** Move away and the island closes. Point at it again within two minutes and you're back on the page you clicked last, not on whatever is going on. The file shelf waits for you instead: click its button and it stays open while you fetch a file, for 20 seconds after you've left. In Settings → Island you can have any page stay until you close it (with its button, or the small arrow at the bottom), or none. While a page is open, Claude's button turns into its ring when it works, and moving bars show that music plays. What the island has to say comes on a line under a page that stays.

**Answering Claude.** When a session or chat finishes while you're in another app, what Claude said stays on the Claude page with a field under it. Type your answer, or press the microphone and say it: the words go into the field, so you can read them before you send. Claude's questions can be answered there too. It goes on in the same conversation. While you type, the island stays open and the app you were in stays in front; Esc or a click elsewhere closes it, and what you'd written is still there next time. Claude's work in other apps can only be answered in those apps.

**The file shelf.** Drag files up to the camera and the island opens with two places to drop them. **Keep here** puts them on the shelf until you drag them out again, one at a time or all together. **Ask Claude** starts a new chat with them attached. The shelf only remembers where your files are, so they stay in their folder, and a file you take off the shelf isn't deleted. Dragging one to a folder on the same disk moves it, as in Finder; hold ⌥ to copy. Pictures from a web page, mail attachments and fresh screenshots have no lasting place of their own, so the shelf keeps a copy of those.

**Your next meeting.** Press **Show My Calendar** once and macOS asks whether AgentX may read it. The countdown starts 10 minutes before (or 5, 15, 30, 60, or never). **Join** appears for links to Zoom, Google Meet, Teams, Webex, FaceTime, Slack huddles, Whereby, Jitsi, GoTo and Chime.

**Volume and brightness keys.** Press them and the level shows beside the camera for a moment, in place of macOS's own bubble. Point at it for the sliders. The keys work as they always did: ⇧⌥ for small steps, ⌥ to open Settings. What AgentX can't change (a display with its own volume buttons, say) stays with macOS, and so do play, pause and all other keys. Catching these keys needs Accessibility. AgentX asks macOS only for special keys like these, so it never gets what you type. Without that permission, or with this switched off in Settings → Island, macOS shows its bubble as before.

**Each app's sound.** The ring around an app is its volume. Drag up on it for louder, down for quieter, or click it to mute only that app. The small button on the ring chooses where it plays: Chrome on your Bluetooth headphones, say, while Safari stays on the speakers. Any output macOS lists works, wired headphones too, and AgentX remembers it for the next time. If that output isn't connected, the app plays wherever the Mac does. The first change makes macOS ask whether AgentX may record system audio, because taking an app's sound is how its volume can change. AgentX only passes the sound on, and keeps nothing. If AgentX quits, every app plays as it did before.

**Settings → Island** changes nearly everything: which pages and controls there are and their order, hover or click, how long it waits, which pages stay open, what shows while it's closed, how it looks (Glow, plain Black, or Glass you can see through), three sizes, which display, and full-screen apps. macOS gives the camera's size only roughly, so you can also add a little height and width until the island fits yours exactly. On a display without a camera it hangs from the top edge, and hides while it has nothing to show.

Use one island and one volume mixer at a time. If another app (such as Vorssaint) also has them, turn its island and its app volumes off: two islands cover each other, and two mixers can double the sound. AgentX Dev hides its island while the installed AgentX shows one.

macOS has no public way to read what's playing in other apps, or to set the brightness, so these use the system libraries behind Control Center. A macOS update could change them; then that part goes missing and the rest keeps working.

### Chats: on this Mac, or claude.ai

The **Chats** section is the one place to talk to Claude. A switch at the top picks the side, and AgentX remembers the last one you used. **New Chat** (⇧⌘N) starts a chat on that side.

| | **On this Mac** | **claude.ai** |
|---|---|---|
| What it is | Claude Code with AgentX's Mac tools | claude.ai itself, in a web view |
| Can act on your Mac | Yes (see the table below) | No: it runs in Anthropic's cloud |
| History | Saved on your Mac as Claude Code sessions | Your claude.ai account, synced with the Claude app on your phone |
| Approvals and security policy | Yes | Handled by claude.ai |
| Also reachable from | ⌥Space launcher | Your phone and the web |

The two histories stay separate: claude.ai's conversations aren't available to apps, and AgentX doesn't use unofficial claude.ai APIs. Instead, you carry a chat across:

- **Continue on Mac** (claude.ai side): brings the chat, or just the text you selected in it, into a new conversation on this Mac, where Claude can use your Mac. It lands in the message box, and nothing is sent until you press Send. The text is read from the page you're looking at; nothing is fetched. Because a chat can quote web pages or files, that conversation starts as having read untrusted content (see [SECURITY.md](SECURITY.md)).
- **Continue in claude.ai** (⋯ menu of a Mac conversation): copies the conversation as Markdown and opens a new claude.ai chat to paste it into.
- **Delete** a Mac conversation with right-click → **Move to Trash…**, the Delete key, or the ⋯ menu. Its Claude Code transcript goes to the Trash, so you can put it back. Delete claude.ai chats in claude.ai's own menu.
- **Continue on phone** works for Mac conversations too (see [On your phone](#on-your-phone)). It's the same conversation in the same process, so from your phone Claude can still use your calendar, files and the other Mac tools, with the same rules and approvals.

On the claude.ai side, a chat you send from your phone appears here; ⌘R pulls it in right away. AgentX only hosts the page. Apart from Continue on Mac, which reads the text on screen when you ask, it doesn't read or automate it. It keeps the side chat-only by hiding claude.ai's Code links, and it sends any Code page to Sessions. Old `agentx://chats` and `agentx://assistant` links open the matching side.

To sign in, enter your email in the email field. Google doesn't allow its sign-in button inside apps, but a Google account can sign in with its email address: Claude sends a code or link. If you get a link, use **More › Open a Sign-in Link…** to open it inside AgentX. You only need to sign in once.

### Claude and ChatGPT in one chat

Connect a ChatGPT plan in **Settings → Account** and ChatGPT answers in the same chats as Claude, with one list and one message box. It runs through [Codex](https://github.com/openai/codex), OpenAI's own program (`npm install -g @openai/codex`), with your ChatGPT sign-in. Tested on ChatGPT Go. AgentX doesn't read or automate chatgpt.com.

**AgentX picks for a new chat.** While you type, the switch under the box moves to the better one and says why, and a click on it is your own pick. If you press Return before it has settled, the message waits for it, usually about a second. The first rule that fits decides:

| If the question… | It goes to |
|---|---|
| is about you, your Mac, files, calendar, mail or Library | Claude |
| asks for a picture | ChatGPT (Claude can't make them) |
| isn't clear | Claude |
| is general, while Claude's limit is used up | ChatGPT |
| is about a subject you usually pick one for | your usual pick |
| is code, long writing or careful work | Claude |
| is an everyday question | Claude, or ChatGPT once 80% of Claude's 5-hour limit is used |

**The model matches the question.** A quick general question starts with Haiku, a hard one with Opus at high effort, and the rest with your usual model. The line next to the switch says so ("Quick question: Haiku 5.5"). Anything about you or your Mac keeps your usual model, and a chat that began with Haiku moves up to it when a follow-up takes more work or gets personal.

**It learns from what you change.** AgentX can't tell how good an answer was, but it sees when you change its choice. Pick the other assistant, or a stronger or lighter model, for the same subject in two chats (cooking, code, travel…) and that's where it starts next time. Changing it back undoes it. It keeps a count for each subject on your Mac, never a question, and it can't learn to send personal questions to ChatGPT.

**When Claude's limit runs out** in the middle of a chat, ChatGPT answers the question instead, if it isn't personal, ChatGPT has already seen the rest of the chat, and nothing from your screen goes along. Otherwise AgentX offers the switch and you decide.

Apple's on-device model does the sorting, so choosing uses no plan and nothing leaves your Mac for it. **Settings → Assistant** turns each part off, changes who gets everyday questions, changes the 80%, and lists what it learned, with a way to forget it.

`scripts/eval.sh chats` measures it on invented questions. The right one answers 207 of 210, and none of the 92 personal ones go to ChatGPT. How much work a question takes is judged right for 81 of 105, and no hard one is taken for quick.

**Switch in the middle of a chat** with the same switch. The other assistant gets what it missed as text: your messages and the answers, never the thinking or what tools returned. A card shows exactly that text before you send, and you can leave it out. AgentX points out when the other one is the better choice. Apart from the limit above, only you switch.

| | Claude | ChatGPT |
|---|---|---|
| Your Mac, files, Library, memories | Yes | No |
| Makes pictures | No | Yes |
| Searches the web | Yes | Yes |
| Long tasks, phone sync, Terminal | Yes | No |
| Kept in | a Claude Code session | AgentX's data folder, on this Mac |

### Skills and commands

Type `/` in a chat or session, or click the wand under the message field, and pick one: ↑ ↓ to move, Return or Tab to take it, Esc to close. Type more letters to search by name or by what it does. Then add what it should work on ("/pdf put these two together") and send. The list has:

- your own skills (`~/.claude/skills`), those from your plugins, and the ones turned on in your claude.ai account
- the project's (`.claude/skills` and `.claude/commands`), in its sessions
- Claude Code's commands that make sense in a chat, like `/context`, `/compact` and `/code-review`

It's read again each time you open it, so a new skill is there right away. Skills are Claude's: ChatGPT can't run them.

### Sessions

- **Less asking:** a new session starts in **Auto**, like Claude Code itself. Claude checks each step on its own and stops the risky ones, so you're asked much less. Choose another start in Settings → General → Sessions, or change it under the message field at any time. Models without Auto start in Ask, and so do sessions started by a Shortcut, because their text can come from somewhere else.
- **Continuing** a session keeps the mode it was last in, here or in another app. If nothing was checked at all there (`bypassPermissions`), it goes on in Ask.
- **Rename and archive:** right-click a session, or use its ⋯ menu. Archived ones are at the bottom of the list, and a new message brings one back. Titles and archives are Claude Code's own, so other apps see them too.
- **Background tasks:** a command or helper Claude leaves running gets its own row in the chat when it ends, with how long it took, or **Failed**. Click it for the command and what it printed. The stack button at the top of the chat lists them all for the part you have loaded, with the ones still running. Claude Code keeps what they printed only until your Mac restarts.
- Chats on this Mac are in Chats, not in this list.

### Files and pictures

Drop files, folders or pictures on a chat, paste them with ⌘V, or click the paperclip. Claude reads what you attach without asking, wherever it is on your Mac, and nothing next to it. In a chat on this Mac, a file from outside your projects or a picture counts as outside content, so Claude asks before anything that could send data out. Attachments go to Claude, not to ChatGPT.

In a session, type `@` to find a file or folder of the project by name. Git's own list is used, so files the project ignores stay out.

### Preview

A session has a **Preview** tab for the website you're working on: a site running on this Mac (`localhost:5173`) or an HTML file in the project. It lists the addresses your session's servers printed and the project's own pages, and you can type any other. The message box stays below, so you can look at the page while you say what to change. You can also see it at phone or tablet width, read its console, and open it in your own browser.

Claude uses the same page. It can open it, look at a picture of it, read it with its console, click and fill in fields, so it can check its work before it says it's done. None of that asks first, because the preview shows only this Mac's sites and the project's files. A link to any other site opens in your browser when you click it, and doesn't when Claude does.

The page has its own cookies, gone once it closes. While you're using a site in the preview, its session stays open even when idle, because Claude Code runs the server. The preview is for web pages: it can't show a Mac or iPhone app.

### Models

The menu under the message field has the model, how hard it thinks, and Ultracode for sessions. The newest of each kind come first and older ones are under **Older Models**. "(default)" marks the one Anthropic recommends for your plan, which a new chat gets unless you or your Claude Code settings name another. A chat you continue keeps the model it had.

**New Claude models** come with a new Claude Code engine, not with the Claude Code you may have in your terminal. To update it, set the newest version and build again:

```bash
npm install --prefix agent-core --save-exact --ignore-scripts @anthropic-ai/claude-agent-sdk@latest
```

Run the tests, commit, then `scripts/install.sh`.

### Context and plan limits

The end of the row under the message field shows how full the chat is and how much of your plan is used, such as "Context 14% · Plan 61%". Click it for the details: what takes up the room, each plan limit with its reset time, and **Sum Up Now**. That runs Claude Code's `/compact`: Claude replaces the chat so far with a summary and goes on from that. It also happens by itself when a chat is nearly full. A chat that was summed up opens at the summary, with **Show Earlier Messages** for the rest.

The count comes from Claude Code (`getContextUsage`) and costs nothing. For a chat that isn't running, it's worked out from the last answer.

### On your phone

Everything here goes through Claude Code's own **Remote Control**, and appears in the Claude app on your phone under **Code**. It needs a Pro or higher plan and doesn't work with API keys.

- **One chat:** click the phone at the top of a session or Mac chat. It's the same session, still running in AgentX: messages from your phone show up here and the other way round, and an approval can be answered in either place.
- **All of them:** Settings → Phone → **Show on your phone**. A chat goes there once you've used it in AgentX. The five you used last stay reachable while AgentX is open, at about 300 MB of memory each.
- **New sessions from your phone:** Settings → Phone → **Add Folder**. Claude Code waits in that folder (`claude remote-control`), and the Claude app can start a session there. The first time, it asks whether that's OK in the window that opens.

Your Mac has to be awake with AgentX open. While a chat is on your phone, Anthropic also stores a copy of it, so your devices show the same. Switching it on for a running chat uses a part of the Agent SDK that isn't documented yet, so an engine update could change it.

### Mac tools and the launcher

Conversations **on this Mac** (in Chats) and the **⌥Space launcher** talk to Claude with Mac tools:

| Area | What it can do |
|---|---|
| Calendar | List events, create events |
| Reminders | List, create, complete reminders |
| Files | Spotlight search, show in Finder, move or rename, move to Trash |
| Apps | List open apps, open apps, files or URLs, quit apps |
| Shortcuts | List and run your Shortcuts |
| Settings | Dark mode, volume |
| Clipboard | Read and copy |
| Mail | Read recent mail, draft or send |
| Notes | Search and create notes |
| Messages | Send an iMessage |
| Other apps | Read an app's window, click, type and choose menu commands, once you allow that app in that chat |

Each tool is defined once in Swift (`AgentXKit/Sources/AgentXKit/MacTools`), with its parameters and a risk tier. AgentX sends the list to agent-core, which exposes it to Claude as an in-process MCP server (`mcp__agentx__*`) and hands each call back to the app. That way, macOS permission prompts name AgentX. Reading and creating run straight away and show up as cards in the chat. Sending, deleting, moving, quitting, running Shortcuts and reading the clipboard always ask first. **Settings › Assistant** lists every tool and its tier. AppleScript tools pass your text as arguments, never as script code.

#### Other apps

For something no other tool covers ("add these three rows in Numbers", "start a timer in Clock"), Claude can ask to use the app itself. You allow **one app at a time, for that chat only**. A line above the message box says which apps Claude can use, with **Stop**. It ends with the chat, with **Stop**, or with Stop Everything.

- **In the background.** Claude reads the window and presses its buttons through Accessibility, so what you're doing stays in front. A few apps only take a real click or key press. Then the app comes forward for a moment, and what you were using comes back.
- **It asks again when it matters:** before a button or menu command that sends, deletes, pays or signs in, before answering a question the app asks, before Return where it could send what's written, before pasting, and before a button without a name. The card names the button and shows what's written in the field with the cursor.
- **Browsers are only read**, not clicked or typed in.
- **Never:** password fields, password managers, System Settings, terminals, code editors, Script Editor, Shortcuts, Finder (Claude has its own file tools), remote desktops, and the Claude and ChatGPT apps.
- Needs Accessibility, and Screen Recording to see a picture of the window (Settings → Assistant). Only chats you're in have these tools, not automations.
- AgentX recognises risky words in English. On a Mac set to another language, it asks before every named button.

`scripts/test-other-apps.sh` builds a small test app and uses it the way Claude would.

In the launcher, type a question, or `/code <project> <task>` to start a coding session in a recent project. It opens empty each time; earlier launcher conversations are in **Chats › On this Mac**. The shortcut can be changed in **Settings › General**.

### Memory

Tell the assistant "remember that I prefer short replies" (or it notices something lasting) and it saves a note: one Markdown file per memory in `~/Library/Application Support/AgentX/Memory/`, plus a `MEMORY.md` index. Mac conversations and automations get the notes in their instructions; coding sessions keep Claude Code's own CLAUDE.md memory.

- **Settings → Memory**: search, read, edit, add and delete memories. New ones Claude saved are marked **New** until you've looked. **Use memory** off means Claude neither sees nor saves them.
- Edit the files yourself if you like; AgentX picks up the changes. Deleting moves a file to `Memory/.trash`.
- Claude won't save passwords, keys, card or ID numbers (they're refused), and in a conversation that has read web pages or email, saving a memory asks you first.

### Library

Turn it on in **Settings → Library** and choose folders, Apple Notes or your conversations with Claude. AgentX keeps a search index of them on this Mac, and finds passages by their words and by what they mean, using Apple's on-device models.

- **In the launcher:** ask a question, and it's answered on your Mac with the passage it came from. If the Library doesn't have the answer, the question goes to Claude.
- **For Claude:** `library_search` gives Claude the passages that fit, not whole files. ChatGPT never gets any.
- PDFs, Word, RTF, OpenDocument, web pages, text and Markdown are read. Scans and pictures aren't. Passages that look like passwords, keys or card numbers are left out.

`scripts/eval.sh library` measures it on 61 invented questions hidden among about 1,500 passages of public documentation. The launcher answers 32 of the 55 that have an answer (all 12 about exact names and codes, and 20 of the 43 asked in other words), gets 3 wrong, and makes up none of the 6 without one.

### What's on your screen

When you press ⌥Space, AgentX looks at the app you were using: its window or document, your selected text (never a password field), the browser tab (Safari, Chrome, Edge, Brave, Arc, Vivaldi), or what's selected in Finder. Each shows as a chip under the launcher's field: click one to see exactly what it sends, or ✕ to leave it out. It goes with your message only when you ask about it ("summarize this", "what does this page say", "the selected text") or start from the **Ask** button; "what's my latest email?" goes on its own. In the conversation, your message notes what was shared ("Shared from Chrome: selected text …"). So "summarize this" or "reply to this" just works.

- Chrome and other Chromium browsers don't share selected text through Accessibility, so for them AgentX presses ⌘C in that app and puts your clipboard back right after. It never does this in password fields, Finder or password managers, and you can turn it off in Settings.
- **Look at Window** attaches a picture of that app's window to your next message, only when you click it. Claude can also ask to look (`screen_look`), and you approve each time.
- In a conversation, Claude can check what you're working on with `context_now`. Neither tool is available to scheduled runs.
- Screen context counts as untrusted content: a conversation that gets it asks before anything that could send data out.
- **Settings → Assistant → What's on your screen** chooses: include it, show it but include only when you click, or don't look. It also shows the two macOS permissions this uses, Accessibility (window titles and selections) and Screen Recording (pictures), and **Permissions** covers each browser and Finder.

### Launcher and pointer

- **Search like Spotlight:** as you type, the launcher shows the one thing you most likely mean: an app ("open safari", "quit mail"), a System Settings page, a sum ("12*4.5"), a web address, or a short list of apps and files when you're searching (Spotlight's index of your home folder). Return does it (or ⌘1–⌘9 for a row); ⌘Return sends what you typed to Claude instead. It looks like Spotlight: a floating search bar, with a panel under it only when there's something to show. Commands and questions show a single row; which engine handles them doesn't matter, and isn't shown.
- **Commands on this Mac, without Claude:** "add lunch with Enda tomorrow at 1", "remind me to call mum at 6", "volume 30", "dark mode", "what's on tomorrow". Apple's on-device model (Apple Intelligence) works out what you mean, macOS reads the date, and AgentX's own Mac tools do it, so nothing goes to Claude or uses your plan. Adding something, quitting an app or running a Shortcut waits for Return. Spoken commands work the same way. Needs Apple Intelligence turned on; questions and anything else go to Claude.
- **More commands on this Mac:** "latest PDF in downloads", "screenshots from this week", "invoice pdf" (straight from Spotlight, newest first, no AI; macOS asks once before AgentX can see your Desktop, Documents or Downloads folder), "email Enda saying I'll be 10 minutes late" (opens a Mail draft), "text mum I'm on my way" (asks before sending), "open safari new window", "new tab in chrome" (⌘N/⌘T in that app), "where's the share button?" (points at it, reading the window with Vision for web pages), and "add this to my calendar" with text selected. Names are looked up in Contacts.
- **After an answer** the launcher keeps working normally: apps, commands and files are still handled on your Mac, and only a question goes on to Claude as a follow-up.
- **Selected text, on this Mac:** the Ask button's Summarize, Explain, Fix the Writing, Make It Shorter, Reply and Translate are done by Apple's on-device model and Apple's Translation, as are questions you type about a selection. A question about the window in front ("what does this error say?") reads the window's text with Vision and answers here too. Each answer has Copy, Replace Selection and Read Aloud, plus **Ask Claude** if you want more.
- **Elsewhere without Claude:** new Mac conversations get short titles written on your Mac, the Today card sums up your day in a line, and Automations can run a **Briefing on this Mac** (your calendar, what's due and unread mail, written by Apple Intelligence and shown as a notification). Settings → Assistant counts what the launcher did on your Mac and what went to Claude.
- **Talk instead of typing:** hold the launcher shortcut, speak, and let go to send (or click the microphone). Speech is recognized on your Mac; only the words go to Claude. What's on screen goes along only when you ask about it ("summarize this"). Turn on **Read answers aloud** in Settings to hear replies.
- **Select text, then click Ask:** select text in any app and a small **Ask** button appears by the pointer. It opens the launcher right there with your selection and quick actions: Explain, Summarize, Fix the Writing, Make It Shorter, Reply.
- **Use the answer:** under an answer, **Copy** it, **Replace Selection** (pastes it over the text you selected, in that app), or **Read Aloud**.
- **Connected tools:** your claude.ai connectors (Google Calendar, Gmail, Drive…) work in Mac conversations too. Tools that only read run without asking; ones that send, create or delete ask first (Settings → Security).
- **Claude points at things:** ask "where's the export button?" and AgentX moves a pointer onto it and rings it (`screen_point`). It finds things by their label through Accessibility, or by a spot in a picture of the window for web pages. It never clicks.
- **Settings → Assistant → Launcher and pointer** sets where the launcher opens (the middle of the screen or next to the pointer) and turns each of these on or off.

### Reach it from anywhere

- **Siri, Shortcuts and Spotlight:** AgentX's actions are in the Shortcuts app and in Spotlight, and Siri knows these phrases: "Ask AgentX", "Run Morning brief in AgentX" (any automation), "Ask Claude in AgentX", "Open AgentX", "Stop everything in AgentX".
  - **Ask AgentX** does a request as if you'd typed it in the launcher and pressed Return: on your Mac when it can, Claude when it needs to.
  - **Get an Answer from Claude** returns the answer as text, for Shortcuts that use it. Text from a Shortcut counts as untrusted, so sending data out asks first.
  - The others: **Open the AgentX Launcher**, **Run Automation**, **Start a Coding Session**, **Open AgentX** and **Stop Everything**.
- **Right-click → Services** in any app:
  - **Ask AgentX** opens the launcher with the selected text and the quick actions.
  - **Summarize with AgentX** summarizes on your Mac.
  - **Ask AgentX About These Files** works in Finder.
- **Control Center** (Edit Controls → AgentX): **Ask AgentX**, **Run Automation** (you pick which), **Approvals** (how many are waiting) and **Stop Everything**. They can go in the menu bar too.
- **Links:** `agentx://launcher?q=…` opens the launcher over the app you're in, with the text typed in (never sent). Links that do something (`agentx://run/<id>`, `agentx://stop`) need AgentX's secret token, which only its own widgets and controls have.

### Plan usage and widgets

AgentX shows your Claude plan's usage (the 5-hour session window, the weekly limit, and when each resets) on the dashboard and in the menu bar. The numbers come from the Agent SDK's usage call, the same data as `/usage`. It refreshes every 10 minutes and shortly after each Claude reply. Automations skip their runs when usage reaches 90%.

**Desktop widgets** (right-click the desktop, choose **Edit Widgets**, and search for AgentX):

| Widget | Shows |
|---|---|
| Claude | Plan usage, what's running, and approvals waiting for you |
| Mac Vitals | CPU, memory, disk and battery |
| GitHub Activity | Your contribution calendar and streak |

The widgets read a snapshot that AgentX writes to `~/Library/Application Support/AgentX/widget-snapshot.json` every 15 minutes and after important changes. The sandboxed extension can only read that folder. Clicking a widget opens the matching section (`agentx://dashboard`, `agentx://system`, `agentx://github`). AgentX Dev's widgets and controls use its own folder and `agentx-dev://`.

### Automations

**Automations** are tasks that run on a schedule (daily at a time, on chosen weekdays, or every few hours) or **when something happens**. Each one runs as one of these:
- the Assistant (Claude with the Mac tools)
- a coding session in a folder
- a briefing written on your Mac (no Claude)
- just a notification (no Claude)

**Triggers** (the **Starts** picker when you edit an automation):
- a file is added to a folder (optionally only names like `*.pdf`)
- a calendar event starts in N minutes
- an app opens
- the Mac wakes, or you unlock it for the first time today
- it's plugged in, or the battery drops below a level
- unread mail arrives in Mail from someone (checked every 5 minutes while Mail is open)
- your review is requested on GitHub, or checks fail on your pull request

**Check on this Mac first** (on for new triggered Claude automations): before Claude starts, Apple Intelligence reads what happened, on your Mac, and starts Claude only when it fits your condition ("Only run Claude when the email asks me to do something"), or, with no condition, when the task has something to do. It's free, nothing leaves the Mac, and events it turns down don't count toward the limits; the run history counts them in one entry a day ("3 events today didn't need Claude"). Without Apple Intelligence, Claude runs every time.

Each watcher runs only while an enabled automation needs it. Each happening fires once. An automation runs at most once every 10 minutes, and triggers start at most 20 runs a day. What set a run off (a file name, an event title, a mail subject) reaches Claude as outside data it won't take instructions from, and sending anything out asks you first.

Eight starters come turned off:

| Starter | When | What it does |
|---|---|---|
| Morning brief | Weekdays 8:00 | Today's calendar, reminders and unread mail |
| Repo check | Daily 18:00 | Uses `repos_status` to list local repos with uncommitted or unpushed work |
| Tidy Downloads | Sundays 10:00 | Proposes moves, and each one needs your OK |
| Meeting prep | 10 minutes before an event with other people (checked on your Mac) | Claude prepares you from related mail, notes and files |
| Downloads sorter | A document, picture or installer lands in Downloads (checked on your Mac) | Claude suggests where it goes; moving it asks first |
| PR review nudge | Your review is requested | A notification |
| Low battery | Below 20% on battery | A notification |
| Welcome back | First unlock of the day | A briefing written on your Mac |

How runs behave:
- The scheduler runs inside AgentX. It checks every 30 seconds and again after the Mac wakes. **Open AgentX at login** keeps it available.
- A run missed in the last 12 hours happens once on wake. Older misses are recorded as skipped.
- Unattended runs never approve risky steps. They send a notification with Allow and Deny buttons, and deny the step after 10 minutes without an answer.
- Each run ends with a short summary, shown as a notification, on the dashboard and in the run history, with its full conversation one click away.
- Runs stop after 20 minutes, and are skipped when your plan usage is at 90% or more.
- Pausing automations (or **Stop everything**) pauses triggers too.
- Automations and run history are stored in `~/Library/Application Support/AgentX/`.

### Long tasks

A **long task** is a job Claude keeps working on until it's done, such as "fix the failing tests in MyNetwork" or "sort everything in my Downloads".

To start one:
- turn on **Keep going until it's done** in New Session (permissions switch to Auto: Claude Code approves routine steps and asks before risky ones);
- or choose **Keep Going Until Done…** from any conversation's ••• menu.

While it works:
- Claude doesn't stop to report back. When a turn ends before the job is done, AgentX tells it to keep going. When it's finished (or blocked), Claude says so with a summary and you get a notification.
- It asks you only when it can't go on. Questions and approvals wait for you with no timeout, in the conversation and the menu bar.
- A banner at the top of the conversation shows the goal, progress from Claude's to-do list ("4 of 9"), working time, and Pause, Resume and Stop. The dashboard and the menu bar list tasks too.
- The Mac doesn't go to sleep on its own while a task works (the display can, and closing the lid still sleeps it).

Limits:
- **Time:** none by default. You can pick 30 minutes to 8 hours per task.
- **Your plan's 5-hour limit:** the task waits for the reset and carries on by itself.
- **Your weekly limit:** the task stops when weekly usage reaches 75%.
- **Stuck:** three turns in a row with no tool use and no progress pause it. So do three interruptions in an hour.

Quitting:
- If a task is still working, ⌘Q asks: **Keep Running in Background** (the windows close, the Dock icon hides, and AgentX stays in the menu bar), **Quit When It's Done**, or **Pause and Quit**.
- After quitting, a crash, or the engine stopping, the task carries on in the same session the next time AgentX opens.
- Logging out, restarting or shutting down doesn't ask.
- **Stop Everything** stops every task, and stopped tasks don't carry on by themselves.

Each step is in the activity log under **Long tasks**. Tasks are stored in `tasks.json` next to the automations.

### GitHub

The **GitHub** section and a dashboard card show your contribution calendar (the green squares), streaks, and every repository: language, stars, open issues and PRs, last push, and, for repos cloned on this Mac, uncommitted changes and unpushed commits. AgentX reads GitHub through the GitHub CLI (`gh`) you're already signed in to, so it never sees or stores a token. Local status comes from `git` in your project folders (`~/Projects`, `~/Developer`, … and folders you've used with Claude Code). Double-click a repo to open it on GitHub. Right-click it for Show in Finder, New Session Here or Copy URL. Data refreshes when shown, at most every 10 minutes, or with the refresh button.

### System

The System section reads the same kernel counters Activity Monitor uses: CPU ticks per core, VM statistics (memory used = app + wired + compressed), swap, memory pressure, IOKit battery data, interface byte counters and libproc per-process usage. It samples every 2 seconds, but only while the System section, the dashboard card or the menu bar is showing. **Ask Claude** starts a Claude Code session in your home folder with the current snapshot. Claude asks before running any command.

The menu bar's panel has a small version of it: rings for CPU, memory, disk and battery, the network, and the three apps that use the most (click **CPU** or **Memory** to sort). An app counts with everything that's part of it, so all of a browser's tabs are one line. A ring turns red, with a word on why, when the battery is low, memory or the disk is nearly full, or the Mac runs hot.

### Keeping it light

AgentX keeps idle costs low and gives memory back when it isn't needed:
- A Claude Code process uses about 300 MB. One that has been idle for 10 minutes is closed, and your next message resumes the session.
- The claude.ai page is released after 15 minutes out of view. Your sign-in is kept.
- Only the 6 most recently viewed transcripts stay in memory. Tool output over 40 KB keeps its first 20,000 characters in memory (the full text stays in the session file).
- When another app adds to a session you're viewing, only the new messages are fetched.
- Messages from agent-core are parsed with `JSONSerialization`, off the main thread. That's 4.6× faster than the earlier `Codable` path on an 11 MB transcript.
- Tool paths are cached between launches, so the engine is ready in about 170 ms instead of 700 ms. One short-lived Claude Code process reads both your account and your plan usage at startup.
- The Mac vitals are sampled only while something shows them.

### Sessions open in other apps

AgentX continues a session in place, never as a fork, and always from its newest message, whichever app wrote it. Before it sends, it checks whether the session has moved on, for example because you kept going in Terminal or the Claude app. If it has, AgentX reloads and resumes from there.

A banner shows when another app has the session open, using Claude Code's registry of running sessions in `~/.claude/sessions`. That app keeps its own copy of the conversation in memory, so it won't show messages sent from AgentX until you reopen the session there. Use one app at a time; whichever one sends last becomes the newest point.

Every process AgentX starts (agent-core, Claude Code, the Terminal tab) gets a short allowlist of environment variables plus your login shell's PATH. Nothing inherited from whatever launched AgentX gets through, such as another Claude Code session's id, API proxy or sockets.

## Tests

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path AgentXKit
```

```bash
cd agent-core && npm test && npx tsc --noEmit
```

```bash
node agent-core/scripts/smoke.ts   # read-only check against the real SDK, no quota used
```

GitHub runs these on every push to `main` and every pull request, and builds the optimised app without your certificate (`.github/workflows/checks.yml`). It uses no secrets and never installs or publishes anything. GitHub is short of Macs, so a run that doesn't get one starts again by itself, up to 10 attempts (`retry.yml`).

```bash
scripts/eval.sh library            # how well the Library answers, with Apple's models (a minute or so)
```

```bash
scripts/eval.sh chats              # how well Chats picks who answers and how strong a model (about four minutes)
```

## Roadmap

- [x] M0: app shell, menu bar, settings, agent engine
- [x] M1: all Claude Code sessions, live chat, approvals, diffs, terminal tab
- [x] Chats (claude.ai, synced with your phone) and phone sync for sessions
- [x] GitHub: contribution calendar, repos, and local clone status
- [x] M2: system dashboard (CPU, memory, disk, battery, network, top processes, Ask Claude)
- [x] M3: Mac assistant (Calendar, Files, Apps, Mail…) and ⌥Space launcher
- [x] M4: automations (scheduled Claude tasks with notifications)
- [x] M5: plan-usage meter, desktop widgets
- [x] M6: installable app next to AgentX Dev, security policy (untrusted content, protected files, kill switch, activity log)
- [x] One Chats section: Mac conversations and claude.ai side by side, with hand-off both ways
- [x] M7: memory (Settings → Memory) and context (what's on screen, selection, browser tab, Look at Window)
- [x] M8: Siri, Shortcuts, Spotlight, right-click Services, voice, Control Center
- [x] M9: proactive triggers (files, calendar, apps, wake and unlock, power and battery, mail, GitHub)
- [x] M10: long tasks that keep going until they're done, with check-ins, plan-limit waits and resume after quitting
- [x] M11: using other apps through Accessibility, one you allow at a time
- [ ] iPhone app: a fresh build, later. The first one was removed in December 2026; commit `9fa7acb` is the last with it
- [x] M12: Library search by meaning as well as by words, measured with an eval
- [x] M13: Claude and ChatGPT in one chat: AgentX picks, and you can switch midway
- [x] M14: the model matches the question, AgentX learns from what you change, and ChatGPT takes over when Claude's limit runs out
- [x] M15: a home screen of floating bubbles, and an island around the camera with what's playing, Claude, brightness and each app's sound
- [x] M16: in the island, answer Claude, keep files at hand, and join your next meeting
- [x] M17: a new look for the island, with each page in its own light
- [x] M18: a system monitor in the menu bar's panel, in the island's look
- [x] M19: the volume and brightness keys show in the island, not in macOS's bubble
