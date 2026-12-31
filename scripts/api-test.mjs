#!/usr/bin/env node
// API tests against throwaway services: no .env, no compose project, no published port.
//   node scripts/api-test.mjs                       the whole suite
//   node scripts/api-test.mjs test/lib/safe_http    only these paths, relative to apps/api
//   node scripts/api-test.mjs --repeat 20 <paths>   repeats, stops at the first failure
// The environment is the one of the api job in .github/workflows/ci.yml: fake values, in one place.
// Everything created carries a unique name and is removed at the end; apps/api is mounted read-only.
// Exit: 0 all pass · 1 a test or a service failed · 3 usage.
import { spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { mkdirSync, readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const paths = process.argv.slice(2);
let repeat = 1;
if (paths[0] === '--repeat') repeat = Number(paths.splice(0, 2)[1]);
if (!Number.isInteger(repeat) || repeat < 1 || paths.some((path) => path.startsWith('-'))) {
  console.error('usage: api-test.mjs [--repeat <times>] [<path under apps/api> ...]');
  process.exit(3);
}

function ciEnvironment() {
  const workflow = readFileSync(join(root, '.github', 'workflows', 'ci.yml'), 'utf8').replaceAll('\r', '');
  const block = workflow.match(/^ {2}api:\n[\s\S]*?^ {4}env:\n((?: {6}\S.*\n)+)/m);
  if (!block) throw new Error('no env block in the api job of ci.yml');
  return Object.fromEntries(block[1].trimEnd().split('\n').map((line) => line.trim().match(/^(\w+): (.*)$/).slice(1)));
}

const run = `sg-api-test-${randomBytes(4).toString('hex')}`;
const [postgres, rabbitmq, api] = ['postgres', 'rabbitmq', 'api'].map((service) => `${run}-${service}`);

const docker = (args, stdio = 'inherit') => new Promise((done) => {
  const child = spawn('docker', args, { cwd: root, stdio });
  child.on('error', () => done(false));
  child.on('exit', (status) => done(status === 0));
});
const must = async (args, stdio) => {
  const ok = await docker(args, stdio);
  if (interrupted) throw new Error('interrupted');
  if (!ok) throw new Error(`docker ${args[0]} failed`);
};
const quiet = ['ignore', 'ignore', 'inherit'];
const flags = (environment) => Object.entries(environment).flatMap(([name, value]) => ['-e', `${name}=${value}`]);

async function waitFor(name, command) {
  for (let attempt = 0; attempt < 180; attempt += 1) {
    if (await docker(['exec', name, ...command], 'ignore')) return;
    if (interrupted) throw new Error('interrupted');
    if (!await docker(['exec', name, 'true'], 'ignore')) break; // the container is gone
    await sleep(1000);
  }
  throw new Error(`${name} did not become ready`);
}

// Ctrl+C also stops the docker command in progress; the handler keeps this process alive to clean up.
let interrupted = false;
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => { interrupted = true; });

// What Compose already built or installed is only read, so no network is needed. Without the image, one is built
// and removed; gems missing from the volume are installed inside the container.
const composeImage = 'streamgate-v2-v2-api:latest';
const composeGems = 'streamgate-v2-api-bundle';

let passed = false;
try {
  const environment = {
    ...ciEnvironment(),
    POSTGRES_HOST: postgres,
    BROKER_HOST: rabbitmq,
    BROKER_MANAGEMENT_URL: `http://${rabbitmq}:15672/api`,
  };
  const image = await docker(['image', 'inspect', composeImage], 'ignore') ? composeImage : run;
  if (image === run) await must(['build', '-q', '-t', run, '-f', 'apps/api/Dockerfile.dev', 'apps/api'], quiet);
  const gems = await docker(['volume', 'inspect', composeGems], 'ignore') ? ['-v', `${composeGems}:/usr/local/bundle:ro`] : [];
  await must(['network', 'create', run], quiet);
  await must(['run', '-d', '--name', postgres, '--network', run, '--tmpfs', '/var/lib/postgresql/data',
    ...flags({
      POSTGRES_DB: environment.POSTGRES_TEST_DB,
      POSTGRES_USER: environment.POSTGRES_USER,
      POSTGRES_PASSWORD: environment.POSTGRES_PASSWORD,
    }), 'postgres:16'], quiet);
  await must(['run', '-d', '--name', rabbitmq, '--network', run,
    ...flags({ RABBITMQ_DEFAULT_USER: environment.BROKER_USERNAME, RABBITMQ_DEFAULT_PASS: environment.BROKER_PASSWORD }),
    'rabbitmq:3.13-management'], quiet);
  // Over TCP: during its first start Postgres answers on the local socket and then restarts.
  await waitFor(postgres, ['pg_isready', '-q', '-h', '127.0.0.1', '-U', environment.POSTGRES_USER]);
  // Only the port: rabbitmq-diagnostics run this early creates the Erlang cookie as root and the server dies.
  await waitFor(rabbitmq, ['bash', '-c', '</dev/tcp/127.0.0.1/5672']);

  // Mount points for the writable parts; both are git-ignored and missing in a fresh clone.
  for (const folder of ['log', 'tmp']) mkdirSync(join(root, 'apps', 'api', folder), { recursive: true });
  const script = '(bundle check || { export BUNDLE_PATH=/tmp/bundle; bundle install; }) && bundle exec rails db:prepare && ' +
    'for i in $(seq "$0"); do bundle exec rails test "$@" || exit 1; done';
  passed = await docker(['run', '--name', api, '--init', '--network', run, '-w', '/app',
    '-v', `${join(root, 'apps', 'api')}:/app:ro`, '--tmpfs', '/app/log', '--tmpfs', '/app/tmp',
    '-v', `${join(root, 'packages', 'contracts')}:/packages/contracts:ro`,
    ...gems, ...flags({ ...environment, BUNDLE_FROZEN: 'true' }), image, 'bash', '-c', script, String(repeat), ...paths]);
} catch (error) {
  console.error(`api-test: ${error.message}`);
} finally {
  await docker(['rm', '-f', '-v', api, rabbitmq, postgres], 'ignore');
  await docker(['network', 'rm', run], 'ignore');
  await docker(['image', 'rm', run], 'ignore');
}
process.exitCode = passed ? 0 : 1;
