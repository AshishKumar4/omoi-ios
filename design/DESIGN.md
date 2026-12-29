# Omoi for iPhone

A native SwiftUI app that shows every Omoi session on the PC and controls it.

## What the app does

| Screen | Contents |
| --- | --- |
| Sessions | "Needs you" first: questions, sessions that stopped with an error, accounts that need a new sign-in. A question is answered on its card. Then what is left of each provider, what works and what is ready. A session takes two lines, three while it works, with its tool, todos and agents, live. A swipe or a long touch stops it, ends it or opens its agents. |
| Session | The whole trace: thinking, commands with their output, edits as diffs, files read, searches with sources, todos, questions, agents and their reports, messages between agents, background work, compactions, retries. Send, steer, queue, stop, attach. |
| Dynamic Island | The faces and the number of the agents that work now, beside the island itself. A tap opens them. Without agents it is just the island. |
| Agents | Every agent with its face, tool, model, context, time and cost, and its own trace. Message or stop it. |
| Session controls | Model, thinking, context, compact, clear, fork, fast mode, plan, goal, end. |
| Usage: what is left | Every account on a few lines: each limit, percent left, reset time. Hold it, for good or until a time, release it, clear its blocks, or use it only. The Google accounts of `agy` can also be added, signed in and signed out. |
| Usage: statistics | Cost, tokens, cache rate and requests over time, by model and by project. |
| Settings | The PC and its connection, OMP's 102 themes, how much of the work shows, text size, and every OMP setting. |

## How it looks

The work of the agents is what there is to see, so the app shows it: thinking, steps, output and subagents, in color.

- **OMP's own themes.** `scripts/themes.ts` turns them into `App/Look/Themes.json` and fixes what is too faint for a phone. The app starts with the theme of the PC, so it looks like the terminal.
- **A color for each kind of work**, the same in every place: a row, the strip of a turn, the island, a card on home. Sessions, projects and agents have a color of their own, made from their name.
- **The text has the colors of the terminal:** headings, bold, code, lists, quotes and links as OMP draws them.
- **No cards for the work.** A card for each step is hard to read. Everything done between two texts is one quiet line, "Read 3 files, ran 1 command". It opens to a line for each step, and each step to its code and output.
- **Thinking shows in quiet italics:** two lines of an old thought, more of the one it works on now.
- **The last turn is shown in order. Earlier ones fold to their answer.**
- **The same failure many times in a row is one failure** with a count.
- **What needs you comes to the top of every screen.** In a conversation it comes down from the island.
- **Agents have faces**, drawn from their names.
- **Made for one hand.** Sessions, Usage and Settings are tabs at the thumb. "Start something new" stands above them on Sessions. The bar shrinks while one scrolls down.
- **Settings in order.** What people change most comes first, then what you changed, then the groups of the terminal's own settings in its order. Search covers all of them. Each choice says what it does.
- **Names.** A session has the name of its tmux window. What it is about stands below.
- **How much shows is a choice:** everything, steps, or answers.

Judge it on real sessions, not on made-up ones: `scripts/real.sh <folder with exported entries>`.

**The conversation is laid out from its newest row upward** (`Timeline.swift`). A lazy list guesses the height of rows it has not drawn. One that starts at its far end can open in a hole between rows: 3 of 24 real conversations opened empty.

**Nothing on screen moves by itself.** SwiftUI's own scroll anchor does nothing in such a list (measured): the page ran 800 points away while a reply grew, and was blank once it was saved. So the list holds its place itself. What comes after the reader left the end stays together in its last cell, and a row that opens keeps its upper edge. `DesignTests` checks both.

**No system bar lies over the conversation.** With Reduce Transparency on, iOS puts an opaque backdrop behind a tab bar. The list is upside down, and that backdrop hid all of it. The tests run with that setting and look whether text is drawn.

## How it connects

```
iPhone app  <- your Tailscale + pinned TLS ->  omp remote (service on the PC)  <- local sockets ->  each OMP session
```

- **`omp remote`** is a small systemd user service. It is separate from OMP's shared daemon, because the daemon exits when idle and must not hold a network port.
- **Network.** The PC and the phone meet in one Tailscale network.
  - PC: `omp remote` listens on localhost only. A Tailscale client with `--tun=userspace-networking` passes connections on to it. That client needs no root, and with a state and socket of its own it can run beside another one, as a user service.
  - iPhone: Tailscale is built into the app (Tailscale's own `libtailscale`), so the app joins the network by itself. The phone's Tailscale app can be off or on another account.
- **Packet size.** On a PC behind Cloudflare WARP, which takes packets of 1280 bytes, Tailscale's full packets to a directly connected phone are lost: the phone connects, and the PC's first long answer never comes. `TS_DEBUG_MTU=1200` in the environment of the Tailscale service fixes that.
- **Conversations** are read from the transcript files by the service, from the end backward, not asked from the sessions. So a chat looks the same whichever OMP build its session runs, and one of an older build can be read.
- **Session list.** Every interactive session already joins a room in the daemon (`irc/mesh-protocol.ts`) with its title, project, status and subagents. The service joins the same room. Nothing has to be turned on per session.
- **One protocol.** Every session, in a terminal or not, speaks OMP's existing RPC protocol to the service, over a local socket that only the user can open. It already has all the controls and sends text as small changes. Swift types are generated from `rpc-wire.schema.json`, as the Python, Rust and Go clients are. `/collab` is not used and does not change.
- **Terminal and phone together.** The terminal stays usable. A question shows in both places, and the first answer wins. A session switch from the phone runs the terminal's own `/new` or `/resume`, so the screen follows.
- **Usage and stats** come from the code behind `omp usage` and `omp stats`. OMP does not know the limits of `agy`, so the service runs `agy usage --json`, at most every 5 minutes and only while a phone asks.
- **Signing in to `agy`.** `agy` signs in by itself. The phone shows OMP's warning, opens Google's page and sends back the code. Tests use a made-up `agy`, never a real account.

## Quality bar

These are targets, measured on a real iPhone and not in the simulator. The app does not meet all of them yet.

| | Target | Measured with |
| --- | --- | --- |
| Open the app | Last known sessions on screen in under 0.5 s, live in under 1.5 s on mobile data | XCTest launch metric, signposts |
| Open a session | Its newest messages in under 0.5 s, whatever its length; from the local copy at once | Signposts on a session of 100,000 entries |
| Scrolling and streaming | No dropped frames at 120 Hz while a reply streams | Instruments, hitch ratio under 5 ms/s |
| Unlock or change network | Back in under 1 s, nothing lost, nothing sent twice | Wi-Fi to mobile data and airplane mode tests |
| Data | Opening a session under 15 KB, a reply under 10 bytes a character, nothing while idle | Counting proxy, on copies of real sessions |
| Memory and battery | Under 150 MB in a long session; no work in the background | Instruments, Energy Log |

- **Seamless.** Lists and transcripts are kept on the phone, encrypted, so the app opens full and works for reading without a connection. A message sent offline waits, shows that it waits, and goes out once. Drafts are kept for each session.
- **Native.** SwiftUI and Apple's controls: swipe actions, context menus, haptics, Dynamic Type, VoiceOver, Reduce Motion, keyboard shortcuts, iPad split view. No web views.
- **Clear.** Every state has a design: loading, empty, offline, PC asleep, refused, failed. An error says what happened and what to do.

## Security

1. The app's port is reachable on your Tailscale network only, not on Wi-Fi or the internet.
   A userspace Tailscale client passes a connection on any port to the PC's localhost, where other services listen. An access rule (`tailscale-policy.json`) therefore allows the phone to reach the app's port and nothing else. Set it before the PC joins.
2. Pairing uses a QR code that works once and expires in 2 minutes. It carries the fingerprint of the PC's certificate. Both screens then show the same six digits, and the PC confirms.
3. The phone's key is made in the Secure Enclave and cannot leave it. Every connection signs a fresh challenge that is bound to the PC's certificate.
4. The app has no lock of its own. The phone's lock protects it.
5. OMP's secrets are never sent. Settings marked as credentials show only "set" or "not set".
6. `omp remote devices` lists the phones and removes one at once.

A paired, unlocked phone can do what a terminal on the PC can do. With approval mode at its default (`yolo`), a prompt from the phone runs tools without asking.

## Dictation

Apple's `SpeechTranscriber` runs on the phone and writes while you speak. It knows no names, so the app spells names of several words as the session list does. A name of one word stays as it is heard, because it can be a word of its own.

## Not built yet

- Notifications, and a Live Activity that stays up to date while the app is closed. Both need push, and that needs Apple's paid developer program.
- Layouts for other iPhones and the iPad. `Stage` in `App/Look/Marks.swift` holds the measures of one Dynamic Island, that of the iPhone 18 Pro Max.
- Search across sessions, `@` completion of files, widgets, Shortcuts, and more than one PC.
- Coming back fast. The app keeps the last 30 times (Settings, the PC). The first 13 on a real iPhone were 2.3 to 19 seconds, with a median of 3.4. The target is one second.
