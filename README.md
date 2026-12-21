# krabb: a blocked task reads as WORKING over A2A

Minimal reproduction for [krabb](https://github.com/krabblab/krabb) v0.1.2.

When a task stops and waits for its owner (status `blocked` with no pending approval, here
after the model asks for a tool that doesn't exist), `krabb a2a serve` keeps answering
`GetTask` with `TASK_STATE_WORKING`, without a message. An A2A caller can't tell that the
task will never finish on its own.

## Run it

Linux (x86_64 or aarch64), `curl` and `python3`:

```sh
./repro.sh
```

It downloads krabb's release (checking `SHA256SUMS`) into a temporary folder, starts a
scripted OpenAI-compatible model on loopback (no paid calls), the daemon and
`krabb a2a serve`, sends one message as an A2A client and polls `GetTask` for a minute.
`KRABB_VERSION`, `MODEL_PORT` and `A2A_PORT` change the defaults (0.1.2, 28800, 28788).

## What happens

```
60s: {"result":{"id":"task-…","status":{"state":"TASK_STATE_WORKING"}}}
…
status: blocked
```

## Expected

`GetTask` shows that the task stopped: `TASK_STATE_INPUT_REQUIRED` (the owner must act)
or `TASK_STATE_FAILED`, with the reason as the status message. The daemon already has it:
the remote task view carries `reason` (`krabb-runtime/src/ipc/remote.rs`, `stopped`), and
`a2a_task` in `krabb-plugins/a2a/src/server.rs` maps every state it doesn't name, `blocked`
included, to `TASK_STATE_WORKING` and drops the reason.

## Files

- `repro.sh`: the whole reproduction.
- `fake_model.py`: the scripted model; every completion asks for `web_search_that_does_not_exist`.
