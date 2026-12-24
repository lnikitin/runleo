#!/bin/bash
# Checks that the release APK starts and does not crash, background sync included.
P=io.github.lnikitin.runleo
adb install -r dist/RunLeo.apk && adb shell pm grant $P android.permission.POST_NOTIFICATIONS
adb logcat -c
adb shell am start -W -n $P/.MainActivity
sleep 25
adb exec-out screencap -p > /tmp/android.png
adb shell dumpsys jobscheduler | grep -c $P
adb logcat -d > /tmp/full.txt
grep -E "flutter|AndroidRuntime|$P|WM-" /tmp/full.txt | tail -150 > /tmp/android-log.txt
if [ -z "$(adb shell pidof $P)" ] || grep -qE 'FATAL EXCEPTION|E/flutter|E flutter|Reminders unavailable' /tmp/android-log.txt; then
  echo "::error::The app crashed or reported an error"; exit 1
fi

# A reminder must fire while the app is closed.
D=/data/data/$P/files
adb root; sleep 5; adb wait-for-device
adb shell am force-stop $P
python3 .github/seed.py $(( $(adb shell date +%s) + 60 )) > /tmp/runleo.json
adb push /tmp/runleo.json $D/runleo.json
adb shell "chown \$(stat -c %u:%g $D) $D/runleo.json && chmod 600 $D/runleo.json && restorecon $D/runleo.json"
adb shell am start -W -n $P/.MainActivity
sleep 20
adb exec-out screencap -p > /tmp/android2.png
adb shell input keyevent HOME; sleep 3; adb shell am kill $P; sleep 2
echo "process after kill: [$(adb shell pidof $P)]"
sleep 60
adb shell cmd statusbar expand-notifications; sleep 3
adb exec-out screencap -p > /tmp/android3.png
adb shell dumpsys notification --noredact | grep -A25 "pkg=$P" > /tmp/android-notification.txt
grep -q "Reminder check" /tmp/android-notification.txt || { echo "::error::The reminder was not shown"; exit 1; }
