#!/bin/bash
# remote.sh [-d] <command...>: run a spike command on ars-spike (Proxmox CT 122) from this worktree.
# Copies the worktree to ars-spike:/srv/spikes/$COMPOSE_PROJECT_NAME/, then runs the command in its spike/
# with COMPOSE_PROJECT_NAME, LMS_PORT, CLI_PORT, LMS_TAG and LMS_CONFIG as set here.
# -d: start detached (survives the laptop sleeping), output in spike/remote.log there; returns at once.
#   spike/remote.sh docker compose up -d --build
#   spike/remote.sh ./lms.sh 02:00:00:00:00:01 playlist play http://radio:8000/live.mp3
#   spike/remote.sh ./check.sh 9.1.1
#   spike/remote.sh -d ./soak.sh 12; spike/remote.sh tail -f remote.log
set -eu
detach=; [ "${1:-}" = -d ] && { detach=1; shift; }
[ $# -gt 0 ] || { sed -n '2,9s/^# \{0,1\}//p' "$0"; exit 2; }
p=${COMPOSE_PROJECT_NAME:?set COMPOSE_PROJECT_NAME: it names the spike dir on ars-spike}
host=ars-spike dir=/srv/spikes/$p

# run state and results there are neither overwritten nor deleted (macOS openrsync ignores .gitignore filters)
rsync -az --delete --exclude=.git --exclude=.DS_Store --exclude='.lms-config*' \
	--exclude=out/ --exclude=check-out/ --exclude=remote.log \
	"$(git -C "$(dirname "$0")" rev-parse --show-toplevel)/" "$host:$dir/"

env="COMPOSE_PROJECT_NAME=$p"
for v in LMS_PORT CLI_PORT LMS_TAG LMS_CONFIG; do [ -n "${!v:-}" ] && env+=" $v=$(printf %q "${!v}")"; done
cmd="export $env && $(printf '%q ' "$@")"
if [ -n "$detach" ]; then
	ssh "$host" "cd $dir/spike && setsid nohup bash -c $(printf %q "$cmd") > remote.log 2>&1 < /dev/null &
		echo started on $host, output in $dir/spike/remote.log"
else
	exec ssh "$host" "cd $dir/spike && $cmd"
fi
