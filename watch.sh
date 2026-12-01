#!/bin/bash
# Watches the to-mix page for Yehudit Ravitz and emails when tickets free up.
# Runs in GitHub Actions (.github/workflows/watch.yml).
#   ./watch.sh check      normal check (default)
#   ./watch.sh test       send a test email to the sender only
#   ./watch.sh test-all   send a test email to every recipient
# Env (from Actions secrets):
#   MAIL_FROM            sender Gmail address
#   MAIL_TO              recipients, comma-separated
#   GMAIL_APP_PASSWORD   Gmail app password of MAIL_FROM
# State files committed back to the repo: state (last alert sent), fail-count.
set -u

URL="https://app.to-mix.co.il/event/%d7%99%d7%94%d7%95%d7%93%d7%99%d7%aa-%d7%a8%d7%91%d7%99%d7%a5/"
LAST_SHOW_DATE="20270130"          # stop checking after the last show
DIR="$(cd "$(dirname "$0")" && pwd)"
STATE="$DIR/state"
FAILS="$DIR/fail-count"
MODE="${1:-check}"

log() { echo "$(date -u '+%Y-%m-%d %H:%M:%S UTC') $*"; }

[[ -n "${MAIL_FROM:-}" && -n "${MAIL_TO:-}" && -n "${GMAIL_APP_PASSWORD:-}" ]] || {
  log "ERROR: MAIL_FROM, MAIL_TO and GMAIL_APP_PASSWORD secrets must be set"; exit 1; }
IFS=',' read -r -a TO <<< "${MAIL_TO// /}"

# send_mail <subject> <body> <recipient>...
send_mail() {
  local subject="$1" body="$2"; shift 2
  local msg rcpts=() r
  msg=$(mktemp)
  {
    printf 'From: %s\r\n' "$MAIL_FROM"
    printf 'To: %s\r\n' "$(IFS=,; echo "$*")"
    printf 'Subject: =?UTF-8?B?%s?=\r\n' "$(printf '%s' "$subject" | base64 | tr -d '\n')"
    printf 'MIME-Version: 1.0\r\nContent-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n'
    printf '%s' "$body" | base64 | tr -d '\n' | fold -w 76
  } > "$msg"
  for r in "$@"; do rcpts+=(--mail-rcpt "$r"); done
  if curl -s --ssl-reqd --url "smtps://smtp.gmail.com:465" --user "$MAIL_FROM:$GMAIL_APP_PASSWORD" \
       --mail-from "$MAIL_FROM" "${rcpts[@]}" --upload-file "$msg"; then
    log "mail sent to $# recipient(s): $subject"; rm -f "$msg"; return 0
  else
    log "ERROR: mail send failed: $subject"; rm -f "$msg"; return 1
  fi
}

if [[ "$MODE" == "test" || "$MODE" == "test-all" ]]; then
  rcpt=("$MAIL_FROM"); [[ "$MODE" == "test-all" ]] && rcpt=("${TO[@]}")
  send_mail "בדיקה: התראת כרטיסים יהודית רביץ (ענן)" "זו הודעת בדיקה מהגרסה בענן. ההתראה האמיתית תישלח כשיתפנו כרטיסים.
$URL" "${rcpt[@]}"
  exit $?
fi

if [[ "$(date +%Y%m%d)" > "$LAST_SHOW_DATE" ]]; then
  log "past the last show date; nothing to do"; exit 0
fi

# Failures exit 0 so GitHub doesn't email about every transient error; the
# sender gets one email after 30 minutes of failures instead.
fail() {
  local n; n=$(( $(cat "$FAILS" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FAILS"
  log "check failed ($n in a row): $1"
  if [[ "$n" -eq 30 ]]; then
    send_mail "התראת הכרטיסים בענן לא עובדת" "הבדיקה של דף יהודית רביץ בענן נכשלת כבר חצי שעה: $1
כנראה שהדף השתנה או שהאתר חוסם את GitHub. כדאי לבדוק ידנית: $URL" "$MAIL_FROM"
  fi
  exit 0
}

page=$(curl -sL --max-time 30 -A "Mozilla/5.0" "$URL") || fail "the page didn't load"

# Number of future shows: the page shows "<strong>N</strong> אירועים עתידיים" (take the largest).
total=$(printf '%s' "$page" | grep -oE '<strong>[0-9]+</strong> אירועים עתידיים' \
        | grep -oE '[0-9]+' | sort -n | tail -1)
[[ -n "$total" ]] || fail "couldn't find the number of shows on the page"

# Sold-out shows: unique event ids that have the "הכרטיסים אזלו" label.
soldout=$(printf '%s' "$page" | grep -oE 'sold-out-label"[^>]*data-event-id="[0-9]+"' \
          | grep -oE '[0-9]+"$' | tr -d '"' | sort -un)
nsold=$(printf '%s' "$soldout" | grep -c . || true)

echo 0 > "$FAILS"

if (( nsold >= total )); then
  log "all $total shows still sold out (ids: $(echo $soldout))"
  rm -f "$STATE"   # reset, so the next opening triggers an alert again
  exit 0
fi

key="total=$total sold=$(echo $soldout)"
if [[ "$(cat "$STATE" 2>/dev/null)" == "$key" ]]; then
  log "tickets still available, alert already sent ($key)"; exit 0
fi

log "TICKETS AVAILABLE: $key"
send_mail "🎟️ יש כרטיסים פנויים ליהודית רביץ!" "לפחות באחת מההופעות של יהודית רביץ כבר לא כתוב 'הכרטיסים אזלו' ($((total - nsold)) מתוך $total הופעות).
מהרו להזמין: $URL" "${TO[@]}" && echo "$key" > "$STATE"
