#!/usr/bin/env node
import { spawn } from 'node:child_process';
import { withAsc, root } from './lib/app-store-connect.mjs';

// The command's words, without global flags or the values those flags take.
function commandWords(args) {
  return args.filter((arg, index) => !arg.startsWith('-') && !/^--?(profile|report|report-file)$/.test(args[index - 1]));
}

function submitsReview(args) {
  // Global flags can appear between subcommands. Every write below needs --confirm.
  const enabled = name => args.some(arg => new RegExp(`^--?${name}(?:=(?:1|t|true))?$`, 'i').test(arg));
  if (!enabled('confirm')) return false;
  const [group, action, path] = commandWords(args);
  if (group === 'review') {
    return action === 'submit' || action === 'submissions-submit'
      || (action === 'submissions-update' && enabled('submitted'));
  }
  if (group === 'publish') return action === 'appstore' && enabled('submit');
  return group === 'api' && action?.toUpperCase() === 'PATCH' && path?.includes('/reviewSubmissions/');
}

try {
  const args = process.argv.slice(2);
  if (submitsReview(args)) {
    throw new Error('Use bun run app-store review DIRECTORY --apply --submit after the rehearsal in docs/release/app-review-recording.md.');
  }
  // `asc web` signs in with the Apple web session that asc keeps in the keychain. It needs no
  // API key, and the keychain bypass that comes with the key would hide the session.
  const web = commandWords(args)[0] === 'web';
  await withAsc(async (_asc, env, binary) => {
    const child = spawn(binary, args, { cwd: root, env, stdio: 'inherit' });
    process.exitCode = await new Promise((resolve, reject) => {
      child.on('error', reject);
      child.on('exit', (code, signal) => resolve(code ?? (signal ? 1 : 0)));
    });
  }, { readOnly: false, authenticate: !web });
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
