# Connector preparation deadline

Before sending a message, `ConnectorTools.prepare` starts connector discovery and
waits at most six seconds by design. The old task-group race selected the deadline,
cancelled its children, then waited for the child awaiting `work.value` to finish
anyway. A slow connector therefore held the message until discovery completed.

The replacement waits on an `AsyncStream` finished by either discovery or the
deadline. Cancellation also ends the stream wait. Discovery remains independent
and may populate tools for a later message; the per-message deadline is cancelled
when no longer needed.

## Regression evidence

App-hosted tests run on an iPhone Simulator with iOS 27.3, without a network or a
connector account. A one-second stand-in refresh and a 20-millisecond preparation
deadline verify that the message proceeds while discovery is still unfinished,
and that discovery subsequently finishes without being cancelled. Further cases
cover a cancelled message and already-completed discovery.

- Old task-group implementation: three tests, two failures (deadline and cancel).
- Fixed implementation: three new tests and eight existing `ConnectorTests`
  passed, 11 total, with English test language and US region explicitly selected.
- The first combined run used the simulator's Chinese language and failed an
  existing English-only account-name assertion. Selecting the suite's expected
  language resolved that fixture mismatch; no naming or localization code changed.
- Full Node suite on the unchanged Node baseline: 402 passed, three failed and
  three skipped out of 408. Existing fixture failures are covered separately by
  PRs #829, #831 and #850.

No physical iPhone, real connector service or OAuth flow was exercised. No UI
layout or visible control changed.
