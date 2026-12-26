# Agentic SwiftPM

An app for students aged 12 to 18 to make Swift Playgrounds apps with help from AI. The AI makes a change, then explains it. Students can see, edit and undo every change.

Open `Agentic SwiftPM.xcodeproj` in Xcode and run the Agentic SwiftPM scheme on iPadOS or iOS 27 or later. Installing on a device requires a valid signing identity. The app writes directly to the open project.

## Workspace

1. Choose **New Project** and start from Blank, Tap Counter, Quiz or Drawing Pad. New projects are saved in the app's folder, shown in Files under On My iPad. To use an existing Swift Playgrounds app ending in `.swiftpm`, choose **Open Project**, or **Open Folder** for its immediate parent.
2. Projects open in **Chat**. Switch to **Code** to edit by hand. The sidebar lists chats or files, and the side panel shows changes or the chat. Use **Projects** in the sidebar to switch projects; active tasks keep running.
3. Connect an AI service in **Settings**. The default service is OpenCode Go with the model `deepseek-v4.1-flash`. **Advanced** accepts a custom Chat Completions base URL and model ID. Remote endpoints require HTTPS. The client appends `/chat/completions` to the base URL. **Check Connection** sends two requests without project data. Provider charges may apply. Making and editing projects works without a key.

   Choose **Apple** instead to use Apple's Foundation Models, with no key. **On-device** runs on the iPad, works offline and sends nothing anywhere; it has a small memory, so keep to short questions and small changes. **Cloud** uses Private Cloud Compute, needs the internet and has a daily limit. Both need a device with Apple Intelligence turned on. Cloud also needs the `com.apple.developer.private-cloud-compute` entitlement, which Apple must grant to the signing team.
   Choose **ChatGPT** to use your own ChatGPT account, with no key. **Sign In with ChatGPT** opens OpenAI's page in a private browser sheet; the app never sees your password. It needs a Go, Plus, Pro or Business plan and shares that plan's limits with ChatGPT. ChatGPT is for ages 13 and over, and under 18 needs a parent's permission. **Sign Out** removes the account from the device, so use it on a shared iPad.

   This uses OpenAI's [Sign in with ChatGPT](https://developers.openai.com/siwc/token-sharing-open-source) preview, which OpenAI offers without approval for open-source and locally hosted apps only. Its documentation does not mention iPad apps, so confirm with OpenAI before distributing the app. Paid or closed-source versions must apply to OpenAI first.
4. Choose what the AI should do in the message box.

| Choice | Use |
| --- | --- |
| Ask | Get an explanation. Nothing changes. |
| Plan | Work out the steps. **Build This Plan** then submits a separate Build task. |
| Build | Create text files in existing folders and replace unique text after reading the file. The reply covers what changed, how it works, and something to try. |
| Check | Look for mistakes and missing tests. Nothing changes. |

Type `/ask`, `/plan`, `/build` or `/check` followed by a space and a message. `/agent` and `/review` still work. Type `@` and choose a file, or use the plus button. In Code, select text and use **Explain This** or **Attach**. This captures the exact selected text, even before saving. The AI flags outdated excerpts. The editor autosaves after a short delay.

The plus button can also attach up to four pictures to a message: from Photos, from Files, or a copied one. They are shrunk before sending, and location and camera details are removed. The AI service must accept images. Do not share photos of people or anything showing personal details.

**Run** saves open files and hands the project to the system. If an **Open in** menu appears, choose Swift Playgrounds, then tap Run; other apps cannot start it for you.

| Keyboard shortcut | Action |
| --- | --- |
| Command-N | New chat |
| Return or Command-Return | Send message |
| Shift-Return | New line in the message (Return on the on-screen keyboard) |
| Command-Shift-I | Choose a file |
| Command-Option-B / Command-Option-R | Toggle sidebar / side panel |
| Command-S | Save the current file |
| Command-F | Find in the current file |
| Command-R | Save open files and send the project to Swift Playground |
| Command-comma | Settings |

## Conversations and tasks

- Search chat titles and messages. Swipe or touch and hold a chat to rename, pin, archive or delete it. Cancel or finish pending tasks before deleting a chat. Deleting a chat leaves the project and its recovery checkpoints intact.
- **Edit in a New Chat** copies the earlier messages and puts a sent message back in the message box. **Try Again in a New Chat** sends it again. Both use the same project files. To revert files, use **Undo** or **History** separately.
- Each open package has one queue. Other projects run independently. Open **Up Next** to see the provider and task state. Use **Edit** to reorder or cancel waiting items. Stop the running task from any chat in the project.
- A task keeps its behavior, provider and model when submitted. The built-in provider and ChatGPT stream visible text. Custom endpoints return a complete response. The app waits for a complete model turn before executing tools. Requests have a five-minute inactivity timeout and a twenty-minute overall timeout. Each task allows up to 32 model steps.
- Temporary interruptions get up to two automatic retries. Persistent errors, stops and conflicts pause the affected queue. Review the task and its files before retrying, skipping or discarding work. Retries can incur charges.
- A running task continues after you leave the app, using an iPadOS continued-processing task with its own system progress banner. A notification says when the work is done or needs attention.
- Background execution is not guaranteed. Where the system refuses it (including Simulator), the app gets only a short grace period. If the system or the banner stops the background work, or the connection drops while you are away, the task waits and continues when you return. A repeated request can incur charges. **Stop** ends a task.
- If the app is closed, reopen the package and review the recovery prompt. Resuming can issue another provider request.

## Recovery and privacy

Use **History** to inspect the files changed by an earlier task. **Undo changes** compares files and unsaved drafts with checkpoints. Choose how to resolve conflicts and confirm the complete list. Restoring can discard later edits or delete a file created by the selected task. Writes are coordinated per file. An external edit or I/O failure may interrupt recovery after some files have been restored. Keep independent backups.

The library remembers package access and verifies file identity. If a package moves or access expires, use **Find Project** or **Find Its Folder**. Confirm that you selected the original project before reconnecting its history. Keep older history only when the package at the old path is the original. The legacy journal remains available during migration.

The app keeps credentials in Keychain. For ChatGPT these are sign-in tokens, your email address and a random ID for this installation. Requests ask OpenAI not to store the reply. Project records, chats, drafts, queued prompts, pending requests, and checkpoint contents are stored locally in Application Support. Recent conversation messages, attachments and requested project contents go to the chosen provider. Switching providers requires consent before transferring previous context, except to Apple On-Device, which keeps everything on the iPad. Hidden files, common credential names, links and build directories are excluded. Ordinary source files can still contain sensitive text. Only attach material you intend to share. The AI is told to keep replies suitable for ages 12 to 18, but this is guidance to the model and not a content filter. Before using the app in a school, check the provider's minimum age, data terms and spending limits. Files must be UTF-8 text up to 1 MB each.

## Verification

Run `bash Tests/run.sh` on macOS with Xcode and Python 3. The suite compiles the core Swift files, creates disposable packages, and uses loopback Chat Completions, Responses and sign-in fixtures without real credentials. It needs port 1455, 1457 or 1459 to be free.

For device validation, repeat these checks with two disposable projects in both On My iPad and iCloud Drive.

1. Create a project from each starter, tap Run, then edit it here. Confirm Swift Playgrounds shows the same files and not a copy.
2. Open the same package directly, through its parent, and in another window. Confirm a shared queue. Verify that same-named packages in different locations remain independent.
3. Switch between Chat and Code, resize panels, use split view, rotate, and try the keyboard shortcuts. Check the draft, selection, active chat and progress.
4. Run Plan → Build This Plan → Check while the other project works. Verify that the read-only modes do not save or change files. Build the edited project in Swift Playgrounds.
5. Modify a file outside the app, preview selective undo, cancel, then resolve a conflict. Verify the unrelated changes survive.
6. Interrupt after a write, reopen, review the paused queue, and resume. Check for duplicate changes. Move the package and confirm the library reconnects or offers manual recovery.
