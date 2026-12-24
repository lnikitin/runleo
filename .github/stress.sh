#!/bin/bash
P=io.github.lnikitin.runleo; D=/data/data/$P/files
adb root; sleep 5; adb wait-for-device
bad=0
for n in $(seq 24); do
  adb uninstall $P > /dev/null 2>&1
  adb install -r dist/RunLeo.apk > /dev/null && adb shell pm grant $P android.permission.POST_NOTIFICATIONS
  adb shell am start -W -n $P/.MainActivity > /dev/null; sleep $(( 6 + n % 4 * 4 ))
  adb logcat -c
  adb shell am force-stop $P
  python3 .github/seed.py $(( $(adb shell date +%s) + 3600 )) > /tmp/runleo.json
  adb push /tmp/runleo.json $D/runleo.json > /dev/null
  adb shell "rm -f $D/runleo.json.bak; chown \$(stat -c %u:%g $D) $D/runleo.json; chmod 600 $D/runleo.json; restorecon $D/runleo.json"
  adb shell am start -W -n $P/.MainActivity > /dev/null
  sleep 12
  c=$(adb shell dumpsys alarm | grep -c "walarm.*$P.*ScheduledNotificationReceiver")
  if [ "$c" = 0 ]; then bad=$((bad+1)); r=BAD; adb logcat -d > /tmp/android-bad-$n.txt; else r=ok; fi
  { echo "== $n $r"; adb logcat -d | grep -E "RLDBG|dexterous|AndroidRuntime|BackgroundWorker|Force stopping $P|cancel.*$P"; adb shell cat $D/runleo.json | grep -o '"settings".*'; } >> /tmp/android-stress.txt
done
echo "::notice::bad $bad of 24"
