#!/bin/bash
# Watches the to-mix page for Yehudit Ravitz and emails when tickets free up.
# Runs in GitHub Actions (.github/workflows/watch.yml).
#   ./watch.sh check      normal check (default)
#   ./watch.sh test       send a test email to the sender only
#   ./watch.sh test-all   send a test email to every recipient
#   ./watch.sh auth       log in to Gmail without sending (checks the password)
# Env (from Actions secrets):
#   MAIL_FROM            sender Gmail address
#   MAIL_TO              recipients, comma-separated
#   GMAIL_APP_PASSWORD   Gmail app password of MAIL_FROM
# State files committed back to the repo: state (last alert sent), fail-count.
set -u

URL="https://app.to-mix.co.il/event/%d7%99%d7%94%d7%95%d7%93%d7%99%d7%aa-%d7%a8%d7%91%d7%99%d7%a5/"
LAST_SHOW_DATE="20270128"          # stop checking after the 28/1 show
TARGET_DATE="28/01/27"             # the only show we alert on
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

# Log in to Gmail and quit, without sending anything.
if [[ "$MODE" == "auth" ]]; then
  if curl -s --ssl-reqd --url "smtps://smtp.gmail.com:465" --user "$MAIL_FROM:$GMAIL_APP_PASSWORD" >/dev/null; then
    log "gmail login ok; ${#TO[@]} recipient(s) configured"; exit 0
  else
    log "ERROR: gmail login failed"; exit 1
  fi
fi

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

# Only the 28/01/27 show matters. Put each show card on its own line (cut at
# its status label's event id) and keep the card(s) with that date.
cards=$(printf '%s' "$page" | tr '\n\r' '  ' \
        | awk '{ gsub(/<div class="event event--/, "\n&"); print }' \
        | sed -E 's/(data-event-id="[0-9]+").*/\1/' | grep -F "$TARGET_DATE")
[[ -n "$cards" ]] || fail "couldn't find the $TARGET_DATE show on the page"

echo 0 > "$FAILS"

if printf '%s' "$cards" | grep -qE 'sold-out-label|event--sold-out'; then
  log "$TARGET_DATE still sold out"; rm -f "$STATE"; exit 0
fi
if printf '%s' "$cards" | grep -q 'ticket-time'; then
  log "$TARGET_DATE not on sale yet"; rm -f "$STATE"; exit 0
fi

key="$TARGET_DATE on sale"
if [[ "$(cat "$STATE" 2>/dev/null)" == "$key" ]]; then
  log "$TARGET_DATE still on sale, alert already sent"; exit 0
fi

log "TICKETS AVAILABLE: $TARGET_DATE"
send_mail "🎟️ יש כרטיסים פנויים ליהודית רביץ ב־28/1!" "בהופעה של יהודית רביץ ביום חמישי 28/01/27 (היכל התרבות, 20:00) כבר לא כתוב 'הכרטיסים אזלו'.
מהרו להזמין: $URL" "${TO[@]}" && echo "$key" > "$STATE"
