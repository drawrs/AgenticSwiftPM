# Agentic SwiftPM

Open `Agentic SwiftPM.xcodeproj` in Xcode and run the Agentic SwiftPM scheme on iPadOS 27 or later. Installing on a device requires a valid signing identity. Use a disposable package for the first run. The editor and the Agent task behavior write directly to the original project.

## Workspace

1. Choose **Open Project** for a Swift Playgrounds app ending in `.swiftpm`, or **Open Folder** for its immediate parent. Use the project menu to open another package or return to the library. Switching projects leaves active tasks running.
2. Projects open in **Agent** mode. Use the left sidebar for chats, the right panel for changes and files, and **Editor** for manual changes. Drag a divider to resize, double-tap to reset, or use the sidebar buttons to collapse panels. On a narrow screen, buttons open hidden panels on demand. The app remembers preferred widths separately for each mode.
3. Configure **Settings** with an OpenCode Go key or a custom Chat Completions base URL and model ID. The built-in model is `deepseek-v4.1-flash`. Remote endpoints require HTTPS. The client appends `/chat/completions` to the base URL. **Test tool calling** sends two requests without project data. Provider charges may apply.
4. Choose a behavior and model in the composer. Workspace mode controls what is visible. Task behavior controls which tools the model may use.

| Behavior | Use |
| --- | --- |
| Ask | Explore project code without making edits. |
| Plan | Discuss requirements and propose steps. **Implement plan** submits a separate Agent task. |
| Agent | Create text files in existing folders and replace unique text after reading the file. |
| Review | Look for defects and missing tests without editing files. |

Use `/ask`, `/plan`, `/agent`, or `/review` followed by a space and a prompt. Type `@` and choose a file or use **Add file**. File references resolve when work starts. **Add selection** in Editor captures the exact selected text, even before saving. The agent flags outdated excerpts. The editor autosaves after a short delay. Use Swift Playgrounds to build and run the edited app.

| Keyboard shortcut | Action |
| --- | --- |
| Command-N | New chat |
| Command-Return | Submit prompt |
| Command-Shift-I | Choose a file |
| Command-Option-B / Command-Option-R | Toggle left / right panel |
| Command-S | Save the current editor document |
| Command-comma | Settings |

## Conversations and tasks

- Search chat titles and messages. Use the chat menu to rename, pin, archive or delete a conversation. Cancel or finish pending tasks before deleting a chat. Deleting a chat leaves the project and its recovery checkpoints intact.
- Edit a sent prompt to prepare a draft in a branch. Regenerate submits the prompt in a branch. Both use the same project files. To revert files, use **Task history** separately. A branch retains a copy of earlier messages.
- Each open package has one queue. Other projects run independently. Open the queue to see the provider and task state. Use **Edit** to reorder or cancel waiting items. Stop the running task from any chat in the project.
- A task keeps its behavior, provider and model when submitted. The built-in provider streams visible text. Custom endpoints return a complete response. The app waits for a complete model turn before executing tools. Requests have a five-minute inactivity timeout and a twenty-minute overall timeout. Each task allows up to 32 model steps.
- Temporary interruptions get up to two automatic retries. Persistent errors, stops and conflicts pause the affected queue. Review the task and its files before retrying, skipping or discarding work. Retries can incur charges.
- When all windows become inactive, the app saves progress and pauses queue advancement. Returning to the app allows uninterrupted work to continue. Background execution is not guaranteed. After relaunch, reopen the package and review the recovery prompt. Resuming can issue another provider request.

## Recovery and privacy

Use **Task history** to inspect the files changed by an earlier task. **Review undo** compares files and unsaved drafts with checkpoints. Choose how to resolve conflicts and confirm the complete list. Restoring can discard later edits or delete a file created by the selected task. Writes are coordinated per file. An external edit or I/O failure may interrupt recovery after some files have been restored. Keep independent backups.

The library remembers package access and verifies file identity. If a package moves or access expires, use **Locate Project** or **Locate Folder**. Confirm that you selected the original project before reconnecting its history. Import legacy checkpoints only when the package at the old path is the original. The legacy journal remains available during migration.

The app keeps credentials in Keychain. Project records, chats, drafts, queued prompts, pending requests, and checkpoint contents are stored locally in Application Support. Recent conversation messages, attachments and requested project contents go to the chosen provider. Switching providers requires consent before transferring previous context. Hidden files, common credential names, links and build directories are excluded. Ordinary source files can still contain sensitive text. Only attach material you intend to share. Files must be UTF-8 text up to 1 MB each.

## Verification

Run `bash Tests/run.sh` on macOS with Xcode and Python 3. The suite compiles the core Swift files, creates disposable packages, and uses a loopback Chat Completions fixture without real credentials.

For device validation, repeat these checks with two disposable projects in both On My iPad and iCloud Drive.

1. Open the same package directly, through its parent, and in another window. Confirm a shared queue. Verify that same-named packages in different locations remain independent.
2. Switch modes, drag and reset panels, use split view, rotate, and try the keyboard shortcuts. Check the draft, selection, active chat and progress.
3. Run Plan → Implement plan → Review while the other project works. Verify that the read-only modes do not save or change files. Build the edited project in Swift Playgrounds.
4. Modify a file outside the app, preview selective undo, cancel, then resolve a conflict. Verify the unrelated changes survive.
5. Interrupt after a write, reopen, review the paused queue, and resume. Check for duplicate changes. Move the package and confirm the library reconnects or offers manual recovery.
