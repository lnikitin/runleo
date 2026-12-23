#!/bin/bash
# Проверяет, что релизный APK запускается и не падает, в том числе фоновая синхронизация.
P=io.github.lnikitin.runleo
adb install -r dist/RunLeo.apk && adb shell pm grant $P android.permission.POST_NOTIFICATIONS
adb logcat -c
adb shell am start -W -n $P/.MainActivity
sleep 25
adb exec-out screencap -p > /tmp/android.png
adb shell dumpsys jobscheduler | grep -c $P
adb logcat -d > /tmp/full.txt
grep -E "flutter|AndroidRuntime|$P|WM-" /tmp/full.txt | tail -150 > /tmp/android-log.txt
if [ -z "$(adb shell pidof $P)" ] || grep -qE 'FATAL EXCEPTION|E/flutter|E flutter|Напоминания недоступны' /tmp/android-log.txt; then
  echo "::error::Приложение упало или сообщило об ошибке"; exit 1
fi
