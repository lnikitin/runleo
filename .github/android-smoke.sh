#!/bin/bash
# Checks that the release APK starts and does not crash, background sync included.
P=io.github.lnikitin.runleo
adb install -r dist/RunLeo.apk && adb shell pm grant $P android.permission.POST_NOTIFICATIONS
adb logcat -c
adb shell am start -W -n $P/.MainActivity
sleep 25
adb exec-out screencap -p > /tmp/android.png
# How heavy the app is next to one of Google's own
start_time() { adb shell am force-stop "${1%%/*}"; sleep 3; adb shell am start -W -n "$1" | grep TotalTime | tr -dc 0-9; }
memory() { adb shell dumpsys meminfo "$1" | grep -m1 -E "TOTAL PSS|TOTAL:" | grep -oE "[0-9]+" | head -1; }
weigh() { for _ in 1 2 3; do t="$t $(start_time "$1")"; done; sleep 10; echo "::notice title=weight::$1 starts in$t ms, $(( $(memory "${1%%/*}") / 1024 )) MB of memory"; t=; }
weigh $P/.MainActivity
weigh com.android.settings/.Settings
weigh com.google.android.deskclock/com.android.deskclock.DeskClock
adb shell am start -W -n $P/.MainActivity; sleep 5
echo "::notice title=size::$(du -h dist/RunLeo.apk | cut -f1) for all processors, $(unzip -v dist/RunLeo.apk | awk '/lib\/arm64/{s+=$3} !/lib\//&&/%/{o+=$3} END{printf "%d MB for one phone", (s+o)/1048576}')"
adb shell dumpsys jobscheduler | grep -c $P
adb logcat -d > /tmp/full.txt
grep -E "flutter|AndroidRuntime|$P|WM-" /tmp/full.txt | tail -150 > /tmp/android-log.txt
if [ -z "$(adb shell pidof $P)" ] || grep -qE 'FATAL EXCEPTION|E/flutter|E flutter|Reminders unavailable' /tmp/android-log.txt; then
  echo "::error::The app crashed or reported an error"; exit 1
fi

# A reminder must fire while the app is closed.
D=/data/data/$P/files
adb root; sleep 5; adb wait-for-device
put_data() {
  adb push "$1" $D/runleo.json
  adb shell "rm -f $D/runleo.json.bak; chown \$(stat -c %u:%g $D) $D/runleo.json && chmod 600 $D/runleo.json && restorecon $D/runleo.json"
}
# After a force stop Android removes the app's alarms with a delay. On a freshly booted emulator that can happen after the
# app has started again and scheduled its reminder, so let the system finish first.
stop_app() {
  adb shell am force-stop $P
  adb shell am wait-for-broadcast-idle > /dev/null
}
# Without the exact time permission (the default on Android 14) the reminder is still scheduled and the app offers to fix it.
python3 .github/seed.py $(( $(adb shell date +%s) + 3600 )) > /tmp/runleo.json
stop_app; put_data /tmp/runleo.json
adb shell am start -W -n $P/.MainActivity; sleep 15
adb exec-out screencap -p > /tmp/android-inexact.png
adb shell dumpsys alarm | grep -A3 "$P" > /tmp/android-inexact.txt
adb shell dumpsys alarm > /tmp/android-alarms-all.txt
adb logcat -d | grep -E "flutter|dexterous|AlarmManager|$P" | tail -150 > /tmp/android-inexact-log.txt
adb shell cat $D/runleo.json | grep -o '"settings".*' > /tmp/android-inexact-settings.txt
adb shell cat /data/data/$P/shared_prefs/scheduled_notifications.xml > /tmp/android-inexact-prefs.txt
grep -q ScheduledNotificationReceiver /tmp/android-inexact.txt || { echo "::error::No reminder without the exact time permission: $(cat /tmp/android-inexact-settings.txt)"; exit 1; }
adb shell cat $D/runleo.json | grep -q reminder_error && { echo "::error::Reminder error without the exact time permission"; exit 1; }
adb shell appops set $P SCHEDULE_EXACT_ALARM allow

MISSING=0
for round in 1 2 3 4; do
  stop_app
  adb shell cmd statusbar collapse
  DUE=$(( $(adb shell date +%s) + 45 ))
  python3 .github/seed.py $DUE > /tmp/runleo.json
  put_data /tmp/runleo.json
  adb shell am start -W -n $P/.MainActivity
  sleep 15
  [ $round = 1 ] && adb exec-out screencap -p > /tmp/android2.png
  adb shell dumpsys alarm | grep -A6 "$P" | head -60 > /tmp/android-alarm-$round.txt
  adb shell input keyevent HOME; sleep 3; adb shell am kill $P; sleep 2
  echo "round $round, process after kill: [$(adb shell pidof $P)]"
  # Even rounds: background sync runs at the very moment of the reminder.
  # Between two runs the job is briefly absent, so look several times.
  for try in 1 2 3 4 5; do
    adb shell dumpsys jobscheduler > /tmp/jobs.txt
    grep -E "^ *JOB .*$P" /tmp/jobs.txt | sort -u > /tmp/android-jobs-$round.txt
    [ -s /tmp/android-jobs-$round.txt ] && break
    echo "round $round, try $try: no job listed; mentions: $(grep -c "$P" /tmp/jobs.txt)"
    grep "$P" /tmp/jobs.txt | head -20 > /tmp/android-nojob-$round.txt
    sleep 2
  done
  JOBS=$(grep -oE "/[0-9]+:" /tmp/android-jobs-$round.txt | tr -d /: | sort -u)
  NS=$(grep -oE "@[a-zA-Z._]+@" /tmp/android-jobs-$round.txt | head -1 | tr -d @)
  [ -n "$JOBS" ] || { echo "::warning::Background sync was not listed in round $round"; MISSING=$(( MISSING + 1 )); }
  while [ $(adb shell date +%s) -lt $(( DUE + 15 )) ]; do
    if [ $(( round % 2 )) = 0 ] && [ $(adb shell date +%s) -ge $(( DUE - 3 )) ]; then
      for j in $JOBS; do adb shell cmd jobscheduler run -f ${NS:+-n $NS} $P $j; done
    fi
    sleep 1
  done
  adb shell cmd statusbar expand-notifications; sleep 3
  adb exec-out screencap -p > /tmp/android3.png
  adb shell dumpsys notification --noredact | grep -A25 "pkg=$P" > /tmp/android-notification.txt
  adb logcat -d > /tmp/full.txt; grep -E "flutter|$P" /tmp/full.txt | tail -200 > /tmp/android-round-$round.txt
  grep -q "Reminder check" /tmp/android-notification.txt || {
    echo "::error::The reminder was not shown (round $round, jobs: $JOBS): $(adb shell cat $D/runleo.json | grep -o '"settings".*')"; exit 1; }
done
adb shell cmd statusbar collapse
# Opening the app must always bring background sync back.
adb shell am start -W -n $P/.MainActivity; sleep 12
adb shell dumpsys jobscheduler | grep -qE "^ *JOB .*$P" || { echo "::error::Background sync is not scheduled"; exit 1; }
[ $MISSING -lt 2 ] || { echo "::error::Background sync keeps disappearing"; exit 1; }

# A runleo:// link from the browser must finish a Google sign-in, both in a running app and after Android closed it.
for mode in running closed; do
  stop_app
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
