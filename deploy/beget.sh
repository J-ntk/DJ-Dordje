#!/bin/bash
# Beget pull deployment. Keep this script outside the public web root.
# Invoked from a pinned Git commit by the hosting account's cron.
set -Eeuo pipefail
umask 077
export PATH=/usr/local/bin:/usr/bin:/bin
repo="$HOME/big-teddy-git"
site="$HOME/djdordje.com"
domain="https://djdordje.com"
live="$site/public_html"
previous="$site/.deploy-previous-static"
state="$site/.deploy-commit"
rejected="$site/.deploy-rejected"
exec 9>"$site/.deploy.lock"
flock -n 9 || exit 0
commit="$(git --git-dir="$repo" rev-parse --verify FETCH_HEAD^{commit})"
if [[ -f "$state" && "$(cat "$state")" == "$commit" ]]; then exit 0; fi
if [[ -f "$rejected" && "$(cat "$rejected")" == "$commit" ]]; then exit 0; fi
if [[ ! -s "$live/index.html" || -e "$live/wp-config.php" ]]; then
  echo "Refusing deployment: active web root is not the static site." >&2; exit 1
fi
stamp="$(date +%Y%m%d-%H%M%S)-$$"
scratch="$(mktemp -d "$HOME/.dj-release.XXXXXX")"
stage="$site/.deploy-stage-$stamp"
prior="$site/.deploy-old-$stamp"
retired="$site/.deploy-retired-$stamp"
swapped=0
success=0
cleanup() {
  result=$?
  trap - EXIT
  if [[ "$success" -eq 0 ]]; then
    printf '%s\n' "$commit" > "$rejected" || true
    echo "$(date -Is) Rejected $commit; fix in a new commit or clear .deploy-rejected to retry." >&2
    if [[ -d "$prior" ]]; then
      if [[ -d "$live" ]]; then mv "$live" "$site/.deploy-failed-$stamp"; fi
      mv "$prior" "$live"
      echo "$(date -Is) Rolled back $commit" >&2
      [[ ! -d "$site/.deploy-failed-$stamp" ]] || rm -rf -- "$site/.deploy-failed-$stamp"
    fi
    if [[ -d "$retired" && ! -e "$previous" ]]; then mv "$retired" "$previous"; fi
  fi
  # Only remove deployment-generated temporary files, never the existing WordPress backup.
  [[ ! -d "$stage" ]] || rm -rf -- "$stage"
  rm -rf -- "$scratch"
  exit "$result"
}
trap cleanup EXIT
# Explicitly export only public site files, not Git metadata, scripts or workflows.
git --git-dir="$repo" archive "$commit" -- index.html .htaccess assets en ru el 404.html robots.txt sitemap.xml | tar -xf - -C "$scratch"
if find "$scratch" -type l -print -quit | grep -q .; then echo "Symlink rejected" >&2; exit 1; fi
if find "$scratch" -type f \( -iname '*.php' -o -iname '*.cgi' -o -iname '*.sh' -o -iname '*.pl' -o -iname '*.py' \) -print -quit | grep -q .; then
  echo "Unexpected server-executable content rejected" >&2; exit 1
fi
for relative in index.html ru/index.html en/index.html assets/css/main.css assets/js/main.js robots.txt sitemap.xml .htaccess; do
  [[ -s "$scratch/$relative" ]] || { echo "Missing file: $relative" >&2; exit 1; }
done
for relative in index.html ru/index.html en/index.html; do
  case "$relative" in index.html) route=/; lang=el;; ru/*) route=/ru/; lang=ru;; en/*) route=/en/; lang=en;; esac
  grep -Fq "<html lang=\"$lang\"" "$scratch/$relative"
  grep -Fq "rel=\"canonical\" href=\"$domain$route\"" "$scratch/$relative"
  grep -Fq "id=\"book-form\"" "$scratch/$relative"
  if grep -Eiq '<meta[^>]*robots[^>]*noindex' "$scratch/$relative"; then echo "Unexpected noindex in $relative" >&2; exit 1; fi
  grep -Fq "<loc>$domain$route</loc>" "$scratch/sitemap.xml"
done
grep -Fq "Sitemap: $domain/sitemap.xml" "$scratch/robots.txt"
# Create the copy INSIDE the domain directory so Beget grants its web-server ACLs.
# Never move Git-cloned files straight from the account home directory.
chmod -R u+rwX,go+rX "$scratch"
umask 022
mkdir "$stage"
cp -r "$scratch"/. "$stage"/
# Preserve any host-managed HTTPS challenge files and Google HTML verification files.
if [[ -d "$live/.well-known" ]]; then cp -r "$live/.well-known" "$stage/"; fi
for verification in "$live"/google*.html; do
  if [[ -f "$verification" && ! -e "$stage/${verification##*/}" ]]; then cp "$verification" "$stage/"; fi
done
# Ensure the new file inherited the same named web user as the current live file.
if command -v getfacl >/dev/null 2>&1; then
  live_acl="$(getfacl -cp "$live/index.html" | grep '^user:.*__nm:' | cut -d: -f2 || true)"
  if [[ -n "$live_acl" ]]; then
    getfacl -cp "$stage/index.html" | grep -Fq "user:$live_acl:"
  fi
fi
# Reversible publication: two same-filesystem renames and an immediate health check.
if [[ -d "$previous" ]]; then mv "$previous" "$retired"; fi
mv "$live" "$prior"
mv "$stage" "$live"
swapped=1
check() {
  route="$1"; relative="$2"
  curl -fsS --max-time 12 "$domain$route?deploy-check=$commit" -o "$scratch/.health"
  cmp -s "$live/$relative" "$scratch/.health"
}
verified=0
for attempt in 1 2 3; do
  if check / index.html && check /ru/ ru/index.html && check /en/ en/index.html && check /assets/css/main.css assets/css/main.css && check /sitemap.xml sitemap.xml && check /robots.txt robots.txt; then
    verified=1; break
  fi
  sleep 2
done
[[ "$verified" -eq 1 ]] || { echo "$(date -Is) HTTP health check failed for $commit" >&2; exit 1; }
mv "$prior" "$previous"
printf '%s\n' "$commit" > "$state.tmp"
mv "$state.tmp" "$state"
success=1
rm -f -- "$rejected"
# Only discard the previous automatically-created snapshot, keeping the latest one and the WordPress backup.
[[ ! -d "$retired" ]] || rm -rf -- "$retired"
echo "$(date -Is) Deployed $commit successfully"
