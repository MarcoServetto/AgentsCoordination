#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
scheduleFile="$here/scheduledTasks.txt"
cleanup="$here/cleanup-watchdog.sh"
sessDir="$HOME/.claude/sessions"
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/opt/homebrew/sbin:$PATH"

send() {
  python3 - "$sessDir" "$1" "$2" <<'PY'
import glob, json, os, socket, subprocess, sys
sessDir, agentName, msg = sys.argv[1:]
def procStart(pid):
    r = subprocess.run(['ps', '-o', 'lstart=', '-p', str(pid)], capture_output=True, text=True, env={**os.environ, 'TZ': 'UTC', 'LC_ALL': 'C'})
    return r.stdout.strip() or None
live = []
for f in glob.glob(os.path.join(sessDir, '*.json')):
    info = json.load(open(f))
    if not info.get('messagingSocketPath'): continue
    if not info.get('procStart'): continue
    if procStart(info['pid']) != info['procStart']: continue
    if info.get('name') == agentName: live.append(info)
if len(live) != 1: raise SystemExit(f"expected exactly one live session named '{agentName}', found {len(live)}")
target = live[0]
keyFile = glob.glob(os.path.join(sessDir, f"{target['pid']}.*.key"))[0]
token = json.load(open(keyFile))['peerToken']
auth = json.dumps({'type': 'auth', 'token': token})
user = json.dumps({'type': 'user', 'message': {'role': 'user', 'content': msg}})
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(5)
s.connect(target['messagingSocketPath'])
s.sendall((auth + '\n' + user + '\n').encode())
s.close()
PY
}

clearSession() {
  python3 - "$sessDir" "$1" <<'PY'
import glob, json, os, sys
sessDir, agentName = sys.argv[1:]
for f in glob.glob(os.path.join(sessDir, '*.json')):
    info = json.load(open(f))
    if info.get('name') != agentName: continue
    os.remove(f)
    for k in glob.glob(os.path.join(sessDir, f"{info['pid']}.*.key")):
        os.remove(k)
PY
}

start_agent() {
  tmux -L agents has-session -t "=$1" 2>/dev/null && return 0
  rm -f "$2/.claude/scheduled_tasks.lock"
  clearSession "$1"
  tmux -L agents new-session -d -s "$1" -c "$2" "bash -lc 'claude --remote-control $1 -n $1 --continue'"
}

check_action() {
  if [ ! -f "$scheduleFile" ]; then send macCoordinator scheduler_failed; echo -1; return; fi
  now=$(date +%s)
  while IFS= read -r line; do
    [ -n "${line// /}" ] || continue
    IFS=, read -r t agent msg <<<"$line"
    t=$(printf '%s' "$t" | sed 's/^ *//;s/ *$//'); agent=$(printf '%s' "$agent" | sed 's/^ *//;s/ *$//'); msg=$(printf '%s' "$msg" | sed 's/^ *//;s/ *$//')
    scheduled=$(date -j -f '%H:%M:%S' "$t:00" +%s)
    diff=$(( now - scheduled )); diff=${diff#-}
    if [ "$diff" -lt 60 ]; then send "$agent" "$msg"; echo 10; return; fi
  done < "$scheduleFile"
  echo 1
}

shutdownCleanup() {
  for a in mac1 mac2 mac3 macCoordinator; do clearSession "$a"; done
  exit 0
}
trap shutdownCleanup TERM HUP

until curl -s --max-time 5 -o /dev/null https://api.anthropic.com; do sleep 5; done

start_agent mac1 /Users/Shared/data/fearlessBranch1
sleep 15
start_agent mac2 /Users/Shared/data/fearlessBranch2
sleep 15
start_agent mac3 /Users/Shared/data/fearlessBranch3
sleep 15
start_agent macCoordinator /Users/Shared/data/macCoordinator

sleep 60

lastCleanup=$(date +%s)
trap 'send macCoordinator scheduler_failed' ERR
while true; do
  res=$(check_action)
  if [ "$res" = -1 ]; then break; fi
  if [ $(( $(date +%s) - lastCleanup )) -ge 3600 ]; then
    lastCleanup=$(date +%s)
    "$cleanup"
  fi
  sleep $(( res * 60 ))
done
