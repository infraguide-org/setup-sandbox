#!/usr/bin/env bash
# hostbench.sh - ~40 s per host, CPU, MEM, DISK score per host, flag hosts far from the group median.
#
#   ./hostbench.sh local                        print one result line for this machine
#   ./hostbench.sh hosts h1 h2 h3 ...           run on all hosts (parallel), compare
#   ./hostbench.sh compare file                 compare saved result lines again
#
# env: SSH_KEY=~/.ssh/key  SSH_USER=root  TOL=10 (allowed deviation in %)  DIR=/var/tmp (disk test dir)
# needs on the hosts: sysbench fio python3   (apt install -y sysbench fio)
set -uo pipefail
DIR=${DIR:-/var/tmp}; TOL=${TOL:-10}

local_run() {
  local t miss=""
  for t in sysbench fio python3; do command -v $t >/dev/null || miss="$miss $t"; done
  if [ -n "$miss" ]; then      # install what is missing (needs apt access on the host)
    export DEBIAN_FRONTEND=noninteractive
    { apt-get install -y -qq $miss || { apt-get update -qq && apt-get install -y -qq $miss; }; } >/dev/null 2>&1
    for t in $miss; do command -v $t >/dev/null || { echo "ERR: $t missing on $(hostname -s)" >&2; exit 1; }; done
  fi
  local n=$(nproc) f=$DIR/.hb.$$
  local c1 cn mem io
  c1=$(sysbench cpu --threads=1  --time=8 run | awk '/events per second/{print $4}')
  cn=$(sysbench cpu --threads=$n --time=8 run | awk '/events per second/{print $4}')
  mem=$(sysbench memory --threads=$n --memory-block-size=1M --memory-total-size=50G run | sed -n 's/.*(\([0-9.]*\) MiB\/sec).*/\1/p')
  io=$(fio --name=hb --filename=$f --size=512M --bs=8k --rw=randwrite --fsync=1 --runtime=15 --time_based \
        --output-format=json 2>/dev/null | python3 -c '
import json,sys
j=json.load(sys.stdin)["jobs"][0]
w=j["write"]; p=w["clat_ns"]["percentile"]["99.000000"]/1000
print(round(w["iops"]), round(p))')
  rm -f $f
  local cpu ram dsk
  cpu="$(lscpu | awk -F: '/^Socket\(s\)/{s=$2+0} /^Model name/{m=$2} END{gsub(/\(R\)|\(TM\)|CPU|Intel|Xeon|^ +/,"",m); gsub(/ +/," ",m); print s"x"m}')"
  ram="$(dmidecode -t memory 2>/dev/null | awk -F': ' '/^\tSize:/ && $2!~/No Module/{n++;sz=$2} /^\tType:/ && $2!~/Unknown|Other/{t=$2} /^\tConfigured (Memory|Clock) Speed:/ && $2!~/Unknown/{sp=$2} END{if(n)printf "%dx%s %s %s",n,sz,t,sp}')"
  [ -n "$ram" ] || ram="$(free -g | awk '/^Mem/{print $2" GB"}')"
  dsk="$(lsblk -dn -e1,7,11 -o TYPE,MODEL,SIZE | awk '$1=="disk"{$1="";print}' | sed 's/^ *//' | sort | uniq -c | sed 's/^ *\([0-9]*\) /\1x /' | paste -sd,)"
  echo "$(hostname -s) $c1 $cn $mem $io | $cpu | $ram | $dsk"   # name cpu1 cpuN mem_MiBs fsync_iops p99_us | models
}

compare() {
  python3 - "$TOL" "$1" <<'EOF2'
import sys,math,statistics as st
tol=float(sys.argv[1]); lines=[l.rstrip("\n") for l in open(sys.argv[2]) if l.strip()]
rows=[l.split(" | ")[0].split() for l in lines]
info={l.split()[0]:(l.split(" | ")[1:]+["?","?","?"])[:3] for l in lines}
g=lambda *x: math.exp(sum(map(math.log,x))/len(x))
def scores(v):               # fixed references, 100 = reference, higher = faster
    c1,cn,mem,iops,p99=v
    return [100*g(c1/1000,cn/10000), 100*mem/10000, 100*g(iops/1000,1000/p99)]
data=[(r[0],scores([float(x) for x in r[1:6]])) for r in rows]
med=[st.median(d[1][i] for d in data) for i in range(3)]
wd=[max([len(x) for x in [t]+[i[k] for i in info.values()]]) for k,t in enumerate(("CPU model","RAM modules","Disks"))]
W="%-16s  %-13s  %-13s  %-13s  %-14s  %-"+str(wd[0])+"s  %-"+str(wd[1])+"s  %s"
print(W%("host","CPU score","MEM score","DISK score","verdict","CPU model","RAM modules","Disks"))
for h,v in sorted(data,key=lambda x:x[0]):
    dev=[(v[i]-med[i])/med[i]*100 for i in range(3)]
    bad=",".join(n for n,d in zip(("cpu","mem","disk"),dev) if abs(d)>tol)
    c=["%6.0f %+5.0f%%"%(v[i],dev[i]) for i in range(3)]
    print(W%(h,c[0],c[1],c[2],"OK" if not bad else bad,*info[h]))
print(W%("median",*["%6.0f"%m for m in med],"","(tolerance ±%g%%)"%tol,"",""))
EOF2
}

hosts() {
  local u="${SSH_USER:-root}" out=$(mktemp) h
  local -a o=(-o BatchMode=yes -o StrictHostKeyChecking=accept-new)
  [ -n "${SSH_KEY:-}" ] && o+=(-i "$SSH_KEY" -o IdentitiesOnly=yes)
  for h in "$@"; do
    ( t=/tmp/hb.$$.$h.sh
      scp -q "${o[@]}" "$0" "$u@$h:$t" && r=$(ssh "${o[@]}" "$u@$h" "DIR=$DIR bash $t local; rm -f $t") \
        && [[ "$r" =~ ^[^\ ]+(\ [0-9.]+){5}\ \|.*$ ]] && echo "$h ${r#* }" >> "$out" || echo "failed: $h" >&2 ) &
  done
  wait
  cp "$out" ./hostbench-last.txt
  [ -s "$out" ] && compare "$out"; rm -f "$out"
}

case "${1:-}" in
  local)   local_run;;
  hosts)   shift; hosts "$@";;
  compare) compare "$2";;
  *) sed -n '2,8p' "$0";;
esac
