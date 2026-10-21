#!/bin/bash
# memwatch.sh <pid> <outfile> <pattern>: while pid lives, sample summed RSS (MB) of
# all of my processes whose cmdline matches <pattern>, every 2 s
root=$1; out=$2; pat=$3; peak=0
while kill -0 $root 2>/dev/null; do
  s=$(for p in $(pgrep -u $(id -u) -f "$pat"); do awk '/VmRSS/{print $2}' /proc/$p/status 2>/dev/null; done | awk '{t+=$1} END{print int(t/1024)}')
  [ "$s" -gt "$peak" ] && peak=$s
  echo "$(date +%s) $s $peak" >> $out
  sleep 2
done
echo "PEAK_RSS_MB $peak" >> $out
