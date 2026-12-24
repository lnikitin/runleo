#!/bin/bash
P=io.github.lnikitin.runleo; D=/data/data/$P/files
adb install -r dist/RunLeo.apk && adb shell pm grant $P android.permission.POST_NOTIFICATIONS
adb shell am start -W -n $P/.MainActivity; sleep 20
adb root; sleep 5; adb wait-for-device
bad=0
for n in $(seq 40); do
  adb shell am force-stop $P
  python3 .github/seed.py $(( $(adb shell date +%s) + 3600 )) > /tmp/runleo.json
  adb push /tmp/runleo.json $D/runleo.json > /dev/null
  adb shell "rm -f $D/runleo.json.bak; chown \$(stat -c %u:%g $D) $D/runleo.json; chmod 600 $D/runleo.json; restorecon $D/runleo.json"
  adb logcat -c
  adb shell am start -W -n $P/.MainActivity > /dev/null
  sleep 8
  c=$(adb shell dumpsys alarm | grep -c "walarm.*$P.*ScheduledNotificationReceiver")
  if [ "$c" = 0 ]; then bad=$((bad+1)); r=BAD; else r=ok; fi
  { echo "== $n $r"; adb logcat -d | grep -E "RLDBG|dexterous|AndroidRuntime|BackgroundWorker"; adb shell cat $D/runleo.json | grep -o '"settings".*'; } >> /tmp/android-stress.txt
done
echo "::notice::bad $bad of 40"
