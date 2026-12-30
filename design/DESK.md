# Omoi for the Mac

The Mac app shows the sessions and terminals of each computer it reaches, in one window: the sidebar at the left, and one or more parts beside it. It shares its rows, Markdown, diffs, themes and marks with the iPhone app (`Shared/`), and its connection, sessions, terminals and screens with it too (`Core/`).

## What it does

| Place | Contents |
| --- | --- |
| Sidebar | The computers, when there are several. Then Needs you, Working, Ready and Terminals. A row is a tile with the first letter in the color of its name, the name, a sign, its age, and one quiet line: the question, what it does now, or what it is about. The row of what is open has a ground in its color. |
| Parts | One or more, side by side or one under another, from one computer or several. A part shows a conversation or a terminal. |
| Conversation | The rows of the iPhone app, what is being written, what waits its turn, the question with numbered answers, and the line to write in. |
| Terminal | Every pane of the tmux window, where tmux puts them, each drawn from the screen the computer keeps. The user's tmux prefix works. |
| Find and go (⌘K) | Sessions, terminals, earlier work to go on with, and what to do. |
| Settings | The look, the computers, and every setting of omp on each computer. |

## How it reaches a computer

```
Mac app  <- stdin and stdout ->  omp remote stdio            this Mac
Mac app  <- ssh -T host ->       omp remote stdio            any computer with SSH
Mac app  <- TLS WebSocket ->     omp remote serve            a PC paired as the iPhone pairs
```

- **One connection per computer.** `Connection` carries the frames of `hub.ts` over a `Link`: a process's pipes (`PipeLink`) or the paired socket. Each computer has its own state: live, reconnecting or away. One that is away keeps what was last known and holds up nothing else.
- **This Mac.** A Mac app does not get the PATH of a shell, and tools such as omp are often only on the PATH an interactive shell builds. So the app asks the user's shell for it once, between markers, and starts `omp` itself.
- **SSH.** `ssh -C -T -o BatchMode=yes <host> exec "$SHELL" -lc 'exec omp remote stdio'`. Keys, agents, jump hosts and `~/.ssh/config` are SSH's business; nobody could answer a question of ssh in the app, so it says what it wanted instead. What a login shell prints before the hub's first frame is skipped.
- **Why a computer is away.** A pipe that ends says what the shell or ssh wrote last: as one sentence where the case is known (omp missing, key refused, host unknown), else in their words. A case only the user can fix is not tried again until they press Try again.
- **Idle costs nothing.** A pipe has no network to doubt. The watch of silence stays with the paired socket; an SSH link is asked whether it still answers only when the way out of the Mac changed.
- **Pairing** keeps the Mac's key in the Secure Enclave and its wrapping in the app's own settings: it is useless on another Mac, and no keychain dialog ever comes.

- **First start.** With no computer, the window asks to pair a PC: the command to run there, then its link pasted or a picture of its code dropped. Then ssh hosts, and this Mac only when omp is on it: a Mac without omp shows no broken computer.
- **Liveness.** A paired PC and an ssh computer are both asked whether they still answer when the way out of the Mac changes and after a silence; the question does not wait behind a write a full pipe holds up. A computer that will not open a session (it allows 8 per client) is asked again after a wait that doubles, up to 30 s.

## Terminals

- **No emulator here.** The computer keeps each screen and sends what changed. `Screen` applies the steps, keeps the lines that scroll away as history under their numbers, and acknowledges each step. The view draws with Core Text: each cell where the computer put it, a glyph that falls back to another font included.
- **Sizes.** The pane with the keyboard gives a window of one pane the size of the part it was opened in by the user; the others only look, and a window of several panes keeps its own size. A part put back at launch, or a view opened again after a lost connection, only looks: the window can be another screen's meanwhile. When another screen has the size, the part shows the window at that size, says so, and takes it back once the user goes in or clicks it.
- **A larger window.** Of a window larger than the part, the part shows all of the pane with the keyboard where it fits, and otherwise the part of it with the cursor; what shows stays while that holds. A pane zoomed here shows alone while it has the keyboard.
- **Keys.** Text goes as text, other keys by their tmux names. Option writes characters, as everywhere on a Mac, unless it is set to be Meta. The user's tmux prefix works for what the app does alone: another pane (by its side, next, before, last), zoom, the next, previous, last or numbered window of the session, finding, scrolling back, back to the list. A key bound to a tmux command runs nothing on the PC, and the prefix says so in one line: what follows a command can only reach the right pane once the PC puts the keys and the commands of a window in one order (contract 3b). The keys are read again at each connection, which also ends a prefix typed before.
- **Selecting and copying** are the app's: the lines are here, and `wrapped` tells which belong together. ⌘F finds in the history. ⌘-click opens a link.

## A conversation

- **The list.** A conversation is the Mac's own list (`Mac/Views/Transcript.swift`): an `NSTableView` of SwiftUI rows in an `NSScrollView`, so it scrolls with the system's momentum, bounce and scroller and lays out only what is in sight. A row is measured once for each width and each change of what it shows: the rows in sight before they are drawn, the others guessed from their text or their height at another width and measured 4 ms at a time, nearest to the sight first.
- **Following the end.** The reader who reads the end sees what comes. Only the reader's own scroll stops that (wheel, trackpad, keys, scroller); growth, a smaller window or a reload never do. Scrolling the end into sight follows again.
- **The place holds.** When a page comes in above, a row is measured or the window gets another width, the row the reader sees begin stays where it begins. Its text rewraps in a new width, and can then sit lower within the row: 20 points on the runner's narrower window, a cause in SwiftUI's layout of the row not yet found.
- **Keys.** Space and Shift-Space, Page Up and Down, Home and End, ⌘↑ and ⌘↓ and the arrows move the conversation, also from within its text.
- **Selecting and commenting.** Each paragraph, block of code and cell is a piece of TextKit 2 text (`Pieces.swift`), and one selection (`Selecting.swift`) goes over all of them: drag, double and triple click, Shift, ⌘A, across messages. At a selection, a bubble offers Comment and Copy; typing writes the comment, Return keeps it, Esc lets go. A commented text is marked, and a click on the mark opens its comment again. A whole message, block of code or table has a comment at its edge. The system's menu is on the right click.
- **A waiting message** can be changed before the agent reads it (contract 3e), by its number, where the session says it can: in the list, or in the dock's line of what waits (`status.waiting`). Only one this app sent: the line names a message by a label, and the app has the whole text by its number; another client's, or one typed at the terminal, shows by its label. A double click, Edit in its menu or ↑ in an empty message field make it a field in its place. Return keeps the change, Esc leaves it as it was; its pictures stay. If the agent has it already, the new text goes into the message field. Take Back goes by the message's whole text, so it is offered only where that text stands once in the line, and on a numbered line only for a message of this app's, until the PC takes one back by its number. A message taken back at the terminal, or not known to have arrived, goes again only when the owner says Send again.
- **Attaching.** The paper clip has Photos… and Choose Files…; a picture pasted or dropped anywhere on the conversation goes with the message being written. Dictation is the iPhone's (`Shared/Chat/Dictation.swift`).
- **Opening.** The first frame shows the local copy. Each step is a signpost in Points of Interest (`dev.omp-remote.mac`): open, rows and measure.

## One fact each

What the review of Home and of the Linux app taught, as rules of this app:

- **Where the keyboard is.** The workspace's `focus` names the part with the keyboard; it is always a part that is there. Whatever takes the keyboard in a part makes it the focused part (`takesKeyboard`); after the sidebar or the palette, the focused part takes the keyboard back (`keyboardAsked`), also when nothing in it changed. In a terminal, the keyboard goes with tmux's active pane when tmux moves it.
- **What is typed goes to what shows.** A terminal takes keys only once its screen shows its first picture, and while its computer is connected; until then the part says why, and nothing typed goes anywhere. A preview from the sidebar's keys only looks. Keys typed before the user's tmux keys are known wait, and then go in their order, only to the opening of the pane and the process they were typed in, and only as far as the first key the app acts on: what came after it was typed for what showed before, and is not sent. Each tmux server has its own keys.
- **A late result replaces nothing.** What a request starts (a session, a terminal, a resumed conversation, a window of tmux) opens in the part it was asked from, and only while that part still shows what it showed then. A sheet closed meanwhile opens nothing.
- **A draft and an answer belong to theirs.** A draft is kept by computer and conversation, and comes back with it. An answer goes only to the question it was given on, and a number picks only while every answer is in sight.
- **What a confirmation ends is what was shown.** A terminal closes from a menu or the sidebar, never by a key, and is asked about only while the pane shown runs, by id and process, as the list says. Closing names each pane with its process, and the computer compares both in the same tmux command that closes.
- **What is copied is what was seen.** A selection keeps its text as it was when it was made.

## Keys

| Keys | |
| --- | --- |
| ⌘N, ⌘T | New session, new terminal |
| ⌘K | Find and go to anything |
| ⌘1…⌘9, ⇧⌘], ⇧⌘[ | Entry 1 to 9 of the sidebar, next, previous |
| ⇧⌘U | The next that needs you |
| ⌘D, ⇧⌘D, ⌥⌘ arrows | Split right, split down, go to a part |
| ⇧⌘↩ | Only this part, and all again |
| ⌘W, ⌘B, ⌘J | Close the part, the sidebar, conversation or terminal |
| ⌘., ⌘I | Stop the session, its controls |
| ⌥⌘N | New window |

## How it looks

- The sidebar is always there, on a ground of its own; the parts have the page's. No lines, no bars: grounds and space separate things. With several parts, the one with the keyboard has an edge in its color.
- The colors are those of the user's omp theme, dark and light, as on the iPhone. The sixteen colors of a terminal come from the same theme.
- What needs the user is never hidden: when Needs you is scrolled away, the top of the sidebar says so.
- Motion only explains, and none moves with Reduce Motion.

## How it is proven

The owner works at the Mac, so nothing is ever opened on its screen. `scripts/desk.sh shots` draws the real windows offscreen, with made-up computers, into pictures of the size of a window, dark and light. A made-up computer on the wire (`Shots/Scripted.swift`) answers as `omp remote stdio` does, so the terminals in the pictures go through the same decoding and drawing as real ones.

`OmoiShots <folder> checks` drives the real window through what must hold (following the end, the place under the eye, keys, comments, drops), and `measure` times a conversation of 160 messages: opening it, each step of a wheel, each word of a reply, and what the app takes of a core at rest with a window on a screen. CI runs both on every build (`.github/workflows/mac.yml`).

The model is tested against a real `omp remote stdio` of a test home with a scripted model (`Core/Tests/OmpKitTests/StdioTests.swift`): a session followed and written to, a pipe closed and opened again, a terminal started, typed into, split with a key's command and closed. `FixtureTests` reads every frame the service recorded, and replays its recorded screen step by step.

## What is where

- `Mac/` has the app: `Model/` the computers, the window and the order of the sidebar; `Views/` the window, the sidebar, the parts, the conversation and the sheets; `Terminal/` the screens, their drawing and the tmux keys.
- `Shots/` draws the pictures. It is an app of its own that can never become active.
- `Shared/` is what both apps show.
