#!/usr/bin/env node
import { spawn } from 'node:child_process';
import { withAsc, root } from './lib/app-store-connect.mjs';

function submitsReview(args) {
  // Global flags can appear between subcommands. Every write below needs --confirm.
  const enabled = name => args.some(arg => new RegExp(`^--?${name}(?:=(?:1|t|true))?$`, 'i').test(arg));
  if (!enabled('confirm')) return false;
  const [group, action, path] = args.filter((arg, index) =>
    !arg.startsWith('-') && !/^--?(profile|report|report-file)$/.test(args[index - 1]));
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
  await withAsc(async (_asc, env, binary) => {
    const child = spawn(binary, args, { cwd: root, env, stdio: 'inherit' });
    process.exitCode = await new Promise((resolve, reject) => {
      child.on('error', reject);
      child.on('exit', (code, signal) => resolve(code ?? (signal ? 1 : 0)));
    });
  }, { readOnly: false });
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
