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

## Terminals

- **No emulator here.** The computer keeps each screen and sends what changed. `Screen` applies the steps, keeps the lines that scroll away as history under their numbers, and acknowledges each step. The view draws with Core Text: each cell where the computer put it, a glyph that falls back to another font included.
- **Sizes.** The pane with the keyboard gives the window the size of the part; the others of the window only look. When another screen takes the size, the part shows the window at that size, says so, and takes it back once the user goes in.
- **Keys.** Text goes as text, other keys by their tmux names. Option writes characters, as everywhere on a Mac, unless it is set to be Meta. The tmux prefix opens a panel of the user's own keys after half a second. What tmux can do by itself runs in tmux on that pane; moving between windows, finding, renaming, closing, zooming and scrolling back are the app's own.
- **Selecting and copying** are the app's: the lines are here, and `wrapped` tells which belong together. ⌘F finds in the history. ⌘-click opens a link.

## One fact each

What the review of Home and of the Linux app taught, as rules of this app:

- **Where the keyboard is.** The workspace's `focus` names the part with the keyboard; it is always a part that is there. Whatever takes the keyboard in a part makes it the focused part (`takesKeyboard`); after the sidebar or the palette, the focused part takes the keyboard back (`keyboardAsked`), also when nothing in it changed. In a terminal, the keyboard goes with tmux's active pane when tmux moves it.
- **What is typed goes to what shows.** A terminal takes keys only while its screen is shown and its computer is connected; until then the part says why, and nothing typed goes anywhere. A preview from the sidebar's keys only looks. Keys typed before the user's tmux keys are known wait, and then go in their order; each tmux server has its own keys.
- **A late result replaces nothing.** What a request starts (a session, a terminal, a resumed conversation, a window of tmux) opens in the part it was asked from, and only while that part still shows what it showed then. A sheet closed meanwhile opens nothing.
- **A draft and an answer belong to theirs.** A draft is kept by computer and conversation, and comes back with it. An answer goes only to the question it was given on, and a number picks only while every answer is in sight.
- **What a confirmation ends is what was shown.** Closing names each pane with its process, and the computer compares both in the same tmux command that closes. A key bound to a command with its own targets (`kill-pane -a`, `respawn-pane -k`) is asked about and runs as written.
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

The model is tested against a real `omp remote stdio` of a test home with a scripted model (`Core/Tests/OmpKitTests/StdioTests.swift`): a session followed and written to, a pipe closed and opened again, a terminal started, typed into, split with a key's command and closed. `FixtureTests` reads every frame the service recorded, and replays its recorded screen step by step.

## What is where

- `Mac/` has the app: `Model/` the computers, the window and the order of the sidebar; `Views/` the window, the sidebar, the parts, the conversation and the sheets; `Terminal/` the screens, their drawing and the tmux keys.
- `Shots/` draws the pictures. It is an app of its own that can never become active.
- `Shared/` is what both apps show.
