#!/bin/sh
# make_repo.sh — Mia's small web repo (session/codex/work/web), the one Codex is opened in. Rebuilt fresh before each capture; its .git is not committed.
D=$(cd "$(dirname "$0")" && pwd)/work/web
rm -rf "$D"; mkdir -p "$D"
cd "$D"
printf '# web\n\nStaging deploys from `main` after review.\n' > README.md
printf 'env: staging\nimage: web:4f2a1c\nreplicas: 2\n' > staging.yaml
git init -q -b main
for m in 'Pin node 22' 'Checkout: retry on 502' 'Staging: web 4f2a1c'; do
  echo "$m" >> CHANGES; git -c user.name=Mia -c user.email=mia@example.com add -A
  GIT_AUTHOR_DATE='2026-12-10T14:00:00+08:00' GIT_COMMITTER_DATE='2026-12-10T14:00:00+08:00' git -c user.name=Mia -c user.email=mia@example.com commit -q -m "$m"
done
