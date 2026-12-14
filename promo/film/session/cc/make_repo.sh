#!/bin/sh
# make_repo.sh — Leo's small API repo (session/cc/work/api-design), the one Claude Code is opened in.
# Rebuilt fresh before each capture so its git history is the same in every take. Its .git is not committed.
D=$(cd "$(dirname "$0")" && pwd)/work/api-design
rm -rf "$D"; mkdir -p "$D/test"
cd "$D"
cat > README.md <<'M'
# API design notes

v2 renames `/users` to `/members`. `/users` stays as a redirect for one release.
M
cat > package.json <<'M'
{ "name": "api-design", "private": true, "type": "module", "scripts": { "test": "node --test --test-reporter=spec" } }
M
cat > routes.js <<'M'
export const routes = {
  'GET /v2/members': 200,
  'GET /v2/members/:id': 200,
  'POST /v2/members': 201,
  'GET /v2/users': 308,
};
M
cat > test/routes.test.js <<'M'
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { routes } from '../routes.js';

for (const [route, status] of Object.entries(routes)) {
  test(`${route} → ${status}`, () => assert.ok(routes[route] === status));
}
M
printf 'update-notifier=false\nloglevel=silent\nfund=false\n' > .npmrc
git init -q -b main
git -c user.name=Leo -c user.email=leo@example.com add -A
GIT_AUTHOR_DATE='2026-12-10T15:02:00+08:00' GIT_COMMITTER_DATE='2026-12-10T15:02:00+08:00' git -c user.name=Leo -c user.email=leo@example.com commit -q -m 'v2: /users becomes /members'
