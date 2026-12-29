#!/usr/bin/env node
// Model check of the iOS sync scheduler (PaeoniaSyncService). The promises it checks, the Swift each
// step stands for and how to change it are in .agents/skills/sync-scheduler-model/SKILL.md.

/** Each variant is the current code with one past fix taken out. */
const VARIANTS = {
  current: { expect: null },
  // stop() and a finished session handover freed the lock while a purge held it.
  "before-94befc2c7": { expect: "purgeExclusive", releaseFreesPurgeLock: true },
  // A write that failed offline waited out its retry date, and no run started on reconnect.
  "before-8c5bc6e17": { expect: "noStrandedWrite", offlineWritesWaitForRetry: true, reconnectRule: "none" },
  // Only a path going from offline to online started a run. An always-on VPN keeps it online.
  "before-5ef472cb2": { expect: "noStrandedWrite", reconnectRule: "offlineToOnline" },
  // runOnce checked only the session generation. A purge does not cancel its caller, so after its
  // cancelled pass it took a follow-up and started a pass the purge never waited for, and after
  // stop() and start() it freed the lock of the run start() began. Found in review of this model.
  "runOnce-ignores-schedule-generation": { expect: "purgeExclusive", runOnceIgnoresScheduleGeneration: true },
  // Nothing listened for the end of an upload that iOS carries, so its message waited for the next run.
  "uploads-end-unheard": { expect: "noStrandedWrite", uploadsEndUnheard: true },
  // A message whose file was there went before an earlier one whose file was still on its way.
  "later-writes-pass": { expect: "inOrder", laterWritesPass: true },
};

/**
 * How many times each outside event may happen. Every event in one search grows the state space
 * past what a CI run affords, so each promise gets a search whose events can break it.
 */
const SCENARIOS = {
  network: { writes: 2, networkChanges: 3, foregrounds: 1, stops: 1, sessionChanges: 0, purges: 0, runOnces: 0 },
  purge: { writes: 1, networkChanges: 1, foregrounds: 0, stops: 1, sessionChanges: 1, purges: 1, runOnces: 1 },
  // Every write has a file that iOS carries (UploadTransfers).
  uploads: { writes: 2, networkChanges: 2, foregrounds: 0, stops: 1, sessionChanges: 0, purges: 0, runOnces: 0, files: true },
};

/**
 * One actor turn of PaeoniaSyncService is one step here: the code between two `await`s runs
 * without another actor call in between. A task (`scheduledTask`, a session handover) moves
 * through its own steps, and other events may run between any two of them.
 */
function initialState() {
  return {
    lock: "free", // SyncRunLock
    followUp: null, // followUpReason
    started: false, // hasStarted
    session: 0, // which SyncSession is configured
    tasks: [], // scheduledTask runs (`drain`) and session handovers (`handover`)
    retryArmed: false, // retryTask
    writes: [], // LocalPendingSyncOperation rows
    reachable: true, // whether a request reaches the server now
    path: { online: true, route: 0 }, // NetworkPathSnapshot
    listening: false, // connectionTask exists
    uploadEnded: false, // an element of UploadTransfers.ends() that the actor has not read
    pathQueue: [], // path snapshots NWPathMonitor has yielded and the actor has not read
    previousPath: null, // `previous` in start()'s loop
    purge: "idle", // where purgeRelationshipAccess is
    used: { writes: 0, networkChanges: 0, foregrounds: 0, stops: 0, sessionChanges: 0, purges: 0, runOnces: 0 },
    violation: null,
  };
}

const clone = (value) => structuredClone(value);
const pendingWrites = (s) => s.writes.filter((write) => !write.sent);

/** `releaseRunLock`. A purge keeps the lock, unless the variant predates 94befc2c7. */
function releaseRunLock(s, v) {
  if (s.lock === "run" || s.lock === "handover" || (v.releaseFreesPurgeLock && s.lock === "purge")) s.lock = "free";
}

/** `requestFollowUp(for:)`. */
function requestFollowUp(s, reason) {
  if (reason === "reconnected") s.followUp = "reconnected";
  else if (reason === "localChange") s.followUp = s.followUp ?? "localChange";
}

/** Marks every task's captured `scheduleGeneration` (and optionally `sessionGeneration`) stale. */
function bumpGenerations(s, { session }) {
  for (const task of s.tasks) {
    task.scheduleCurrent = false;
    if (session) task.sessionCurrent = false;
  }
}

/** `scheduleSync(reason:)`. */
function scheduleSync(s, reason) {
  if (s.lock !== "free") return requestFollowUp(s, reason);
  if (s.session === null) return;
  s.lock = "run";
  s.followUp = null;
  bumpGenerations(s, { session: false });
  for (const task of s.tasks) if (task.caller === "scheduled") task.cancelled = true; // scheduledTask?.cancel()
  s.retryArmed = false;
  s.tasks.push(newDrain(s, "scheduled", reason));
}

function newDrain(s, caller, reason) {
  return { kind: "drain", caller, reason, at: "loop", cancelled: false, pipelineCancelled: false, lastCancelled: false, scheduleCurrent: true, sessionCurrent: true, session: s.session, ran: false };
}

/**
 * Cancels `scheduledTask` and every task in `activePipelineTasks`, and returns the tasks a caller
 * then awaits. A runOnce caller's own task is not cancelled: only its pipeline, while one runs.
 */
function cancelSyncWork(s) {
  const awaited = [];
  for (const task of s.tasks) {
    if (task.caller === "scheduled") task.cancelled = true;
    if (task.caller === "runOnce" && task.at === "push") task.pipelineCancelled = true;
    if (task.caller !== "runOnce" || task.at === "push") awaited.push(task);
  }
  return awaited;
}

/**
 * finishScheduledSync, then scheduleRetryIfNeeded. The retry check reads the write store before
 * it arms the timer. The model takes both in one step.
 */
function finishDrain(s, index, v) {
  const [me] = s.tasks.splice(index, 1);
  const current = ownsRun(me, s, v);
  if (current) releaseRunLock(s, v);
  if (current && me.ran && !me.cancelled && !me.lastCancelled) scheduleRetryIfNeeded(s);
}

/** The generation checks in drainSyncRuns, runOnce and finishScheduledSync. */
function ownsRun(task, s, v) {
  const scheduleCurrent = task.scheduleCurrent || (task.caller === "runOnce" && v.runOnceIgnoresScheduleGeneration);
  return scheduleCurrent && task.sessionCurrent && task.session === s.session;
}

/** `configure(session:)` with a session other than the current one. */
function configure(s, session, v) {
  s.session = session;
  bumpGenerations(s, { session: true });
  const awaited = cancelSyncWork(s);
  s.retryArmed = false;
  s.followUp = null;
  if (!awaited.length && s.lock === "free") {
    if (s.started) scheduleSync(s, "startup");
    return;
  }
  if (s.lock !== "purge") s.lock = "handover";
  for (const task of awaited) task.awaitedByHandover = true;
  s.tasks.push({ kind: "handover", scheduleCurrent: true, sessionCurrent: true, session });
}

/** `waitsForItsRetry(in:at:)` negated: whether a run for `reason` sends this write now. */
function sendsNow(write, reason, v) {
  if (!write.tried || reason === "manualRefresh" || write.due) return true;
  if (v.offlineWritesWaitForRetry) return false;
  return write.failedOffline && reason !== "localChange";
}

/**
 * `scheduleRetryIfNeeded(after:)`. Every failure here is an offline one, which keeps a retry date. What the last run
 * held back (`UploadTransfers.waiting`) stays off the clock, because what ends its wait starts a run.
 */
function scheduleRetryIfNeeded(s) {
  if (s.lock !== "free" || !s.started || s.session === null) return;
  s.retryArmed = pendingWrites(s).some((write) => write.tried && !write.held);
}

function mayHaveReconnected(path, previous, v) {
  if (v.reconnectRule === "none" || !path.online || previous === null) return false;
  if (v.reconnectRule === "offlineToOnline") return !previous.online;
  return path.online !== previous.online || path.route !== previous.route;
}

/** Every step enabled in `s`, as [label, next state]. */
function successors(s, v, bounds) {
  const next = [];
  const step = (label, mutate) => {
    const t = clone(s);
    mutate(t);
    next.push([label, t]);
  };

  s.tasks.forEach((task, index) => {
    if (task.kind === "drain") {
      if (task.at === "loop") {
        // A new scheduledTask starts: drainSyncRuns' generation guard, then runPipeline.
        step(`drain(${task.reason}): start a run`, (t) => {
          const me = t.tasks[index];
          if (!ownsRun(me, t, v)) finishDrain(t, index, v);
          else me.at = "push";
        });
      } else {
        // PendingSyncOperationDrainStream.push, then the end of drainSyncRuns' loop. A cancelled
        // task stops at Task.checkCancellation(). drainSyncRuns returns to drainScheduledSync on
        // the same actor without suspending, so finishScheduledSync runs in the same step.
        step(`drain(${task.reason}): push pending writes`, (t) => {
          const me = t.tasks[index];
          me.lastCancelled = me.cancelled || me.pipelineCancelled;
          if (!me.lastCancelled) {
            if (t.purge === "deleting") t.violation ??= "purgeExclusive";
            const waiting = pendingWrites(t);
            for (const write of waiting) write.held = false;
            for (const write of waiting) {
              if (!sendsNow(write, me.reason, v)) continue;
              // `goes(before:)`: only a write with files holds up the ones after it.
              const isBehind = bounds.files && pendingWrites(t)[0] !== write;
              // `mustWait`: iOS has the file until it is there, and then the write waits for its turn. A file that
              // iOS has not had yet starts at once (`startsFilesEarly`, `MediaUploader.handOver`).
              if (write.file === "underway" || (write.file === "there" && isBehind && !v.laterWritesPass)) {
                write.held = true;
                continue;
              }
              if (!t.reachable) {
                Object.assign(write, { tried: true, failedOffline: true, due: false });
                break; // isNetworkDown ends the run
              }
              Object.assign(write, { tried: false, failedOffline: false, due: false });
              if (write.file === "here") write.file = "underway";
              else {
                write.sent = true;
                if (isBehind) t.violation ??= "inOrder";
              }
            }
            me.ran = true;
          }
          if (me.caller === "runOnce") {
            me.pipelineCancelled = false;
            delete me.awaitedByPurge;
            delete me.awaitedByHandover;
          }
          if (me.cancelled || t.followUp === null) return finishDrain(t, index, v);
          // The loop's next pass registers its pipeline before it first suspends.
          me.reason = t.followUp;
          t.followUp = null;
          if (!ownsRun(me, t, v)) finishDrain(t, index, v);
        });
      }
    } else if (!s.tasks.some((other) => other.awaitedByHandover)) {
      // finishSessionTransition, once the tasks configure(session:) waits on have ended.
      step("handover: finish", (t) => {
        const me = t.tasks[index];
        t.tasks.splice(index, 1);
        if (!me.scheduleCurrent || !me.sessionCurrent || me.session !== t.session) return;
        releaseRunLock(t, v);
        if (t.started && t.session !== null) scheduleSync(t, "startup");
      });
    }
  });

  if (s.retryArmed) {
    // The retry timer fires once the earliest retry date passes: runPendingOperationRetry.
    step("retry timer fires", (t) => {
      for (const write of pendingWrites(t)) if (write.tried) write.due = true;
      t.retryArmed = false;
      if (t.started && t.session !== null) scheduleSync(t, "localChange");
    });
  }

  if (s.listening && s.pathQueue.length) {
    // start()'s connection loop reads the next path and may call connectionCameBack().
    step("read the next network path", (t) => {
      const path = t.pathQueue.shift();
      const reconnected = mayHaveReconnected(path, t.previousPath, v);
      t.previousPath = path;
      if (reconnected && t.started) scheduleSync(t, "reconnected");
    });
  }

  s.writes.forEach((write, index) => {
    // iOS keeps the file until the phone is online again, and tells UploadTransfers when it is there.
    if (write.file === "underway" && s.reachable) {
      step("a file arrives", (t) => {
        t.writes[index].file = "there";
        if (t.listening && !v.uploadsEndUnheard) t.uploadEnded = true;
      });
    }
  });

  if (s.uploadEnded) {
    step("read the end of an upload", (t) => {
      t.uploadEnded = false;
      scheduleSync(t, "localChange");
    });
  }

  if (s.used.writes < bounds.writes && s.session !== null) {
    step("save a new write", (t) => {
      t.used.writes += 1;
      const file = bounds.files ? "here" : null;
      t.writes.push({ sent: false, tried: false, failedOffline: false, due: false, held: false, file });
      if (t.started) scheduleSync(t, "localChange");
    });
  }

  if (s.used.networkChanges < bounds.networkChanges) {
    const change = (label, reachable, online) =>
      step(label, (t) => {
        t.used.networkChanges += 1;
        t.reachable = reachable;
        t.path = { online, route: 1 - t.path.route };
        if (t.listening) t.pathQueue.push(clone(t.path));
      });
    if (s.reachable) {
      change("lose the connection", false, false);
      change("lose the connection behind an always-on VPN", false, true);
    } else {
      change("get the connection back", true, true);
    }
  }

  if (s.used.foregrounds < bounds.foregrounds && s.started) {
    step("come back to the app", (t) => {
      t.used.foregrounds += 1;
      scheduleSync(t, "foreground");
    });
  }

  if (!s.started || !s.listening) {
    // start(): a new connection loop reads the current path first. runOnce may have marked the
    // service started already, and then start() only begins listening.
    step("start", (t) => {
      if (!t.listening) Object.assign(t, { listening: true, pathQueue: [clone(t.path)], previousPath: null });
      if (t.started) return;
      t.started = true;
      if (t.session !== null) scheduleSync(t, "startup");
    });
  }

  if (s.used.runOnces < bounds.runOnces) {
    // runOnce(reason:), as Root calls it to send waiting writes. Its caller waits out a run that
    // holds the lock and returns, so only the follow-up it asks for remains.
    step("run once", (t) => {
      t.used.runOnces += 1;
      if (t.lock !== "free") return requestFollowUp(t, "localChange");
      if (t.session === null) return;
      t.started = true;
      t.followUp = null;
      t.lock = "run";
      // runOnce reaches runPipeline without suspending, so its pipeline exists at once.
      t.tasks.push({ ...newDrain(t, "runOnce", "localChange"), at: "push" });
    });
  }

  if (s.started && s.used.stops < bounds.stops) {
    step("stop", (t) => {
      t.used.stops += 1;
      bumpGenerations(t, { session: false });
      cancelSyncWork(t);
      t.retryArmed = false;
      t.listening = false;
      t.pathQueue = [];
      t.uploadEnded = false;
      t.started = false;
      t.followUp = null;
      releaseRunLock(t, v);
    });
  }

  if (s.used.sessionChanges < bounds.sessionChanges) {
    step("change the sync session", (t) => {
      t.used.sessionChanges += 1;
      configure(t, 1, v);
    });
  }

  if (s.purge === "idle" && s.used.purges < bounds.purges) {
    // quiesceActiveWorkForPrivacyPurge, up to its first await.
    step("purge: stop sync work", (t) => {
      t.used.purges += 1;
      bumpGenerations(t, { session: false });
      for (const task of cancelSyncWork(t)) task.awaitedByPurge = true;
      t.retryArmed = false;
      t.lock = "purge";
      t.followUp = null;
      t.purge = "quiescing";
    });
  }
  if (s.purge === "quiescing" && !s.tasks.some((task) => task.awaitedByPurge)) {
    step("purge: delete the couple's rows", (t) => {
      t.purge = "deleting";
    });
  }
  if (s.purge === "deleting") {
    // finishPrivacyPurgeQuiescence.
    step("purge: finish", (t) => {
      t.lock = "free";
      t.purge = "done";
    });
  }
  if (s.purge === "done") {
    // RootViewModel+AccessResolution commits the replacement access route after the purge, and
    // startSync configures its session. The model assumes that session always differs.
    step("Root configures the replacement session", (t) => {
      t.purge = "reconfigured";
      configure(t, 2, v);
    });
  }

  return next;
}

/** Nothing is running or about to run, and the phone can reach the server. */
function settledOnline(s) {
  return (
    !s.tasks.length &&
    !s.pathQueue.length &&
    !s.uploadEnded &&
    s.lock === "free" &&
    (s.purge === "idle" || s.purge === "reconfigured") &&
    s.started &&
    s.session !== null &&
    s.reachable &&
    s.path.online
  );
}

/** Each promise's first counterexample, shortest first because the search is breadth first. */
function explore(v, bounds, broken) {
  const start = initialState();
  const index = new Map([[JSON.stringify(start), 0]]);
  const states = [start];
  const parent = [-1];
  const label = [null];
  const traceTo = (i) => {
    const labels = [];
    for (; parent[i] !== -1; i = parent[i]) labels.unshift(label[i]);
    return labels;
  };
  for (let i = 0; i < states.length; i++) {
    const s = states[i];
    states[i] = null;
    if (s.violation) broken[s.violation] ??= traceTo(i);
    // One behind a file on its way waits for that file.
    const [first] = pendingWrites(s);
    if (settledOnline(s) && first && first.file !== "underway") broken.noStrandedWrite ??= traceTo(i);
    if (s.violation) continue;
    for (const [step, t] of successors(s, v, bounds)) {
      const key = JSON.stringify(t);
      if (index.has(key)) continue;
      index.set(key, states.length);
      states.push(t);
      parent.push(i);
      label.push(step);
    }
  }
  return states.length;
}

const only = process.argv[2];
if (only && !Object.hasOwn(VARIANTS, only)) {
  console.error(`No variant named ${only}. Variants: ${Object.keys(VARIANTS).join(", ")}`);
  process.exit(2);
}
let failed = false;
for (const [name, variant] of Object.entries(VARIANTS)) {
  if (only && only !== name) continue;
  const broken = {};
  let states = 0;
  for (const bounds of Object.values(SCENARIOS)) states += explore(variant, bounds, broken);
  const names = Object.keys(broken);
  const ok = variant.expect === null ? names.length === 0 : names.includes(variant.expect);
  failed ||= !ok;
  console.log(`${ok ? "ok  " : "FAIL"} ${name}: ${names.length ? `breaks ${names.join(", ")}` : "keeps every promise"} (${states} states)`);
  if (!ok && variant.expect) console.log(`       expected it to break ${variant.expect}`);
  for (const [promise, trace] of Object.entries(broken)) {
    if (ok && !only) continue;
    console.log(`     ${promise}:`);
    trace.forEach((label, i) => console.log(`       ${i + 1}. ${label}`));
  }
}
process.exit(failed ? 1 : 0);
