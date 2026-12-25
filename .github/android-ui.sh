#!/bin/bash
# Walks through the finished Android app on an emulator, takes pictures and measures how heavy it is.
P=io.github.lnikitin.runleo; T=$P.uitest; R=/tmp/ui; mkdir -p $R
SDK=$(adb shell getprop ro.build.version.sdk | tr -d '\r')
adb install -r dist/RunLeo-Kotlin.apk && adb install -r dist/uitest.apk || exit 1
adb shell settings put global window_animation_scale 1
adb logcat -G 8M; adb logcat -c
# As after an installation from Google Play: the parts needed at the start are compiled
adb shell am start -W -n $P/.MainActivity > /dev/null; sleep 3
adb shell am broadcast -a androidx.profileinstaller.action.INSTALL_PROFILE $P/androidx.profileinstaller.ProfileInstallReceiver | grep -o "result=.*"
adb shell am force-stop $P; adb shell cmd package compile -m speed-profile -f $P
adb shell dumpsys package dexopt | grep -A4 "\[$P\]"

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
adb root > /dev/null; sleep 3
adb shell setprop debug.hwui.skia_tracing_enabled true; adb shell setprop debug.hwui.skia_atrace_enabled true; adb shell setprop debug.hwui.skia_use_perfetto_track_events false
adb shell am force-stop $P; sleep 2
(adb shell atrace -b 32768 -t 5 -a $P gfx view res dalvik am binder_driver sched > $R/trace.txt) & sleep 1.5; adb shell am start -W -n $P/.MainActivity; wait
grep -cE "RenderThread" $R/trace.txt; gzip -f $R/trace.txt
for a in $P/.MainActivity com.google.android.deskclock/com.android.deskclock.DeskClock; do
  start_time $a; sleep 4; adb shell dumpsys gfxinfo ${a%%/*} framestats
done > $R/frames.txt
adb logcat -c; adb shell am force-stop $P; adb shell am start -W -n $P/.MainActivity; sleep 4; adb logcat -d > $R/start.txt
adb shell dumpsys meminfo $P > $R/memory.txt

grep -E "^OK|^Tests run|^There w" $R/instrument.txt
if ! grep -q "^OK (" $R/instrument.txt; then
  grep -E "INSTRUMENTATION_STATUS: (test|stack)=" -A6 $R/instrument.txt | grep -vE "current=|numtests|id=|stream=" | grep -E "stack=|Error|AppTest.kt" | head -30 > $R/failures.txt
  python3 -c "import sys;print('::error title=API $SDK::'+open('$R/failures.txt').read()[:3000].replace('%','%25').replace('\n','%0A'))"
  exit 1
fi
