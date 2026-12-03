# Backend test mechanics

- A test that drives a workpool job uses `vi.useFakeTimers()` with every timer faked, then `await t.finishAllScheduledFunctions(vi.runAllTimers)`. The pool waits on timers between steps, and with only `Date` faked its loop keeps polling and never goes idle. Pass a higher `maxIterations` (the second argument) when a test runs out every retry.
- A test that waits for a presence timeout (a game screen or typing that stopped its heartbeats) calls `vi.useFakeTimers()` before the first heartbeat, then `await t.finishAllScheduledFunctions(vi.runAllTimers)`. The component's disconnect worker sleeps on a scheduled function, and one scheduled while only `Date` was faked waits on the real clock.
