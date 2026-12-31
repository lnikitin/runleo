#!/bin/bash
# Walks through the finished Android app on an emulator, takes pictures and measures how heavy it is.
P=io.github.lnikitin.asterleo; T=$P.uitest; R=/tmp/ui; mkdir -p $R
SDK=$(adb shell getprop ro.build.version.sdk | tr -d '\r')
adb install -r dist/Asterleo.apk && adb install -r dist/uitest.apk || exit 1
adb shell settings put global window_animation_scale 1
adb logcat -G 8M; adb logcat -c
# As after an installation from Google Play: the parts needed at the start are compiled
adb shell am start -W -n $P/.MainActivity > /dev/null; sleep 3
adb shell am broadcast -a androidx.profileinstaller.action.INSTALL_PROFILE $P/androidx.profileinstaller.ProfileInstallReceiver | grep -o "result=.*"
adb shell am force-stop $P; adb shell cmd package compile -m speed-profile -f $P
adb shell dumpsys package dexopt | grep -A4 "\[$P\]"

adb reverse tcp:18081 tcp:18081  # the address of the stand-in for Google
adb shell am set-debug-app --persistent com.android.chrome
adb shell "echo 'chrome --disable-fre --no-default-browser-check --no-first-run' > /data/local/tmp/chrome-command-line"
adb shell am instrument -w -r -e server http://10.0.2.2:18082 $TESTS $T/androidx.test.runner.AndroidJUnitRunner > $R/instrument.txt 2>&1
adb pull /sdcard/shots $R/ > /dev/null
adb logcat -d > $R/full.txt
grep -E "AndroidRuntime|$P|uitest|WidgetRow|RemoteViews" $R/full.txt | tail -400 > $R/log.txt; rm $R/full.txt
grep -hoE "SYNC .*" $R/log.txt | sed 's/^SYNC //' | sort -u | while read -r x; do echo "::notice title=API $SDK::$x"; done

# Memory and start time next to one of Google's own apps
start_time() { adb shell am force-stop "${1%%/*}"; sleep 3; adb shell am start -W -n "$1" | grep TotalTime | tr -dc 0-9; }
memory() { adb shell dumpsys meminfo "$1" | grep -m1 -E "TOTAL PSS|TOTAL:" | grep -oE "[0-9]+" | head -1; }
weigh() { for _ in 1 2 3 4 5; do t="$t $(start_time "$1")"; done; sleep 10; echo "::notice title=API $SDK::$1 starts in$t ms, $(( $(memory "${1%%/*}") / 1024 )) MB of memory"; t=; }
weigh $P/.MainActivity
weigh com.google.android.deskclock/com.android.deskclock.DeskClock
adb shell dumpsys meminfo $P > $R/memory.txt

# What the test app cannot do: put a file into the app and follow a link while the app is closed
D=/data/data/$P/files
adb root > /dev/null; sleep 3; adb wait-for-device
adb reverse tcp:18081 tcp:18081  # adb forgets it when it becomes root
put_data() {
  adb shell am force-stop $P; adb shell am wait-for-broadcast-idle > /dev/null
  adb push "$1" $D/asterleo.json > /dev/null
  adb shell am force-stop $P  # a widget may have started it again with the old data
  adb shell "rm -f $D/asterleo.json.bak; chown \$(stat -c %u:%g $D) $D/asterleo.json && chmod 600 $D/asterleo.json && restorecon $D/asterleo.json"
}
fail() { echo "::error title=API $SDK::$1"; adb exec-out screencap -p > $R/shots/failure-script.png; FAILED=1; }
# Microsoft lets the app read the tasks: the answer comes as a link, and the app has been closed in the meantime.
adb shell am force-stop $P; adb pull $D/asterleo.json /tmp/import.json > /dev/null
python3 -c "
import json; d = json.load(open('/tmp/import.json'))
d['settings']['import'] = {'state': 's', 'verifier': 'v', 'client': 'c', 'tenant': 'common', 'login': 'http://10.0.2.2:18083', 'graph': 'http://10.0.2.2:18083/v1.0'}
json.dump(d, open('/tmp/import.json', 'w'))"
put_data /tmp/import.json
adb shell "am start -a android.intent.action.VIEW -c android.intent.category.BROWSABLE -d 'asterleo://import?code=expand&state=s' $P" > /dev/null
sleep 2; adb exec-out screencap -p > $R/shots/98-importing.png; sleep 20; adb exec-out screencap -p > $R/shots/99-imported.png
adb pull $D/asterleo.json /tmp/imported.json > /dev/null
python3 -c "
import json; d = json.load(open('/tmp/imported.json')); n = len(d['rows']['tasks']); w = sum(map(len, d['dirty'].values()))
f = sum(x.startswith('file/') for t in d['rows']['tasks'] for x in t)
print(f'::notice title=import::{n} tasks, {f} files, {w} rows to send'); exit(n != 263 or f != 3 or w > 0)" || fail "The import from Microsoft To Do did not finish"
# The data of the first version of the app, which was made with Flutter, and a reminder while the app is closed
python3 .github/seed.py $(( $(adb shell date +%s | tr -d '\r') + 30 )) > /tmp/seed.json; put_data /tmp/seed.json
adb shell am start -W -n $P/.MainActivity > /dev/null; sleep 6; adb exec-out screencap -p > $R/shots/90-old-data.png
adb shell input keyevent HOME; sleep 2; adb shell am kill $P; sleep 30
adb shell dumpsys notification --noredact | grep -A80 "pkg=$P" | grep -q "Reminder check" || fail "No reminder from the data of the first version"
# A link from the browser finishes a sign-in with Google, both in a running app and after Android has closed it.
for mode in running closed; do
  LINK=$(python3 .github/sso_seed.py http://127.0.0.1:18081 /tmp/sso.json); put_data /tmp/sso.json
  if [ $mode = running ]; then adb shell am start -W -n $P/.MainActivity > /dev/null; sleep 5; adb shell input keyevent HOME; sleep 1; fi
  adb shell "am start -a android.intent.action.VIEW -c android.intent.category.BROWSABLE -d '$LINK'" > /dev/null; sleep 12
  adb shell cat $D/asterleo.json | grep -q '"username":"anna@example.com"' || fail "Sign-in with Google did not finish ($mode)"
done
adb exec-out screencap -p > $R/shots/91-google.png

# A message of Google, which only the superuser can send in its place, wakes the closed app up. The app begins anew for this.
adb shell pm clear $P > /dev/null; adb logcat -c
adb shell am instrument -w -r -e server http://10.0.2.2:18082 -e root yes -e class $T.AppTest#test7Woken $T/androidx.test.runner.AndroidJUnitRunner > $R/woken.txt 2>&1
adb pull /sdcard/shots $R/ > /dev/null
adb logcat -d | grep -E "AndroidRuntime|$P|uitest|Firebase" | tail -400 > $R/woken-log.txt
grep -hoE "SYNC a phone.*" $R/woken-log.txt | sed 's/^SYNC //' | sort -u | while read -r x; do echo "::notice title=API $SDK::$x"; done
grep -q "^OK (" $R/woken.txt || { FAILED=1; grep -E "stack=|Error|AppTest.kt" $R/woken.txt | head -12 | cut -c1-300 | tr '\n' '~' | sed "s/%/%25/g; s/~/%0A/g; s/^/::error title=API $SDK, woken::/"; echo; }

grep -E "^OK|^Tests run|^There w" $R/instrument.txt
if ! grep -q "^OK (" $R/instrument.txt; then
  grep -E "INSTRUMENTATION_STATUS: (test|stack)=" -A6 $R/instrument.txt | grep -vE "current=|numtests|id=|stream=" | grep -E "stack=|Error|AppTest.kt" | head -30 > $R/failures.txt
  python3 -c "import sys;print('::error title=API $SDK::'+open('$R/failures.txt').read()[:3000].replace('%','%25').replace('\n','%0A'))"
  exit 1
fi
exit ${FAILED:-0}
