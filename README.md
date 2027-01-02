# Omoi for iPhone and Mac

<picture>
  <source media="(prefers-color-scheme: light)" srcset="design/omoi-banner-light.svg">
  <img alt="Omoi" src="design/omoi-banner-dark.svg">
</picture>

I run several coding agents on my PC at once, and I wanted to follow them and answer them from my phone. This app shows every [Omoi](https://github.com/AshishKumar4/omoi) session of a PC, live, and controls it.

You can:

- see first which session asks you something, and which one answered you
- read a conversation as it is written, with thinking, commands, edits and subagents
- send, steer, queue and stop, attach photos, or dictate
- answer an agent's questions
- pin a text you select for the agents: it stays word for word before the agent and all its subagents, and the session's controls list what is pinned, each to unpin
- start, resume and end sessions
- type in the terminals of the PC, and start one in any folder
- open the files the agents make with one tap or click, beside the conversation: PDFs, pictures, Markdown, code at the line it names, pages, tables, and what the system's preview shows; and go through the folders of the PC, read only
- see what is left of your model accounts, add one or switch to another, and see statistics of what you used
- change settings

The app talks only to your PC, over your own Tailscale network. [How it connects and what protects it](design/DESIGN.md#how-it-connects) is in the design document.

## On the Mac

The Mac app shows the sessions and terminals of each computer it reaches, in one window: the sidebar at the left, and one or more parts beside it. A part shows a conversation, drawn as on the iPhone, or a terminal, drawn from the screen the computer keeps. My tmux prefix and keys work in its terminals.

It reaches a PC paired as the iPhone pairs, over Tailscale; any other computer with `ssh -C -T <host> omp remote stdio` through my own ssh; and this Mac with `omp remote stdio`, where omp is on it. [Its design](design/DESK.md) says more.

To build it, run `scripts/desk.sh build` on the PC. Then open `~/omp-build/omoi-mac/derived/Build/Products/Release/Omoi.app` on the Mac. The first time it asks to pair a PC: run `omp remote pair` there, and paste the link it shows. The Mac's key for the pairing is made in its Secure Enclave and kept in the app's own settings, so no keychain asks for a password, also not after a new build. It needs macOS 26.

## Where it stands

I built it for my own phone, an iPhone 18 Pro Max, and that is the only model I have run it on. The layout is measured for its Dynamic Island, so expect other iPhones to look wrong at the top.

When a session answers me, the open app shows it once, and the Mac also tells me while I look at something else. A closed app on the iPhone tells nothing: Apple lets only apps of its paid developer program do that.

## What you need

- A Linux PC with [Omoi](https://github.com/AshishKumar4/omoi#install). Its command is `omp`. The original Oh My Pi does not have `omp remote`, which the app needs.
- A [Tailscale](https://tailscale.com) account. The PC joins your network with its own client. The app brings Tailscale with it.
- An iPhone with iOS 27.
- A Mac with Xcode 27 to build the app, and an Apple account. With a free account the app stops opening after 7 days, until you install it again.

## Set up the PC

`omp remote` listens on the PC's localhost only, so Tailscale has to pass connections on to it. I run a Tailscale client of its own for that, in userspace mode, which needs no root.

In that mode your other devices could reach every port on the PC's localhost. So first put [`design/tailscale-policy.json`](design/tailscale-policy.json) into the access controls of your Tailscale network. It leaves only the app's port open on a PC with the tag `omp`, and it lets the app connect faster when it starts. Then let the PC join:

```sh
mkdir -p ~/.omp/tailscale
tailscaled --tun=userspace-networking --port=0 --statedir=$HOME/.omp/tailscale --socket=$XDG_RUNTIME_DIR/omp-tailscaled.sock &
tailscale --socket=$XDG_RUNTIME_DIR/omp-tailscaled.sock up --advertise-tags=tag:omp
tailscale --socket=$XDG_RUNTIME_DIR/omp-tailscaled.sock ip -4
```

Make a service of the second line, so that it runs after a restart. Then give OMP the address from the last one:

```sh
omp config set remote.host <that address>
omp remote install
```

[The docs of `omp remote`](https://github.com/AshishKumar4/omoi/blob/main/docs/remote.md) explain the rest.

## Build the app

The app uses Swift types from Omoi, and looks for them in a folder next to it called `omp-sync`. It is made for the commit in `scripts/omoi-revision`, the first published one with terminals; `scripts/mac.sh` copies the types of that commit to the Mac:

```sh
git clone https://github.com/AshishKumar4/omoi.git omp-sync
git clone https://github.com/AshishKumar4/omoi-ios.git
```

I write the code on Linux and build it on a Mac over SSH, under the host name `omp-mac`. The scripts all work that way, and I have not tried them on the Mac itself. `scripts/mac-link.sh` can set up an SSH server on the Mac that only your PC can reach.

1. Replace `dev.omp-remote.app` with an identifier of your own, in `OMP.xcodeproj` and in `scripts/`.
2. Put [Go](https://go.dev/dl/) in `~/omp-build/go` on the Mac, and run `scripts/tailscale.sh` once. It builds Tailscale's library.
3. Add your Apple account in Xcode, and create an Apple Development certificate there.
4. Connect the iPhone to the Mac and run `scripts/mac.sh device`.
5. Run `omp remote pair` on the PC, and scan the code with the app.

| Command | Effect |
| --- | --- |
| `scripts/mac.sh run` | Start the app in the simulator |
| `scripts/design.sh home chat` | Take pictures of screens with made-up sessions, without a PC |
| `scripts/design-test.sh` | Tap through the app with made-up sessions |
| `scripts/live-test.sh core` | Test the connection against a real `omp remote` |
| `scripts/live-test.sh app` | Test the whole app against a real session |
| `scripts/desk.sh build` | Build the Mac app |
| `scripts/desk.sh shots` | Draw pictures of the Mac app's windows offscreen, with made-up computers |
| `scripts/desk.sh live` | Test the connection, the sessions and the terminals against a real `omp remote stdio` |

The live tests need a test copy of OMP with a scripted model, which is not in this repository.

## What is where

- `App/` has the screens of the iPhone, in SwiftUI.
- `Mac/` has the Mac app, and `Shots/` the tool that draws its pictures.
- `Shared/` has what both apps show: the rows of a conversation, Markdown, the themes and the marks.
- `Core/` has pairing, the connection, the sessions, the terminals and their screens, and the copy kept on the device. It has no user interface.
- `Tailnet/` puts the app on your Tailscale network.
- `design/` has the design and its targets.

## License

MIT. The themes come from [Oh My Pi](https://github.com/can1357/oh-my-pi), also MIT ([its license](LICENSE-oh-my-pi)). Formulas are laid out by [RaTeX](https://github.com/erweixin/RaTeX) (MIT) in the shared core of Omoi, and drawn with the [KaTeX](https://katex.org) fonts it carries, under the SIL Open Font License 1.1. `scripts/tailscale.sh` builds [libtailscale](https://github.com/tailscale/libtailscale), which has its own license.
