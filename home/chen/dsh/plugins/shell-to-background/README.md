# Move running shell to background

Adds a **To background** button at the end of each running foreground shell command in the Web **Session panel → Background jobs** list.

## Use

1. Ask the agent to run a long command with the one-shot `bash` (or `pwsh`) tool.
2. Open the Session panel's **Background jobs** section. The running command is already listed there while the shell tool waits on it.
3. Press **To background** in that row. The button shows **Moving…** while the hand-over is in progress, then the row shows **Moved to background**. The process keeps running as a background job, the agent receives the output so far plus the job id, and it can continue or collect the job with its job tools. The button's accessible name and tooltip include the command.

The action is also available on a running foreground command that is still preparing its sandbox: the press waits for the process to be published, then hands it over. A command that is still preparing after ten seconds reports that it was not moved (the row can be retried from the same button) and leaves the wait untouched.

## Scope and limitations

- Supports the foreground path of the shipped one-shot `@deepseek-ai/dsh-tool-bash` and `@deepseek-ai/dsh-tool-pwsh` tools on the local execution host, with background jobs composed.
- The persistent `bash`/`pwsh` tools, terminal tools, commands targeting a remote execution host, and commands already started in the background have no such button.
- Only the owner page can use the action. The button does not appear while the command's wait is not owned by a foreground shell tool call.
- DSH 0.3.0-rc.4 has no public hand-over protocol for a running foreground shell wait. This plugin interposes on the job registry's `wait` for foreground shell tool calls and observes the shell executor's `execute` promise; it restores both when unloaded. Other plugins are unaffected in normal use, but a DSH upgrade that changes these internals may require an update. The declared compatible range is `^0.3.0-rc.4`.
- Disabling or removing the plugin restores stock behavior: foreground commands can only move to the background when their wait times out.
