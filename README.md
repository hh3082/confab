<p align="center"><img src="icon/AppIcon.svg" width="112" alt="Confab icon"></p>

# Confab

Confab is a Mac app to coordinate multiple AI models to discuss, or hold a confabulation on, a LaTeX paper with you and, when permitted, commit edits. Claude, Gemini, Mistral and GPT take part through their vendors' own command-line tools, signed in with your own accounts, while local models on your own server can join through an OpenAI-compatible URL address. Confab does not run its own server and does not hold any account of its own. The model discussion is kept as a Markdown file in the paper's folder, edits are committed in git and the documents chosen by you are compiled. Authors decide who talks to whom and which model may change files, by pre-defining a communication graph.

In ordinary English a confab is a conversation, here among the models about your paper. In writing about language models, however, confabulation is the usual term for a model stating something false with confidence. Confab assumes that the models will sometimes do this. Authors therefore stay in the loop. While models are tasked to check one another, the passages in which a model says what it could not verify are quoted to the author verbatim.

## What it does

- Holds a turn-based discussion among the models you seat. Each message you send and each completed reply is appended to `DISCUSSION.md` in the paper's folder, so the discussion stays with the paper.
- Lets you draw who talks to whom as an interaction graph. An arrow from one model to another means that the first may brief the second and receives its reply. Arrows in both directions make a shared conversation, in which an @mention gives the other model a turn.
- Works in two modes. In Discuss mode the models read and reply, and no file changes. In Edit mode one model of your choice edits the paper, and each edit turn that changes files is committed in git under that model's name, with a Revert button beside it, after `latexmk` compiles the documents you have ticked for compiling.
- Typesets the mathematics in the discussion with your own `pdflatex`. Copying a selection that contains typeset mathematics puts its LaTeX source on the clipboard.
- Summarizes each reply on your Mac with Apple's on-device model. The paragraphs in which a model addresses you, and the passages in which it says what it could not verify, are quoted verbatim rather than summarized.

## Requirements

Confab needs macOS 14 or later, and the released build is for Apple silicon; it does not open on Intel Macs, and building it from source on an Intel Mac has not been tested.

Summaries by Apple's on-device model need macOS 26 with Apple Intelligence turned on and the model downloaded. Without them, each summary is the first one or two sentences of the reply.

For each model you want to seat, install its command-line tool and sign in to it. The Gemini CLI and Codex are installed with `npm` from Node.js, and Mistral Vibe with `uv`.

| Seat | Tool | Install |
| --- | --- | --- |
| Claude | Claude Code (`claude`) | See [claude.com/claude-code](https://claude.com/claude-code) |
| Gemini | Gemini CLI (`gemini`) | `npm install -g @google/gemini-cli` |
| Mistral | Mistral Vibe (`vibe`) | `uv tool install mistral-vibe` |
| GPT | Codex (`codex`) | `npm install -g @openai/codex` or `brew install codex` |
| Local model | Any OpenAI-compatible server | Ollama, LM Studio, llama.cpp server, `mlx_lm.server` or vLLM, with a model that supports tool calls |

Compiling the paper and typesetting mathematics need a TeX installation with `pdflatex` and `latexmk`, for example [MacTeX](https://tug.org/mactex/), and commits need git (`xcode-select --install` provides it). An Overleaf project works once it is cloned with git, which needs an Overleaf plan with Git integration and an Overleaf Git authentication token.

### Costs

Every turn runs on your vendor accounts. It counts against the usage limits of your Claude, ChatGPT or Google plan, or, when a tool is signed in with an Anthropic Console account or an API key, it is billed to that account. Mistral Vibe always runs on a Mistral API key. Each turn sends the visible discussion again, up to 60% of the model's context window, which by default is one million tokens for Claude, Gemini and Mistral and 256,000 for GPT and the local model. Claude runs at its highest effort by default, a first run of setup seats every signed-in model except GPT in the Round arrangement, and one message may run up to 60 turns. Claude's effort and the context windows can be lowered in Settings, and the number of rounds in the graph.

## Installing

Download the disk image from [Releases](https://github.com/hh3082/confab/releases), open it, and drag Confab to Applications. The app is signed with a Developer ID and notarized by Apple.

On first launch a short splash window leads into the setup assistant.

1. **Seats.** Setup finds each command-line tool and whether it is signed in. A Sign In button opens Terminal with the vendor's own command (`claude auth login`, `codex login`, `gemini` or `vibe --setup`), and the setup window notices when the sign-in finishes. Setup also looks for a local model server on the usual ports (11434, 1234, 8080 and 8000) and lets you give the local model a one-word name.
2. **Paper.** You choose the paper's folder. Setup reports its git state, its documents and any existing discussion. If the folder is not a git repository, it offers to run `git init` and commit the current files, and does so only after you confirm. It never opens your home folder or a folder that contains it.
3. **Table.** You choose how the models talk (Round, Lead, or Lead and reviewer), which model may edit files, and how many rounds of briefs and @mention turns a message may start.

You can run setup again from **Confab > Setup Assistant…**. Everything it sets can also be changed later in Settings and in the graph.

## How a discussion works

You write a message, and it goes to the models connected to You in the graph. Writing `@Name` sends it to that model if it is connected to You, and `@all` sends it to every connected model. Models joined by arrows in both directions share a conversation, and when one of them @mentions another, that model is given a turn. A model briefs another by starting a section with `@Name:` on its own line; when the briefed models have replied, the model that briefed them takes a turn to combine their replies.

The graph comes with three arrangements, which you can then redraw by hand.

- **Round.** Every model gets your message and replies in turn, and each sees the replies before its own.
- **Lead.** One model receives your message and may brief the others, who reply to it.
- **Lead and reviewer.** Two models receive your message and share a conversation, and the lead may also brief the rest.

Rounds per loop (three by default) limits how many rounds of briefs each model may send and how many extra turns @mentions may start, and a message stops after 60 turns in any case. **Continue** (⇧⌘↩) picks the discussion up where it stopped, in Discuss mode, and **Stop** (⌘.) interrupts the models that are running.

Every window opens in Discuss mode, and Edit mode is chosen per window with the switch above the message field (⇧⌘E). In Edit mode only the model marked as the editor in the graph edits files; the others take Discuss turns.

The git features need the paper's folder to be the root of its own git repository. In that case an Edit turn that changes files is followed by a compile of each affected document that is ticked for compiling (at first `main.tex`, or the first document found) and by a commit whose author is the model, for example `Claude (Confab)`. A model's commit also includes any uncommitted changes of yours to the files it edits, so commit your own work first. If a model changes a file during a Discuss turn anyway, Confab restores the files that had no uncommitted changes before the turn and reports the rest. When you open the paper and its branch tracks a remote branch, Confab runs `git pull --rebase --autostash`. **Sync** commits `DISCUSSION.md`, pulls, lists the commits that would be pushed, and pushes only after you confirm. A folder inside a larger repository is not committed to, and neither is a repository that is your home folder or contains it; in such a folder edits are applied but cannot be reverted from the app.

### What each model may do

| Seat | Discuss mode | Edit mode |
| --- | --- | --- |
| Claude | Read, search, web search and fetch | Also edit and write files; never a shell |
| Gemini CLI | Plan mode, which makes no changes | Applies its file edits without asking |
| Mistral | Read files, search, web search and fetch | Also edit and write files; its shell tool is not enabled |
| GPT | Codex's read-only sandbox | Read-only as well; GPT never edits and cannot be the editor |
| Local model | Confab's own tools to list, read and search files in the folder | Also edit and create `.tex`, `.bib`, `.sty`, `.cls` and `.bst` files in the folder |

Each turn's instructions include ground rules that you can edit in Settings. The default rules ask the models to verify claims, mathematics and citations, not to rewrite your prose for style, and to say when they have not read a source.

Open only paper folders you trust, because Confab tells the Gemini CLI and Vibe to trust the folder, and tool settings stored inside it therefore take effect. Confab limits what the models may change, but it does not confine what the command-line tools may read on your Mac, and Codex runs read-only shell commands as part of its work.

## Privacy and data

Confab has no server of its own and contains no analytics. Its own network requests go to your local model's server, to the Antigravity app on your Mac if you use that route for Gemini, and, through git, to the paper's remote when it pulls or pushes.

The command-line tools send each turn's instructions, the visible discussion and the list of files in the folder to their vendors under your accounts, and they read files in the folder with their own tools. On the Antigravity route, Confab puts the text of the folder's text files and the extracted text of its PDFs into every Gemini prompt, and Antigravity keeps each turn as a conversation. What each vendor keeps is set by that vendor's terms, not by Confab. Claude and Mistral may search and fetch web pages, and the Gemini CLI may use its own Google Search tool.

Keys you enter for Gemini, Mistral or a local server are stored in the macOS Keychain. An OpenAI key entered in setup is passed to `codex login --with-api-key`, and Confab keeps no copy of it. Summaries are made on your Mac; they are never sent to the models and never written to `DISCUSSION.md`.

Besides `DISCUSSION.md` in the paper's folder, Confab keeps PDF text, compile output and its summary cache in `~/Library/Caches/Roundtable`, and its settings, including the graph for each project, in its preferences (`local.roundtable.app`). Both keep the app's former name, Roundtable.

## Building from source

Confab is a Swift package (tools version 5.10). On-device summaries need Xcode 26 or later at `/Applications/Xcode.app`, which `build.sh` selects automatically; with the Command Line Tools alone the app builds, but summaries are turned off. A plain `swift build` uses the developer directory chosen with `xcode-select`.

```bash
git clone https://github.com/hh3082/confab.git
cd confab
swift build          # debug build in .build/debug/Confab
./build.sh           # release build, signed, installed to ~/Applications/Confab.app
```

`build.sh` signs with a Developer ID certificate if the Keychain has one and ad hoc otherwise. When it installs, it quits and reopens a running Confab and removes `~/Applications/Roundtable.app` from before the rename; `./build.sh --no-install` builds and signs without installing. `./release.sh` builds a notarized, stapled disk image in `dist/`; it needs a Developer ID Application certificate and notarytool credentials, stored once with `xcrun notarytool store-credentials` under the profile name `roundtable-notary` (or another name given in `NOTARY_PROFILE`).

The package has no test target; instead, self-checks are flags on the binary, for example `.build/debug/Confab --check-render`. `--headless <folder> discuss "<message>" --simulate` runs one exchange with scripted replies and no models, but it appends to that folder's `DISCUSSION.md` and pulls from the folder's remote, so run it on a scratch folder.

## Limitations

- The GPT seat is new and has not yet been tested in a full discussion.
- The Antigravity route for Gemini is experimental. It relies on undocumented parts of the Antigravity app, tested with version 2.37.0, and an update can break it. The Gemini CLI is the default route.
- Edits by Claude, Gemini and Mistral are limited to the paper's source files by instruction, not by the app. In a repository root every file an edit turn changes is committed, so a change can be reverted. The local model, and Gemini over Antigravity, are held to source files by code.
- When models take Discuss turns in parallel (in separate groups, or when one model briefs several), Confab does not check those turns for file changes.
- Summaries written by a model can be wrong. Open the reply to check.
- Confab was called Roundtable during development. Its bundle identifier, its cache folder and its notary profile name keep that name, so that saved settings carry over.

## License

Confab is released under the [Apache License 2.0](LICENSE), copyright 2026 Harsha Honnappa. Confab is a trademark of Harsha Honnappa; see [NOTICE](NOTICE).
