#!/bin/bash
# Parallel MAP / PAR of Mini G with several cost tables (from core-quake src/tools/par_multi.sh), each in its own
# copy on D: (the XST netlist .ngc of src/pentagon128 is reused). The first run that meets the timing and has its
# .bin wins: the others are stopped, its results are copied back into src/pentagon128 (then `make minig-core`
# makes the .kg). A run is stopped when its log is silent for SILENT seconds or after LIMIT seconds. At most 2 runs
# at a time: three MAPs at once crashed near full slices.
#   usage: [LIMIT=2100] [SILENT=900] tools/par_multi.sh 4 5        (run in src/pentagon128 after `make minig-xst`)
R=/c/hobby/karabas-go-core-zx3d
BD=minig
B=/d/.claude/karabas-go-core-zx3d/par
LIMIT=${LIMIT:-2100}
SILENT=${SILENT:-900}
declare -A pid start

kill_run() {   # the Windows process tree of the run t$1 (make -> map / par / bitgen)
	local p=${pid[$1]}
	[ -n "$p" ] || return
	local w=$(cat /proc/$p/winpid 2>/dev/null)
	[ -n "$w" ] && taskkill //F //T //PID $w > /dev/null 2>&1
	kill $p 2> /dev/null
	echo "DONE killed" >> $B/t$1/build.log
}

met() {        # the run t$1 has its whole .bin and no timing error
	local d=$B/t$1/src/pentagon128
	[ -s $d/karabas_$BD.bin ] && grep -q "Bitstream generation is complete" $d/karabas_$BD.bgn 2>/dev/null &&
		grep -q "Timing Score: 0 " $d/karabas_$BD.par 2>/dev/null
}

for t in "$@"; do
	d=$B/t$t
	rm -rf $d
	mkdir -p $d/src/pentagon128 $d/src/module-zx3d
	cp -rp $R/modules $d/
	cp -rp $R/src/module-zx3d/rtl $d/src/module-zx3d/
	cd $R/src/pentagon128
	cp -p Makefile karabas_$BD.prj karabas_$BD.xst karabas_$BD.ut karabas_$BD.ucf karabas_$BD.ngc core.json $d/src/pentagon128/
	cp -rp rtl tools $d/src/pentagon128/
	touch $d/src/pentagon128/karabas_$BD.ngc
	( cd $d/src/pentagon128 && make $BD-impl MAP_T_$BD=$t > ../../build.log 2>&1; echo "DONE $?" >> ../../build.log ) &
	pid[$t]=$!
	start[$t]=$(date +%s)
done

win=""
while true; do
	sleep 30
	left=0
	for t in "$@"; do
		l=$B/t$t/build.log
		met $t && { [ -z "$win" ] && win=$t; continue; }
		grep -q "^DONE" $l 2>/dev/null && continue
		left=1
		now=$(date +%s)
		if [ $(( now - $(stat -c %Y $l) )) -gt $SILENT ]; then echo "t$t: silent for $SILENT s, stopped"; kill_run $t; fi
		if [ $(( now - ${start[$t]} )) -gt $LIMIT ]; then echo "t$t: over $LIMIT s, stopped"; kill_run $t; fi
	done
	if [ -n "$win" ]; then
		for t in "$@"; do [ $t = $win ] && continue; grep -q "^DONE" $B/t$t/build.log 2>/dev/null || { echo "t$t: stopped (t$win won)"; kill_run $t; }; done
		break
	fi
	[ $left = 0 ] && break
done

# no ISE tool of the runs may stay
wmic process where "commandline like '%karabas_$BD%' and (name='par.exe' or name='map.exe' or name='trce.exe' or name='bitgen.exe' or name='ngdbuild.exe')" get processid 2>/dev/null |
	grep -oE '[0-9]+' | while read w; do taskkill //F //T //PID $w > /dev/null 2>&1 && echo "swept a leftover ISE process $w"; done

for t in "$@"; do
	d=$B/t$t/src/pentagon128
	echo "== t$t: $(grep -m1 -E 'All constraints were met|constraints? not met' $d/karabas_$BD.par 2>/dev/null) $(grep -m1 'Timing Score' $d/karabas_$BD.par 2>/dev/null)"
done
if [ -n "$win" ]; then
	d=$B/t$win/src/pentagon128
	cp -p $d/karabas_$BD.bin $d/karabas_$BD.bit $d/karabas_$BD.ncd $d/karabas_$BD.par $d/karabas_$BD.twr \
		$d/karabas_${BD}_map.mrp $d/karabas_$BD.bgn $R/src/pentagon128/
	echo "WIN t$win (copied into src/pentagon128: make $BD-core makes the .kg)"
else
	echo "no run met the timing"
fi
