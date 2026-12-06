<p align="center"><img src="icon/AppIcon.svg" width="112" alt="Confab icon"></p>

# Confab

Confab is a Mac app to coordinate multiple AI models to discuss, or hold a confabulation on, a LaTeX paper with authors and, when permitted, commit edits. Claude, Gemini, Mistral and GPT take part through their vendors' own command-line tools, signed in with the authors' own accounts, while local models can join through an OpenAI-compatible URL address. Confab does not run its own server and does not hold any account of its own. The model discussion is kept as a Markdown file in the paper's folder, edits are committed in git and the documents chosen by the author are compiled. Authors decide who talks to whom and which model may change files, by pre-defining a communication graph.

In ordinary English a confab is a conversation, here among the models about your paper. In writing about language models, however, confabulation is the usual term for a model stating something false with confidence. Confab assumes that the models will sometimes do this. Authors therefore stay in the loop. While models are tasked to check one another, the passages in which a model says what it could not verify are quoted to the author verbatim.

## What it does

As a discussion proceeds in turns, Confab appends every message from the authors and every completed reply from a model to a file called `DISCUSSION.md` in the folder of the paper.

In the interaction graph that the authors draw, an arrow from Claude to Gemini with no arrow back, for instance, means that Claude may *brief* Gemini, that is, address a section of its reply to Gemini. Gemini's reply then goes back to Claude. When two models are joined by arrows in both directions, the two models share a conversation instead of briefing each other. In a shared conversation, either model can give the other model a turn by writing `@Name` with the name of the other model, and a mention of this form is called an *@mention*.

In Discuss mode the models read the paper and reply without changing any file, whereas in Edit mode one model, chosen by the authors, may also edit the paper. When the folder of the paper is the root of its own git repository and a turn in Edit mode changes files, Confab uses `latexmk` to compile each affected document that the authors have selected for compiling. Confab then commits the changes in git under the name of the editing model and places a Revert button beside the commit.

Confab typesets the mathematics in the discussion with the copy of `pdflatex` that is installed on the Mac. When the authors copy a selection that contains typeset mathematics, the clipboard receives the LaTeX source of that mathematics.

In addition, Confab shows a short summary of each reply, which Apple's on-device model writes on the Mac. Alongside the summary, Confab quotes verbatim each paragraph in which a model writes `@` followed by the author's name, as well as the statements about unverified claims mentioned above.

## Requirements

Confab requires macOS 14 or later, and the released build also requires a Mac with Apple silicon. Building the app from source on an Intel Mac has not been tested.

Apple's on-device model writes the summaries on macOS 26, provided that Apple Intelligence is turned on and the on-device model has been downloaded. If any of these conditions is not met, the summary of each reply consists of the first one or two sentences of that reply.

For each of Claude, Gemini, Mistral and GPT that the authors want to include, the command-line tool from the vendor must be installed and signed in. The local model, by contrast, requires a server with an OpenAI-compatible interface. The following table shows how to install each tool. Among these tools, the Gemini CLI and Codex are installed with `npm`, which comes with Node.js, and Mistral Vibe is installed with `uv`.

| Model | Tool | How to install |
| --- | --- | --- |
| Claude | Claude Code (`claude`) | See [claude.com/claude-code](https://claude.com/claude-code) |
| Gemini | Gemini CLI (`gemini`) | `npm install -g @google/gemini-cli` |
| Mistral | Mistral Vibe (`vibe`) | `uv tool install mistral-vibe` |
| GPT | Codex (`codex`) | `npm install -g @openai/codex` or `brew install codex` |
| Local model | Any OpenAI-compatible server | Ollama, LM Studio, llama.cpp server, `mlx_lm.server` or vLLM, with a model that supports tool calls |

Confab compiles the paper and typesets mathematics with `pdflatex` and `latexmk`, which come with a TeX distribution such as [MacTeX](https://tug.org/mactex/). Committing edits requires git, which `xcode-select --install` provides. An Overleaf project can also be used once the project has been cloned with git, although cloning a project from Overleaf requires an Overleaf plan with Git integration and an Overleaf Git authentication token.

### Costs

Every turn that a model takes is charged to the vendor account to which the model's command-line tool is signed in. When the account is on a Claude, ChatGPT or Google subscription plan, each turn counts against the usage limits of that plan. A turn by a tool that is signed in with an Anthropic Console account or an API key, by contrast, is charged to that account or key. Mistral Vibe always uses a Mistral API key, so every turn by Mistral is charged to that key.

In each turn, Confab sends the model the part of the discussion that the model may see, up to 60 percent of the model's *context window*, which is the largest number of tokens that the model accepts in one request. By default the context window is one million tokens for Claude, Gemini and Mistral, and 256,000 tokens for GPT and the local model.

By default, moreover, Claude runs at its highest effort setting, which raises the cost of every turn by Claude. The first run of setup also places every signed-in model except GPT in the Round arrangement, described below, in which every model replies to each message. In any arrangement, a single message can lead to as many as 60 turns. The authors can lower Claude's effort setting and the context windows in Settings, and they can reduce the setting Rounds per loop, also described below, in the graph.

## Installing

To install Confab, download the disk image from [Releases](https://github.com/hh3082/confab/releases), open it, and drag Confab to the Applications folder. The app is signed with a Developer ID and notarized by Apple.

When Confab is launched for the first time, it shows a short splash window and then opens the setup assistant.

1. In the first step, called **Seats**, the authors choose the models that take part. Setup looks for each command-line tool and checks whether the tool is signed in. For a tool that is not signed in, setup shows a Sign In button, which opens Terminal with the vendor's sign-in command (`claude auth login`, `codex login`, `gemini` or `vibe --setup`). Once the sign-in has completed, the setup window detects the new sign-in. Setup also searches the usual local ports (11434, 1234, 8080 and 8000) for a model server and proposes a one-word name for the local model, which the authors can change.
2. In the second step, called **Paper**, the authors choose the folder of the paper. Setup then reports the git state of the folder, the documents in the folder and any existing discussion. If the folder is not yet a git repository, setup offers to run `git init` and to commit the current files, but setup takes neither step until the authors confirm. Setup does not accept the home folder, or any folder that contains the home folder, as the folder of a paper.
3. In the third step, called **Table**, the authors choose one of the arrangements Round, Lead, and Lead and reviewer, which are described in the section [How a discussion works](#how-a-discussion-works). The authors also choose which model may edit files and set the limit on rounds of briefs and @mention turns.

Setup can be run again from **Confab > Setup Assistant…**, and every setting that setup makes can also be changed later in Settings or in the graph.

## How a discussion works

The graph contains a block named **You**, which stands for the authors. A message from the authors goes to every model that is connected to that block. If the message names connected models with `@Name`, the message goes to those models alone, whereas a message that contains `@all` goes to every connected model.

To brief another model, a model starts a section of its reply with `@Name:` on a line of its own. Once the briefed models have replied, the briefing model takes a further turn, in which it combines the replies of the briefed models.

Confab provides three preset arrangements of the graph, and the authors can redraw any of these arrangements by hand.

- **Round.** Every model receives the message and replies in turn, and each model sees the earlier replies before it writes its own.
- **Lead.** One model, called the lead, receives the message and may brief the other models, which reply to the lead.
- **Lead and reviewer.** Two models, the lead and a reviewer, receive the message and share a conversation, and the lead may also brief the remaining models.

The setting Rounds per loop limits the number of rounds of briefs that each model may send, and the same setting limits the number of additional turns that @mentions may start. Rounds per loop is three by default, and independently of that setting, Confab stops processing a message after 60 turns. The **Stop** command (⌘.) interrupts the models that are running, whereas the **Continue** command (⇧⌘↩) lets the models take further turns without a new message, in Discuss mode whatever the mode of the window. Continue does not resume a reply that Stop interrupted.

Every window opens in Discuss mode, and the authors choose Edit mode separately for each window with the switch above the message field (⇧⌘E). In Edit mode, the model marked as the editor in the graph edits files, while the other models take Discuss turns.

Confab compiles and commits, and it protects files during Discuss turns, only when the folder of the paper is the root of its own git repository. In such a folder, the documents that Confab compiles after a turn in Edit mode are those that the authors have selected for compiling. Initially the selection consists of `main.tex`, or of the first document that Confab finds if there is no `main.tex`. The commit that follows the compile records the editing model as the author of the commit, for example `Claude (Confab)`. That commit also includes any uncommitted changes that the authors have made to the edited files, and the authors should therefore commit their own work before each turn in Edit mode.

If a model changes a file during a Discuss turn despite its instructions, Confab restores each changed file that had no uncommitted changes before the turn and reports the remaining changed files without restoring them.

If the current branch of the paper's repository tracks a remote branch, Confab runs `git pull --rebase --autostash` whenever the authors open the paper. The **Sync** command first commits `DISCUSSION.md` and pulls from the remote. Sync then lists the commits that would be pushed, and it pushes those commits only after the authors confirm.

Confab makes no commits in a folder that lies inside a larger repository, nor in a repository whose root is the home folder or a folder that contains the home folder. In both cases, edits by a model are still applied, but the authors cannot revert those edits from Confab.

### What each model may do

| Model | Discuss mode | Edit mode |
| --- | --- | --- |
| Claude | Read, search, web search and fetch | Also edit and write files; never a shell |
| Gemini CLI | Plan mode, which makes no changes | Applies its file edits without asking |
| Mistral | Read files, search, web search and fetch | Also edit and write files; its shell tool is not enabled |
| GPT | Codex's read-only sandbox | Read-only as well; GPT never edits and cannot be the editor |
| Local model | Confab's own tools to list, read and search files in the folder | Also edit and create `.tex`, `.bib`, `.sty`, `.cls` and `.bst` files in the folder |

The instructions sent with each turn include a set of ground rules, which the authors can edit in Settings. The default ground rules ask each model to verify claims, mathematics and citations, and to state when it has not read a source. In addition, the default rules ask the models not to rewrite the authors' prose for style unless the lead author asks for a rewrite.

The authors should open only paper folders that they trust, because Confab tells the Gemini CLI and Mistral Vibe to trust the folder of the paper. As a result, any tool settings stored inside that folder take effect. Moreover, Confab limits the changes that the models may make, but it does not limit the files that the command-line tools may read on the Mac. Codex, for instance, runs read-only shell commands as part of its work.

## Privacy and data

Confab has no server of its own and contains no analytics. The network requests that Confab itself sends go to the server of the local model and, when Confab pulls or pushes through git, to the remote repository of the paper. Gemini can also be reached through Google's Antigravity app on the Mac instead of through the Gemini CLI, and in that case Confab sends requests to the Antigravity app as well.

The command-line tools, by contrast, send material to their vendors under the accounts to which the tools are signed in. In each turn this material consists of the instructions for the turn, the part of the discussion that the model may see, and the list of files in the folder. In addition, each command-line tool reads files in the folder by means of its own file-reading functions.

When Gemini is reached through Antigravity, every prompt to Gemini contains the contents of each text file in the folder and the text that Confab extracts from each PDF in the folder. Antigravity, moreover, stores each turn as a conversation.

The terms of each vendor determine what the vendor keeps of the material that the vendor receives, and Confab has no influence on what is kept. In addition, Claude and Mistral may search and fetch web pages, and the Gemini CLI may use its Google Search tool.

Keys entered for Gemini, Mistral or a local server are stored in the macOS Keychain. An OpenAI key entered in setup, by contrast, is passed to `codex login --with-api-key`, and Confab keeps no copy of that key. The summaries of replies are neither sent to the models nor written to `DISCUSSION.md`.

Apart from `DISCUSSION.md` in the folder of the paper, Confab stores files in `~/Library/Caches/Roundtable`, where it keeps the text extracted from PDFs, the output of each compile and a cache of summaries. Confab's settings, including the graph for each paper, are kept in the preferences domain `local.roundtable.app`.

## Building from source

Confab is a Swift package with tools version 5.10. Building Confab with on-device summaries requires Xcode 26 or later at `/Applications/Xcode.app`, and `build.sh` selects that copy of Xcode automatically. With the Command Line Tools alone, the app still builds, but summaries are turned off. When `swift build` is run directly rather than through `build.sh`, it uses the developer directory that `xcode-select` has chosen.

```bash
git clone https://github.com/hh3082/confab.git
cd confab
swift build          # debug build in .build/debug/Confab
./build.sh           # release build, signed, installed to ~/Applications/Confab.app
```

If the Keychain holds a Developer ID certificate, `build.sh` signs the app with that certificate, and otherwise `build.sh` signs the app ad hoc. When `build.sh` installs the app, the script quits and reopens any running copy of Confab. The script also removes any `~/Applications/Roundtable.app` that remains from before the app was renamed from Roundtable to Confab. The command `./build.sh --no-install`, by contrast, builds and signs the app without installing it.

The script `release.sh` produces a notarized and stapled disk image in `dist/`, provided that a Developer ID Application certificate and notarytool credentials are available. The credentials are stored once with `xcrun notarytool store-credentials`, under the profile name `roundtable-notary` or under another name given in the environment variable `NOTARY_PROFILE`.

The package has no test target, and self-checks are instead available as flags on the binary, for example `.build/debug/Confab --check-render`. Running the binary with `--headless <folder> discuss "<message>" --simulate` carries out one exchange in which scripted replies take the place of the models. Because this simulated exchange appends to `DISCUSSION.md` in the given folder and pulls from the remote of that folder, the `--headless` run should be used only with a scratch folder.

## Limitations

- Confab has supported GPT for a short time, and GPT has not yet been tested in a complete discussion.
- The Antigravity route for Gemini is experimental, because the route depends on undocumented parts of the Antigravity app and may break with an update. The route was tested with version 2.37.0 of the app. The default route for Gemini, however, is the Gemini CLI.
- Claude, Gemini and Mistral are instructed to edit only the source files of the paper, but Confab does not enforce that instruction for these three models. However, when the folder of the paper is the root of its repository, every file that a turn in Edit mode changes is committed, and each change can therefore be reverted. For the local model, and for Gemini reached through Antigravity, Confab refuses edits to any file other than a source file of the paper.
- Confab does not check Discuss turns for file changes when models take those turns in parallel, as happens when models are not joined by arrows in both directions or when one model has briefed several others.
- A summary written by Apple's on-device model can be wrong. Each summary is shown on a card, from which the authors can open the full reply to check the summary.
- Confab was called Roundtable during development, and the bundle identifier, the cache folder and the notary profile name of Confab still use the name Roundtable. Because the bundle identifier has not changed, settings saved under the name Roundtable carry over to Confab.

## License

Confab is released under the [Apache License 2.0](LICENSE), copyright 2026 Harsha Honnappa. Confab is a trademark of Harsha Honnappa; see [NOTICE](NOTICE).
