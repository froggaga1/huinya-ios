#!/bin/bash
# test/run.sh with|without   (a microphone). Starts the app three times against the recorded share, prints what happened.
APP=build/Release-iphonesimulator/Huinya.app
ID=dev.burgers.huinya
NOMIC=NO; [ "$1" = without ] && NOMIC=YES
/usr/libexec/PlistBuddy -c "Delete :UIRequiredDeviceCapabilities" $APP/Info.plist
codesign --force --sign - $APP
python3 -u test/fake_relay.py test/pattern.huy > relay.txt 2>&1 &
xcrun simctl bootstatus $UDID -b > /dev/null
xcrun simctl install $UDID $APP
xcrun simctl privacy $UDID grant microphone $ID
# A fresh simulator is busy for minutes; an app that starts too slowly gets killed by the system.
for i in $(seq 40); do
  load=$(sysctl -n vm.loadavg | awk '{print int($2)}'); echo "load $load"
  [ "$load" -lt 6 ] && break; sleep 10
done
DATA=$(xcrun simctl get_app_container $UDID $ID data)
for run in 1 2 3; do
  rm -f "$DATA/Documents/selftest.txt"
  echo "=== run $run"; date
  xcrun simctl launch $UDID $ID -selftest YES -nomic $NOMIC -address 127.0.0.1:25599 -key testkey -room TEST
  for i in $(seq 40); do sleep 1; grep -q "ready=true" "$DATA/Documents/selftest.txt" 2>/dev/null && break; done
  xcrun simctl io $UDID screenshot shot$run.png > /dev/null 2>&1
  sleep 24
  uniq "$DATA/Documents/selftest.txt" | head -45
  xcrun simctl spawn $UDID launchctl list | grep huinya || echo "NOT RUNNING"
  xcrun simctl io $UDID screenshot after$run.png > /dev/null 2>&1
  xcrun simctl terminate $UDID $ID
  # The simulated phone may be left without sound after an app is killed: start clean.
  [ $run = 1 ] && { sudo killall coreaudiod; sleep 5; }
  sleep 2
done
echo "=== relay"; cat relay.txt
for f in ~/Library/Logs/DiagnosticReports/Huinya*; do [ -f "$f" ] && { echo "=== $f"; python3 test/crash.py "$f"; }; done
echo "=== colors on the screen, top to bottom"
for f in shot1 shot2 shot3; do echo $f; sips -s format bmp -z 24 11 $f.png --out small.bmp > /dev/null; python3 test/colors.py small.bmp; done
