#!/bin/bash
P=io.github.lnikitin.runleo; D=/data/data/$P/files
adb install -r dist/RunLeo.apk > /dev/null && adb shell pm grant $P android.permission.POST_NOTIFICATIONS
adb shell am start -W -n $P/.MainActivity > /dev/null; sleep 12
adb root; sleep 3; adb wait-for-device
adb shell am force-stop $P
if [ "$1" = yes-wait ]; then adb shell am wait-for-broadcast-idle > /tmp/w.txt 2>&1; tail -1 /tmp/w.txt; fi
python3 .github/seed.py $(( $(adb shell date +%s) + 3600 )) > /tmp/runleo.json
adb push /tmp/runleo.json $D/runleo.json > /dev/null
adb shell "rm -f $D/runleo.json.bak; chown \$(stat -c %u:%g $D) $D/runleo.json; chmod 600 $D/runleo.json; restorecon $D/runleo.json"
adb shell am start -W -n $P/.MainActivity > /dev/null
seen=""
for t in $(seq 25); do
  c=$(adb shell dumpsys alarm | grep -c "walarm.*$P.*ScheduledNotificationReceiver"); seen="$seen$c"; sleep 1
done
dart=$(adb logcat -d | grep -c "RLDBG scheduled")
echo "::notice::RESULT $1 alarm by second: $seen, app scheduled it: $dart times"
