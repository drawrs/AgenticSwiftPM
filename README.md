# Agentic SwiftPM

Open `Agentic SwiftPM.xcodeproj` in Xcode and run the Agentic SwiftPM scheme on iPadOS 27 or later. The target uses the existing project's signing team. An installed copy on a device needs a valid signing identity.

## Edit a project

1. Choose **Open Project** and select an existing Swift Playgrounds app package ending in `.swiftpm`. If Files does not offer the package, choose **Open Folder** and select its immediate parent. Choose one project if several are present. The app edits the original.
2. Use the sidebar to open files or search. Text autosaves after a brief pause. Use Command-S to save immediately. The editor accepts UTF-8 text up to 1 MB per file.
3. Tap the provider row on the welcome screen or the gear in the workspace. Enter your OpenCode Go key, or choose **Custom** and supply a Chat Completions base URL, model ID and key. Use HTTPS for remote providers. The app appends `/chat/completions` to the base URL. **Test tool calling** uses two provider requests and no project data. Charges may apply.
4. Send a task in **Agent**. The model can list, search and read files, replace unique text and create files in existing directories. It applies changes automatically. The stop button cancels remaining work. A task has a limit of 32 model requests.
5. Use **Undo last task** to reverse agent edits. If a file has changed since the agent saved it, review it before choosing **Keep Current Version** or **Restore Checkpoint**. The latter discards later changes to that file.
6. Open the same package in Swift Playgrounds to build and run. Return to the editor to refresh, or use the project menu to refresh manually or close the project.

## Slow responses and timeouts

OpenCode Go streams progress as the model generates a reply. The app waits for a complete response before running tools. Each request allows five minutes of inactivity and twenty minutes overall. Custom endpoints keep the standard JSON response format.

If a request times out, use **Retry request** in the same open workspace to resend the interrupted model step with its previous tool results. This can incur another provider charge. Completed edits stay in the same undo checkpoint. Starting another task, undoing, clearing chat, or closing the workspace discards the pending retry.

## Data and limits

Provider keys live in Keychain. The default model is `opencode-go/deepseek-v4.1-flash`. Prompts and tool results, including project text, go to the selected provider. File exclusions cover hidden paths, common credential filenames, links, and build directories. They cannot detect all secrets inside ordinary source files. Use a trusted endpoint and remove embedded secrets first.

Checkpoints store before and after text locally in Application Support, keyed by project path. Moving a project can disconnect its history. Chat is held in memory for the open workspace. Keep independent backups. Undo operates on individual files and can finish partially.

## Verification

Run `Tests/run.sh` on macOS with Xcode and Python 3. It compiles the core Swift files, creates disposable projects, and tests against a loopback Chat Completions server without real credentials.

For a device check, use two disposable projects in the same folder. Repeat with On My iPad and iCloud Drive. Open one directly, change a visible label and run it in Swift Playgrounds. Repeat through the folder picker. Confirm the other project stays untouched. Change a file in Swift Playgrounds after an agent edit and verify undo preserves it. Close and reopen the original package to verify checkpoint recovery.

For a provider check, run **Test tool calling**, then ask the agent to add a settings view in the disposable project. Confirm that the agent creates the view and updates navigation. Run the result in Swift Playgrounds, then verify undo.
