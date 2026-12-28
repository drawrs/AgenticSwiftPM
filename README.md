# Agentic SwiftPM

An app for students aged 12 to 18 to make Swift Playgrounds apps with help from AI. The AI makes a change, then explains it. Students can see, edit and undo every change.

**[Try the beta on TestFlight](https://testflight.apple.com/join/dPRVGb4A)**

> **Disclaimer:** in our testing, Apple's on-device and cloud Foundation Models did not give very good results. We recommend a third-party API, such as [OpenCode Go](https://opencode.ai). The fireworks demo and the version control screenshots use DeepSeek V4.1 Flash through OpenCode Go. The counter project screenshots were made with Apple's on-device model.

![A tour of Agentic SwiftPM on iPad](docs/screenshots/tour.gif)

| Start a project | Ask for a change |
| --- | --- |
| ![Launch screen](docs/screenshots/home.png) | ![Empty chat](docs/screenshots/chat.png) |
| **See what changed** | **Edit by hand** |
| ![Reply with a diff of the change](docs/screenshots/changes.png) | ![Code editor](docs/screenshots/code.png) |
| **Approve web access** | **Choose an AI service** |
| ![Web search permission prompt](docs/screenshots/permission.png) | ![Settings](docs/screenshots/settings.png) |

## Demo on a real iPad

Two prompts build a fireworks show that runs in Swift Playground. The GIF is sped up; [watch the video](docs/demo/ipad/fireworks-ipad.mp4) for more detail.

![Building a fireworks show on an iPad with two prompts](docs/demo/ipad/fireworks-ipad.gif)

![The finished fireworks show](docs/demo/ipad/06-grand-finale.png)

## Version control

Every change can be checked and taken back, with no Git knowledge needed. Versions are saved on the device only.

- **Change history:** see what each AI change did, line by line, and undo it.
- **Saved versions:** name a working version and compare it with your current files.
- **Restore:** preview a restore, then choose which files to bring back.

![Change history showing the lines one AI change added, with undo](docs/screenshots/version-history.png)

| Compare versions | Preview a restore |
| --- | --- |
| ![Versions screen comparing a saved version with current files](docs/screenshots/version-compare.png) | ![Restore preview with a changed file selected](docs/screenshots/version-restore.png) |

## Getting started

You need Xcode 27 or later, and iPadOS or iOS 27 or later on a device or in Simulator.

1. Clone the repository and open `Agentic SwiftPM.xcodeproj`. Xcode fetches the Swift packages on first open.
2. Run the Agentic SwiftPM scheme. The app writes directly to the project you open in it.

To run on your own device, change these in the target's **Signing & Capabilities** tab:

- **Team**: choose your own.
- **Bundle Identifier**: use one that you own.
- **Private Cloud Compute**: Apple grants `com.apple.developer.private-cloud-compute` to individual accounts on request. Without it, remove that key from `Agentic SwiftPM.entitlements`. Apple Cloud is then unavailable.

No API key is included. Add your own in **Settings**, or use Apple On-Device.

## Workspace

1. Choose **New Project** and start from Blank, Tap Counter, Quiz or Drawing Pad. New projects are saved in the app's folder, shown in Files under On My iPad. To use an existing Swift Playgrounds app ending in `.swiftpm`, choose it in the file browser on the launch screen. **Recents** lists projects you opened lately.
2. Projects open in **Chat**. Switch to **Code** to edit by hand. The sidebar lists chats or files, and the side panel shows changes or the chat. Use **Projects** in the sidebar to switch projects, open another one, or return to the launch screen with **All Projects**. Active tasks keep running.
3. **Apple On-Device** is the default for new users and anyone without saved settings. Existing service choices are preserved. On supported devices with Apple Intelligence enabled, it works offline without a key. You can edit projects without AI. To change services, open **Settings** from the launch screen or the toolbar menu.

   If Apple On-Device runs out of context, stalls on file access questions, or reaches 32 steps, **Up Next** opens with retry options. When available, **Use Apple Cloud for This Task** sends the request, recent chat, attachments and requested project files to Apple Private Cloud Compute. Review any completed changes first. The retry keeps the same task and undo history. Later tasks, including **Apply Fix**, keep their own provider. To stay local, choose **Stay On-Device and Edit** or **Review Error Again** to revise the request in a new chat. Selecting Cloud in Settings separately makes it the ongoing preference. Cloud requires network access, has a daily quota, and needs the Apple-granted `com.apple.developer.private-cloud-compute` entitlement.

   **OpenCode Go** uses `deepseek-v4.1-flash`. **Advanced** accepts a custom Chat Completions base URL and model ID. Remote endpoints require HTTPS. The client appends `/chat/completions` to the base URL. Type or paste the key, or choose **Scan QR Code** to read it from a code that contains only the key. A scanned key is checked and saved like a pasted one, and camera pictures are not saved. **Check Connection** tests the service without project data. Provider charges may apply.

   **ChatGPT is hidden in current builds.** To show it, set `offersChatGPT` to `true` in `Provider.swift`. The rest of this section applies when it is shown.

   Choose **ChatGPT** to use your own ChatGPT account, with no key. **Sign In with ChatGPT** opens OpenAI's page in a private browser sheet; the app never sees your password. It needs a Go, Plus, Pro or Business plan and shares that plan's limits with ChatGPT. ChatGPT is for ages 13 and over, and under 18 needs a parent's permission. **Sign Out** removes the account from the device, so use it on a shared iPad.

   This uses OpenAI's [Sign in with ChatGPT](https://developers.openai.com/siwc/token-sharing-open-source) preview, which OpenAI offers without approval for open-source and locally hosted apps only. Its documentation does not mention iPad apps, so confirm with OpenAI before distributing the app. Paid or closed-source versions must apply to OpenAI first.
4. Choose what the AI should do in the message box.

| Choice | Use |
| --- | --- |
| Ask | Get an explanation. Nothing changes. |
| Plan | Work out the steps. **Build This Plan** then submits a separate Build task. |
| Build | Create text files in existing folders and replace unique text after reading the file. The reply covers what changed, how it works, and something to try. |
| Fix My Error | Explain a Swift Playgrounds compiler error. Files stay unchanged until you choose **Apply Fix**. |
| Check | Look for mistakes and missing tests. Nothing changes. |

Type `/fix`, `/ask`, `/plan`, `/build` or `/check` followed by a space and a message. `/agent` and `/review` still work. Type `@` and choose a file, or use the plus button. In Code, select text and use **Explain This** or **Attach**. This captures the exact selected text, even before saving. The AI flags outdated excerpts. The editor autosaves after a short delay.

In **Plan**, questions appear above the message box when the model returns structured choices. Pick one or several options, turn a setting on or off, choose a number, or type your own answer. Some questions show an example that changes with your answer. Use **Next** and **Back** to review your answers, then **Submit** to send them together. Collapse the card and choose **Answer** to resume later. Sending a new message replaces the pending questions. Plain replies stay in chat. Only a structured, finished plan offers **Build This Plan**. The chat shows “Build this plan” and remembers which plan you chose, even when newer messages arrive before the task starts.

In **Build**, Apple On-Device can list, search and read project files without asking. If it pauses to ask about file access, the app continues in the same session. The app shows tool progress and the final answer. Questions about design choices still appear in chat. If the model keeps asking without using tools, **Up Next** offers recovery options. Cloud use still requires approval.

Choose **Fix My Error** before adding a screenshot. Paste the error, choose a screenshot from Photos or Files, or use **Paste Picture**. The app reads screenshots locally. Review and correct the text in the message box and remove personal details before sending. Only the reviewed text from the screenshot goes to the model. If recognition fails, type the message or try a clearer image.

When the AI has inspected the code and proposed a fix, **Apply Fix** submits a separate Build task. It can edit only the files inspected during diagnosis. If those files change, choose **Review Error Again** in Up Next to request a new explanation. After a change, use **See Changes**, **Undo**, or **Run Again**. Tap Run in Swift Playgrounds to check the result.

In other modes, the plus button can attach up to four pictures to a message: from Photos, from Files, or a copied one. They are shrunk before sending, and location and camera details are removed. The AI service must accept images. Do not share photos of people or anything showing personal details.

### Install and use AI skills

1. Open **Settings → Skills**. Paste a public HTTPS GitHub repository, folder, Markdown file or raw Markdown link and tap **Preview GitHub link**. You can also choose a local Markdown or ZIP file. For private repositories, export the files yourself and use the local picker.
2. Review the instructions and supporting files. Select individual skills or **Select All**. **Show Other Markdown Files** reveals ordinary Markdown. Fill in missing names and descriptions. Describe when the skill should be used and include words you expect to type.
3. Tap **Install**. When a name is already in use, **Replace** updates it across projects, **Keep Both** adds a numbered copy, and **Skip** leaves it alone. Swipe left on an installed skill to remove it everywhere.
4. In chat, choose **+ → Skills** to pin a skill. Tap a pin to unpin it. Pins stay in that chat. For each message the app matches words locally and offers the AI up to four other relevant skills. The reply shows which ones it activated.

Only import instructions you trust. Your chosen service receives pinned instructions and shortlisted names and descriptions. It can request shortlisted instructions and read files from active skills. The app keeps instructions for queued messages tied to the version selected when you sent them. Removing a skill stops pending requests that reference it. Skip those requests and send them again.

A standard skill has a UTF-8 `SKILL.md` with a name and description between `---` lines. Package its `references/` and `assets/` folders alongside it. The AI can read UTF-8 resources, including code templates. Binary files are retained but the text tool cannot display them. The app never executes bundled scripts.

GitHub preview downloads one repository snapshot, even for a folder or file. Use a smaller ZIP if the repository exceeds the limits. The importer accepts up to 24 MiB per download, 4,096 ZIP entries, 8 MiB per extracted file and 48 MiB expanded. Individual Markdown instructions must be at most 1 MiB. Avoid symbolic links and paths outside the archive.

### Research in Ask and Build

Try “Cari tahu update SwiftUI di WWDC 2026 lalu buatkan sample codenya”. Ask shows a sample in chat. Build can add a Swift file to the open project. Open the cited page to check availability and test the example in your SDK. Conference examples can use names from prerelease SDKs.

**Web search in Debug and Release builds.** General questions start with You.com, technical questions with Exa, and explicit deep research with Tavily. They use keyless remote services over HTTPS with no separate backend. Free limits and availability can change. Review provider terms and age restrictions before distribution to students.

| Question | First | Second | Third |
| --- | --- | --- | --- |
| General | You.com | Exa | Tavily |
| Technical | Exa | You.com | Tavily |
| Deep research | Tavily | Exa | You.com |

The app switches on errors, timeout, quota limits or insufficient evidence. Each external attempt gets at most 5 seconds. The native crawler gets up to 20 seconds as the final fallback. The shared 35-second search deadline starts after consent. Model generation is separate. Deep research asks for at least two distinct URLs. A supplied public HTTPS link goes straight to the reader.

Choose **Allow for This Task**, **Always Allow**, or **Deny**. Turn off **Settings → Web search → Always allow web search** to restore the prompt. The old local permission does not enable third-party search. Review the keywords before allowing search. All three services may receive them. Automatic filtering is imperfect. Keep sensitive details out of web requests. Websites receive page requests. Cloud models receive relevant excerpts. The client does not attach project files, model keys or conversation history to search requests.

The native crawler starts at Apple Developer, Swift.org, MDN, Wikipedia and GitHub Docs. It checks site exclusions, reads static HTML, follows links up to two levels deep and limits each crawl to 12 visits and each response to 1 MB. It uses a local index of up to 80 recent results from the last seven days to rediscover pages. External search results stay out of that index. Excerpts may be retained in task history.

Coverage depends on accessible links. If the agent needs more evidence, paste a documentation excerpt or send a public HTTPS link in the same chat. Plan, Check and Fix My Error do not use the web tool.

### Build → Run → Fix

Choose **Run** beside the latest completed change in chat. Run saves open edits. The first Run sends the project to Swift Playground. Repeat runs for the same project try to switch back without opening another window. If Swift Playground shows the wrong project or you closed its window, choose **Reopen Project in Swift Playground** from the toolbar menu. If an **Open In** menu appears, choose Swift Playgrounds. **Tap Run inside Swift Playgrounds** to try the app. If saving or opening fails, resolve the problem and try Run again.

Swift Playground can't open projects sent from outside the Agentic SwiftPM folder, such as those in iCloud Drive. For these, the toolbar button says **Run Copy**. It opens a local copy named “*Project* - Run” from the **Run Previews** folder. Keep editing the original here. Each Run refreshes the copy and, like other projects, switches back to its open window. Edits made to the copy in Swift Playground don't come back to the original. If the copy has been edited, Run stops instead of replacing it. Rename the copy in Files to keep those edits, then run again.

Answer **How did it go?** in split view or when you return to that chat. Opening the project or showing a menu never counts as a test result. The toolbar and Command-R still open the project without asking.

- **It worked** gives a local acknowledgment. Try another example.
- **I got an error** opens **Fix My Error**. Type the error or add a screenshot, check the text, then send it. Review the explanation before **Apply Fix**. Choose **Run Again** after the change.
- **Something isn’t right** opens **Ask**. Fill in what you expected and what happened, then send. Review the explanation before switching to **Build** to request an edit.
- **I haven’t tried it yet** dismisses the question, including after a canceled menu. Choose **Run** to bring it back.

Choosing an answer sends nothing and leaves project files alone. If you have a draft or attachment, open a new chat for the report or cancel to stay here. The question expires when you close the project or make a newer change in that chat.

| Keyboard shortcut | Action |
| --- | --- |
| Command-N | New chat |
| Return or Command-Return | Send message |
| Shift-Return | New line in the message (Return on the on-screen keyboard) |
| Command-Shift-I | Choose a file |
| Command-Option-B / Command-Option-R | Toggle sidebar / side panel |
| Command-S | Save the current file |
| Command-F | Find in the current file |
| Command-R | Save open files and switch to Swift Playground |
| Command-comma | Settings |

## Conversations and tasks

- Search chat titles and messages. Swipe or touch and hold a chat to rename, pin, archive or delete it. Cancel or finish pending tasks before deleting a chat. Deleting a chat leaves the project and its recovery checkpoints intact.
- **Edit in a New Chat** copies the earlier messages and puts a sent message back in the message box. **Try Again in a New Chat** sends it again. Both use the same project files. To revert files, use **Undo** or **History** separately.
- Each open package has one queue. Other projects run independently. Open **Up Next** to see the provider and task state. Use **Edit** to reorder or cancel waiting items. Stop the running task from any chat in the project.
- A task keeps its behavior, provider and model when submitted. The built-in provider and ChatGPT stream visible text. Custom endpoints return a complete response. The app waits for a complete model turn before executing tools. Requests have a five-minute inactivity timeout and a twenty-minute overall timeout. Each attempt allows up to 32 model steps. Chat history counts events, which also include status messages and errors.
- After a limit stop, choose **Retry with** the original model for another 32 steps, or select a different provider in chat or Settings and approve it in **Up Next**. The picker alone does not share your project. A new attempt starts from the original prompt and current files, keeps completed edits and undo history, and leaves other queued tasks alone.
- Temporary interruptions get up to two automatic retries. Persistent errors, stops and conflicts pause the affected queue. Review the task and its files before retrying, skipping or discarding work. Retries can incur charges.
- A running task continues after you leave the app, using an iPadOS continued-processing task with its own system progress banner. A notification says when the work is done or needs attention.
- Background execution is not guaranteed. Where the system refuses it (including Simulator), the app gets only a short grace period. If the system or the banner stops the background work, or the connection drops while you are away, the task waits and continues when you return. A repeated request can incur charges. **Stop** ends a task.
- If the app is closed, reopen the package and review the recovery prompt. Resuming can issue another provider request.

## Versions

Open **Versions** in the workspace toolbar menu in Chat or Code. Review the included files, name the first version and choose **Save First Version**. Later, expand a changed file to see added and removed lines. **Save All Changes** records the current text files together, including manual edits, AI edits and changes made in Swift Playgrounds. Refresh after editing in another window.

Choose **Saved versions** to compare an earlier version with current files, or use **From** and **To** to compare two saved versions. With **Current files** selected as the destination, choose **Preview Restore**, select individual files or **Select All**, and review additions, replacements and deletions before confirming. Cancel leaves the files alone.

A restore saves a safety version before writing and adds a new version afterward. It keeps the earlier timeline and AI History. If interrupted, reopen Versions to check which files match the target. Review the remaining differences before retrying. Recreate any missing parent folders first.

Each project's Git history stays in the app's Application Support folder on this device. It uses a single private branch, leaves existing Git repositories alone and does not sync with iCloud or GitHub. The first version starts when you save it. Versions covers eligible UTF-8 text files up to 1 MB each. Check skipped items and keep separate backups for assets and other excluded files. Saved source can contain sensitive information.

## Recovery and privacy

Use **History** to inspect the files changed by an earlier task. **Undo changes** compares files and unsaved drafts with checkpoints. Choose how to resolve conflicts and confirm the complete list. The next message in the chat tells the AI which changes were undone, so it doesn't add them back unless asked. Restoring can discard later edits or delete a file created by the selected task. Writes are coordinated per file. An external edit or I/O failure may interrupt recovery after some files have been restored. Keep independent backups.

The library remembers package access and verifies file identity. If a package moves and the app doesn't recognize it, open it from its new location. When it has the same app ID as a project that can't be found, the app asks whether it is the same one. Choose **Yes, Keep My History** to reconnect its chats and history, or **Start Fresh** if it is a different project. Keep older history only when the package at the old path is the original. The legacy journal remains available during migration.

The app keeps credentials in Keychain. For ChatGPT these are sign-in tokens, your email address and a random ID for this installation. Requests ask OpenAI not to store the reply. Project records, chats, drafts, queued prompts, pending requests, and checkpoint contents are stored locally in Application Support. Recent conversation messages, attachments and requested project contents go to the chosen provider. Switching providers requires consent before transferring previous context, except to Apple On-Device, which keeps everything on the iPad. Hidden files, common credential names, links and build directories are excluded. Ordinary source files can still contain sensitive text. Only attach material you intend to share. The AI is told to keep replies suitable for ages 12 to 18, but this is guidance to the model and not a content filter. Before using the app in a school, check the provider's minimum age, data terms and spending limits. Files must be UTF-8 text up to 1 MB each.

## Source layout

The Xcode target follows the folders under `Agentic SwiftPM/`.

| Folder | Responsibilities |
| --- | --- |
| `App/` | App entry point, window routing and background execution |
| `Features/Launch/` | Project browser, welcome screen, new project flow and launch animation |
| `Features/Studio/` | Workspace layout, editor, change review and version history |
| `Features/Chat/` | Conversation sidebar, transcript, composer and plan questions |
| `Features/Settings/` | Skill management, model selection, key scanning and ChatGPT sign-in views |
| `Core/Skills/` | GitHub and file imports, shared skill library, discovery and scoped resource access |
| `Core/Projects/` | Package access, recent projects, starters and version storage |
| `Core/Workspace/` | Editing state, conversations, task execution, recovery and undo |
| `Core/Providers/` | Model adapters, network clients, credentials and sign-in |

The command-line runners use SwiftPM to build ZIPFoundation from `Tests/Dependencies` and require network access for the first fetch. Both runners compile `Core/*/*.swift` on macOS. Place shared logic directly in a Core subfolder and keep iPad-specific views in Features. The test runner picks up `Tests/*Checks.swift`. Add related checks in an extension of `Checks` and call them from the runner in `Tests/Checks.swift`.

## How AI services connect

Every service runs in an Apple Foundation Models `LanguageModelSession`, with the same tools, queue, undo and recovery.

- `AppleAgent.swift` defines the Apple model profile and tools. `AppleSession.swift` runs the session. Calls from one reply run one at a time, in the order the model gave them.
- `RemoteModel.swift` makes OpenCode Go, Advanced and ChatGPT available as a `LanguageModel`. It passes a reply to the session only once it is complete and checked. `Client` in `Client.swift` sends the requests.
- `Responses.swift` translates for ChatGPT, which needs its own reply items back unchanged. They are kept beside the session and saved with the task.

An interrupted web service task is saved as Chat Completions messages, and an Apple task as session history.

## Verification

For the offline token benchmark, run `bash Benchmarks/run.sh > /tmp/agentic-replay.csv`. See the [token efficiency audit](Benchmarks/README.md) for baseline results and measurement limits.

Run `bash Tests/run.sh` on macOS with Xcode and Python 3. The suite compiles the core Swift files, creates disposable packages, and uses loopback Chat Completions, Responses and sign-in fixtures without real credentials. It needs port 1455, 1457 or 1459 to be free.

For device validation, repeat these checks with two disposable projects in both On My iPad and iCloud Drive.

1. In On My iPad, create a project from each starter, tap Run, then edit it here. Confirm Swift Playgrounds shows the same files and not a copy. For the iCloud Drive project, confirm **Run Copy** opens the “- Run” copy and that a repeat Run shows the latest edit. Repeat Run from chat and with Command-R. Check the window count and confirm the latest edit appears. Close the Playground window and test **Reopen Project in Swift Playground**.
2. Open the same package directly, through its parent, and in another window. Confirm a shared queue. Verify that same-named packages in different locations remain independent.
3. Switch between Chat and Code, resize panels, use split view, rotate, and try the keyboard shortcuts. Check the draft, selection, active chat and progress.
4. Run Plan → Build This Plan → Check while the other project works. Verify that the read-only modes do not save or change files. Build the edited project in Swift Playgrounds.
5. Modify a file outside the app, preview selective undo, cancel, then resolve a conflict. Verify the unrelated changes survive.
6. Interrupt after a write, reopen, review the paused queue, and resume. Check for duplicate changes. Move the package and confirm that opening it from the launch screen keeps its history. Then copy it, delete the original, open the copy, and confirm the app offers to keep the history.
7. In a disposable Tap Counter project, introduce a misspelled variable and run it. Try both pasted text and a screenshot in Fix My Error. Correct the preview and verify the explanation leaves the code untouched. Change the file externally and confirm Apply Fix pauses. Repeat with a fresh explanation, apply once, run the same package again, and undo. Check an unrelated edit survives.
8. On an eligible iPad, try a request larger than the local context window. Decline cloud use, then repeat and approve it. Verify a queued local task stays local, including after relaunch. Check the unavailable and quota messages on a device where those conditions apply.
9. Sign in with a paid ChatGPT plan. Run a Build with several edits, undo it, then stop another Build partway and choose **Try again**. The automated tests use a stand-in for ChatGPT, so only this checks the real service.


### Quiz walkthrough on iPad

1. Build a quiz that awards one point per correct answer. Use chat **Run**, cancel the menu if available, and dismiss the question. Run again in split view, answer correctly and choose **It worked**. Check that no message was sent.
2. Ask Build to introduce a misspelled score variable. Run, choose **I got an error**, and review the recognized screenshot text. Send, then type unsent notes before **Apply Fix**. Confirm **Run Again** opens the same project and preserves the notes.
3. Build a version that increments twice. Choose **Something isn’t right**. In Ask, enter “I expected one point. One correct answer added two.” Confirm the explanation leaves files alone. Request a Build to correct it and run again.
4. Repeat with a draft and with a picture attached. Cancel the new chat prompt, then accept it. Confirm the original composer stays intact. Switch chats and projects during opening, tap Run repeatedly, and check that only the originating chat shows one question. Close and reopen the project to check that it expires.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). To report a security problem, see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). The app uses [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) (MIT), [swift-markdown](https://github.com/swiftlang/swift-markdown) (Apache 2.0) and [swift-cmark](https://github.com/swiftlang/swift-cmark) (BSD and MIT), each under its own license.

Apple, iPad, Swift and Swift Playgrounds are trademarks of Apple Inc. This project is not affiliated with or endorsed by Apple or any AI or search provider.
