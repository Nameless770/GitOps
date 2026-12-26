#!/bin/bash
# Renders every site as Argo CD would, and fails on a mistake in a file or in the chart.
cd "$(dirname "$0")/../.." || exit

render() { # FILE [more helm arguments]
  # Which version runs is in the site's own repository, so any will do here.
  grep -q '^repo:' "$1" && set -- "$@" --set-string version=any
  name=$(basename "${1%.*}" | tr 'A-Z _' 'a-z--') # as apps/argocd-sites does
  helm template "$name" charts/site -f "$@" > /dev/null
}

failed=0
for file in charts/site/example.yaml sites/*.yaml sites/*.yml; do
  [ -e "$file" ] || continue # none with that ending
  echo "$file"
  render "$file" || failed=1
done

if render charts/site/example.yaml --set prot=80 2> /dev/null; then
  echo "a misspelt setting is no longer refused"
  failed=1
fi
exit $failed
