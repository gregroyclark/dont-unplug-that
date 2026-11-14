#!/bin/sh
set -eu
test "$(id -u)" != 0
# A stale dependency image must fail instead of testing an obsolete lockfile.
cmp /source/package-lock.json /home/node/dependencies/package-lock.json
cmp /source/package.json /home/node/dependencies/package.json
mkdir -p /tmp/worker
cp -R /source/. /tmp/worker/
# Wrangler validates the referenced path while loading its configuration.
# Vitest does not build this fixture image or receive access to Docker.
cp /verify/Dockerfile /tmp/Dockerfile
# Vite writes transformed config/cache files next to dependencies. Keep those
# writes in this run's tmpfs, never in the dependency image or host checkout.
cp -a /home/node/dependencies/node_modules /tmp/worker/node_modules
cd /tmp/worker
exec npm run check
