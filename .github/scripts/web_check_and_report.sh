#!/bin/bash
# USAGE:
# bash .github/scripts/web_check_and_report.sh 'webcheck' 'http://bioconductor.org' '(Auto-detected) Bioconductor Main Site Down' 'disrupted' 'Main site'
# <system name> must exactly match a `name` under `systems:` in config.yml; a mismatch is silent (see docs/checks.md)
# Leaves /tmp/webcheckflag-<SYSTEM> and /tmp/webchecknotify-msg for the workflow; the prefixes must stay distinct so deleting flags spares the message
CHECKTYPE="$1"
WEBURL="$2"
TITLE="$3"
SEVERITY="$4"
SYSTEMNAME="$5"

SYSTEM=$(echo "$SYSTEMNAME" | sed 's/ /_/g')
set -x
NOTIFY=true
DATE=$(TZ='America/New_York' date '+%Y-%m-%d-%H-%M-%S')

# List open 'down'/'disrupted' incidents for $SYSTEM, one path per line; returns 1 when none
# 'notice' issues are hand-written announcements and are never escalated, resolved or re-notified
find_open_incidents() {
  local f found=1
  for f in content/issues/*_"$SYSTEM".md; do
    [ -e "$f" ] || continue
    grep -q 'resolved: false' "$f" || continue
    grep -Eq '^severity:[[:space:]]*(down|disrupted)[[:space:]]*$' "$f" || continue
    echo "$f"
    found=0
  done
  return $found
}

if [ "$CHECKTYPE" == "webcheck" ]; then
  curl -s --head -L --request GET "$WEBURL" > /tmp/curlcheck-$DATE
  if cat /tmp/curlcheck-$DATE | grep "^HTTP" | grep "200" > /dev/null; then 
    echo "pass" > /tmp/check
  else
    echo "fail" > /tmp/check
  fi
elif [ "$CHECKTYPE" == "statscheck" ]; then
  curl -s -L -D /tmp/curlcheck-$DATE -o /tmp/statspage-$DATE "$WEBURL"
  date_string=$(grep -m 1 -oP "Data as of \K[^<]+" /tmp/statspage-$DATE)
  rm -f /tmp/statspage-$DATE
  # The page writes dates as "Tue. 1 Dec 2026", which `date -d` on ubuntu-26.04 (uutils coreutils) rejects
  extracted_date=$(python3 -I -c '
import datetime, re, sys
m = re.search(r"(\d{1,2}) ([A-Za-z]{3})[A-Za-z]*\.? (\d{4})", sys.argv[1])
if not m:
    sys.exit("No date found in %r" % sys.argv[1])
d = datetime.datetime.strptime(" ".join(m.groups()), "%d %b %Y")
print(int(d.replace(tzinfo=datetime.timezone.utc).timestamp()))
' "$date_string")
  if [ -z "$extracted_date" ]; then
    echo "fail" > /tmp/check
  elif [ $(( ($(date +%s) - extracted_date) / 3600 )) -gt 60 ]; then
    echo "fail" > /tmp/check
  else
    echo "pass" > /tmp/check
  fi
else
  echo "ERROR: UNKNOWN CHECK TYPE!!"
  exit 1
fi

if grep -q 'pass' /tmp/check; then
  touch /tmp/existingissue-$DATE
  if find_open_incidents > /tmp/existingissue-$DATE && [ -s /tmp/existingissue-$DATE ]; then
    echo "URL to affected resource: $WEBURL" >> /tmp/webchecknotify-msg-$SYSTEM
    echo "Issue URL: $(cat /tmp/existingissue-$DATE | sed 's#content/#https://dev.status.bioconductor.org/#' | sed 's/.md//' |  tr '[:upper:]' '[:lower:]')" >> /tmp/webchecknotify-msg-$SYSTEM
    echo "Issue source: https://github.com/Bioconductor/status.bioconductor.org/blob/main/$(cat /tmp/existingissue-$DATE)" >> /tmp/webchecknotify-msg-$SYSTEM
    CURRSEVERITY=$(cat /tmp/existingissue-$DATE | xargs -i grep 'severity:' '{}' | awk '{print $2}' | tr -d "'")
    if [ "$CURRSEVERITY" == "down" ]; then
        NEWSEVERITY="disrupted"
        cat /tmp/existingissue-$DATE | xargs -i sed -i "s/severity: $CURRSEVERITY/severity: $NEWSEVERITY/" '{}'
        echo "Severity downgraded from '$CURRSEVERITY' to '$NEWSEVERITY' on $DATE" >> /tmp/webchecknotify-msg-$SYSTEM
    elif [ "$CURRSEVERITY" == "disrupted" ]; then
        cat /tmp/existingissue-$DATE | xargs -i sed -i 's/resolved: false/resolved: true/' '{}'
        cat /tmp/existingissue-$DATE | xargs -i sed -i "s/# resolvedWhen: /resolvedWhen: $(date '+%Y-%m-%d %H:%M:%S')/" '{}'
        echo "Severity downgraded from '$CURRSEVERITY' to 'resolved' on $DATE" >> /tmp/webchecknotify-msg-$SYSTEM
    fi
    git add "$(cat /tmp/existingissue-$DATE)"
  else
    NOTIFY=false
  fi
  # Separate log file per service with latest at top
  LOGFILE="logs/${SYSTEM}.csv"
  mkdir -p logs
  # Create header if file doesn't exist
  if [ ! -f "$LOGFILE" ]; then
    echo "DATE,SERVICE,NOTES,STATUS" > "$LOGFILE"
  fi
  # Reverse file (skip header), append new entry, reverse back
  tail -n +2 "$LOGFILE" | tac > /tmp/reversed-$SYSTEM
  echo "$DATE,$SYSTEM,$WEBURL $(cat /tmp/curlcheck-$DATE | grep "^HTTP" | tail -n 1 | awk '{print $1" "$2}'),ok" >> /tmp/reversed-$SYSTEM
  tac /tmp/reversed-$SYSTEM > /tmp/temp-$SYSTEM
  echo "DATE,SERVICE,NOTES,STATUS" > "$LOGFILE"
  cat /tmp/temp-$SYSTEM >> "$LOGFILE"
  rm /tmp/reversed-$SYSTEM /tmp/temp-$SYSTEM
else
  # Check for an existing unresolved issue this state machine owns
  if find_open_incidents > /tmp/existingissue-$DATE && [ -s /tmp/existingissue-$DATE ]; then
    # Existing unresolved issue found - update it
    echo "URL to affected resource: $WEBURL" >> /tmp/webchecknotify-msg-$SYSTEM
    echo "Issue URL: https://github.com/Bioconductor/status.bioconductor.org/blob/main/$(cat /tmp/existingissue-$DATE)" >> /tmp/webchecknotify-msg-$SYSTEM
    CURRSEVERITY=$(cat /tmp/existingissue-$DATE | xargs -i grep 'severity:' '{}' | awk '{print $2}' | tr -d "'")
    if [ "$CURRSEVERITY" == "disrupted" ]; then
        NEWSEVERITY="down"
    else
        # Already 'down' - keep severity unchanged and stop re-notifying an ongoing outage
        NEWSEVERITY="down"
        NOTIFY=false
    fi
    cat /tmp/existingissue-$DATE | xargs -i sed -i "s/severity: $CURRSEVERITY/severity: $NEWSEVERITY/" '{}'
    echo "Severity upgraded from '$CURRSEVERITY' to '$NEWSEVERITY' on $DATE" >> /tmp/webchecknotify-msg-$SYSTEM
    git add "content/issues"
  else
    # No existing unresolved issue - create new one
    sed """s@##TITLE##@${TITLE}@g
           s@YYYY-MM-DD hh:mm:ss@$(date '+%Y-%m-%d %H:%M:%S')@g
           s@##SEVERITY##@${SEVERITY}@g
           s@##DESCRIPTION##@$(echo "$DATE $TITLE")@g
           s@##SYSTEM##@${SYSTEMNAME}@g""" .github/templates/incident.md > "content/issues/${DATE}_$SYSTEM.md"
    git add "content/issues"
    echo "URL to affected resource: $WEBURL" >> /tmp/webchecknotify-msg-$SYSTEM
    echo "Issue URL: https://github.com/Bioconductor/status.bioconductor.org/blob/main/content/issues/${DATE}_$SYSTEM.md" >> /tmp/webchecknotify-msg-$SYSTEM
    echo "Severity marked as '$SEVERITY'." >> /tmp/webchecknotify-msg-$SYSTEM
  fi
  # Separate log file per service with latest at top
  LOGFILE="logs/${SYSTEM}.csv"
  mkdir -p logs
  # Create header if file doesn't exist
  if [ ! -f "$LOGFILE" ]; then
    echo "DATE,SERVICE,NOTES,STATUS" > "$LOGFILE"
  fi
  # Reverse file (skip header), append new entry, reverse back
  tail -n +2 "$LOGFILE" | tac > /tmp/reversed-$SYSTEM
  echo "$DATE,$SYSTEM,$WEBURL $(cat /tmp/curlcheck-$DATE | grep "^HTTP" | tail -n 1 | awk '{print $1" "$2}'),down" >> /tmp/reversed-$SYSTEM
  tac /tmp/reversed-$SYSTEM > /tmp/temp-$SYSTEM
  echo "DATE,SERVICE,NOTES,STATUS" > "$LOGFILE"
  cat /tmp/temp-$SYSTEM >> "$LOGFILE"
  rm /tmp/reversed-$SYSTEM /tmp/temp-$SYSTEM
fi
rm /tmp/curlcheck-$DATE
rm /tmp/existingissue-$DATE
if $NOTIFY; then 
  echo 'yes' > /tmp/webcheckflag-$SYSTEM
  if [ -f /tmp/webchecknotify-msg-$SYSTEM ]; then
    cat /tmp/webchecknotify-msg-$SYSTEM >> /tmp/webchecknotify-msg
  fi
fi
git add logs/${SYSTEM}.csv
