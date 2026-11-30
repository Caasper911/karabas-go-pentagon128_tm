#!/bin/bash
# limited.sh <log> <command...>: run a long ISE step with the limits of the karabas-go builds
# (LIMIT s in total, default 2100 = 35 min; SILENT s without a line in the log, default 900 = 15 min).
# Over a limit the whole process tree is killed (Windows: taskkill /T of its winpid) and the step fails.
log=$1; shift
"$@" > "$log" 2>&1 &
pid=$!
start=$SECONDS
while kill -0 $pid 2> /dev/null; do
	sleep 5
	age=$(( $(date +%s) - $(stat -c %Y "$log") ))
	if (( SECONDS - start > ${LIMIT:-2100} || age > ${SILENT:-900} )); then
		wp=$(cat /proc/$pid/winpid 2> /dev/null)
		if [ -n "$wp" ]; then taskkill //F //T //PID $wp > /dev/null 2>&1; else kill $pid; fi
		echo "$1: stopped by the limit (log $log)"
		exit 1
	fi
done
wait $pid
st=$?
grep -E "^ERROR" "$log" | head -20
exit $st
