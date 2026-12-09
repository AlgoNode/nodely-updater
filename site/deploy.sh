#!/bin/bash
# Build the nup.run site for one network from a release tag and deploy it to Cloudflare Pages.
#   CLOUDFLARE_API_TOKEN=... CLOUDFLARE_ACCOUNT_ID=... site/deploy.sh NETWORK [TAG] [--branch preview]
# The token needs Pages edit on the account holding the nup-run project. WRANGLER names the wrangler binary
# (default: wrangler on PATH). Branch main is production (nup.run); any other branch gets a preview alias.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# -ge 1 ]] || { echo 'usage: site/deploy.sh NETWORK [TAG] [--branch NAME]' >&2; exit 2; }
network=$1; shift
tag=v$(cat lib/VERSION) branch=main
if [[ $# -gt 0 && $1 != --* ]]; then tag=$1; shift; fi
if [[ ${1:-} == --branch ]]; then branch=${2:?branch name}; fi
: "${CLOUDFLARE_API_TOKEN:?set CLOUDFLARE_API_TOKEN}" "${CLOUDFLARE_ACCOUNT_ID:?set CLOUDFLARE_ACCOUNT_ID}"
SITE_TAG=$tag bash tests/site.sh
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
site/build.sh "$network" "$out" "$tag"
WRANGLER_SEND_METRICS=false "${WRANGLER:-wrangler}" pages deploy "$out" --project-name nup-run --branch "$branch" --commit-dirty=true
