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
put_data() {
  adb push "$1" $D/runleo.json
  adb shell "rm -f $D/runleo.json.bak; chown \$(stat -c %u:%g $D) $D/runleo.json && chmod 600 $D/runleo.json && restorecon $D/runleo.json"
}
put_data /tmp/runleo.json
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

# A runleo:// link from the browser must finish a Google sign-in, both in a running app and after Android closed it.
for mode in running closed; do
  adb shell am force-stop $P
  LINK=$(python3 .github/sso_seed.py http://127.0.0.1:18081 /tmp/sso.json)
  put_data /tmp/sso.json
  if [ $mode = running ]; then
    adb shell am start -W -n $P/.MainActivity; sleep 12
    adb shell input keyevent HOME; sleep 2
  fi
  adb shell "am start -a android.intent.action.VIEW -c android.intent.category.BROWSABLE -d '$LINK'"
  sleep 20
  adb exec-out screencap -p > /tmp/android-sso-$mode.png
  adb shell cat $D/runleo.json | grep -q '"username":"anna@example.com"' || { echo "::error::Sign-in did not finish ($mode)"; exit 1; }
done
