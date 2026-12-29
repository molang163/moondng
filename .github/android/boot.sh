#!/usr/bin/env bash
# Run on a fresh, hosted Actions runner only.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted && "$ANDROID_SERIAL" == emulator-5554 ]]
device() { adb -s emulator-5554 "$@"; }
versions() {
    device shell date
    device shell dumpsys webviewupdate || true
    for name in com.android.chrome com.google.android.webview com.google.android.trichromelibrary; do
        echo "$name"
        device shell dumpsys package "$name" | grep -E 'versionName=|versionCode=|lastUpdateTime=|codePath=|Unable to find' || true
    done
    # Static shared libraries can be indexed by version rather than package name.
    device shell dumpsys package | grep -i trichrome || true
}
if [[ "${1:-}" == finish ]]; then
    if ! timeout 5 adb -s emulator-5554 get-state; then exit 0; fi
    set +e  # A failed browser must not interrupt collection of the other logs.
    device shell dumpsys activity exit-info com.android.chrome > evidence/exits.txt
    device shell dmesg > evidence/dmesg.txt 2>&1 || true
    device logcat -b kernel -d > evidence/kernel.txt 2>&1 || true
    versions > evidence/versions-after.txt
    device shell dumpsys meminfo com.android.chrome > evidence/memory.txt || true
    device shell ls -l /sdcard/Download > evidence/downloads.txt
    device logcat -d -b crash > evidence/crash.txt
    device logcat -b all -d > evidence/logcat-end.txt
    device emu kill
    exit 0
fi
test -c /dev/kvm
sudo -n chown "$USER" /dev/kvm
export PATH="$ANDROID_HOME/emulator:$ANDROID_HOME/platform-tools:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
echo "$ANDROID_HOME/platform-tools" >> "$GITHUB_PATH"
# The SDK's emulator still links PulseAudio when running with -no-audio.
sudo -n apt-get update -qq
sudo -n apt-get install -y --no-install-recommends libpulse0 libgl1 libnss3 libxcomposite1 libxcursor1 libxi6 libxrandr2 libxkbcommon0 libasound2t64
sdkmanager --install "emulator" "$IMAGE" > evidence/sdk.log 2>&1 || { tail -c 2000 evidence/sdk.log; exit 1; }
emulator -version || true
emulator -accel-check
# New command-line tools and the emulator can default to different AVD roots.
export ANDROID_USER_HOME="$HOME/.android"
export ANDROID_AVD_HOME="$ANDROID_USER_HOME/avd"
mkdir -p "$ANDROID_AVD_HOME"
avdmanager create avd --name darkroom --package "$IMAGE" --device pixel_6 --path "$ANDROID_AVD_HOME/darkroom.avd" <<<no
avdmanager list avd
if [[ ! -f "$ANDROID_AVD_HOME/darkroom.ini" ]]; then
    ini=$(find "$HOME" -name darkroom.ini -type f -print -quit)
    test -n "$ini"
    ANDROID_AVD_HOME=$(dirname "$ini")
fi
cat "$ANDROID_AVD_HOME/darkroom.ini"
emulator -list-avds | tee evidence/devices.txt
grep -Fx darkroom evidence/devices.txt
adb start-server
emulator -avd darkroom -port 5554 -memory "$RAM" -cores 2 -accel on -gpu swiftshader -show-kernel \
    -no-window -no-snapshot -no-audio -no-boot-anim -no-metrics -camera-back none -camera-front none \
    > evidence/emulator.log 2>&1 </dev/null &
pid=$!
# Keep the emulator kernel console as well as logcat. Play Store images
# can restrict dmesg and the kernel buffer to privileged processes.
timeout 150 adb -s emulator-5554 wait-for-device
device logcat -b all -v threadtime '*:V' > evidence/logcat-all.txt 2>&1 </dev/null &
logger=$!
device logcat -b kernel -v threadtime > evidence/kernel-stream.txt 2>&1 </dev/null &
for i in {1..100}; do
    if ! kill -0 "$pid"; then tail -80 evidence/emulator.log; exit 1; fi
    if [[ "$(timeout 5 adb -s emulator-5554 shell getprop sys.boot_completed 2>/dev/null || true)" == 1 ]]; then break; fi
    sleep 3
done
[[ "$(device shell getprop sys.boot_completed)" == 1 ]]
# Keep Play Services from replacing its modules in the running Chrome process.
# The site and CDP are reachable over adb even with both radios off.
device shell cmd connectivity airplane-mode enable
device shell svc wifi disable
device shell svc data disable
device shell getprop ro.build.fingerprint
device shell getprop ro.build.version.release
device shell getprop ro.build.version.sdk
device shell cat /proc/meminfo | sed -n '1,5p'
device shell wm size
device shell dumpsys package com.android.chrome | grep -E 'versionName=|versionCode='
# Android 17 and 16 QPR images crashed in SurfaceFlinger before loading the site.
# Wait for user storage to be ready on the Android 15 Play Store image.
for i in {1..45}; do
    if [[ "$(device shell getprop sys.user.0.ce_available)" == true ]]; then break; fi
    sleep 2
done
device shell getprop sys.user.0.ce_available
device shell input keyevent KEYCODE_WAKEUP
device shell wm dismiss-keyguard
device shell svc power stayon true
device reverse tcp:8765 tcp:8765
device forward tcp:9222 localabstract:chrome_devtools_remote
# Let the first boot's package and storage setup finish before starting
# Chrome. Earlier, a focus event blocked the first-run screen for 23 s.
sleep 50
device shell 'cmd connectivity airplane-mode; ip -4 route get 8.8.8.8 2>&1; dumpsys connectivity' > evidence/network-start.txt
head -n 3 evidence/network-start.txt
grep -Eq '^enabled[[:space:]]*$' evidence/network-start.txt
if ! kill -0 "$logger" 2>/dev/null; then
    echo "Restarting logcat after boot" >> evidence/logcat-all.txt
    device logcat -b all -v threadtime '*:V' >> evidence/logcat-all.txt 2>&1 </dev/null &
fi
versions > evidence/versions-before.txt
# Keep sampling even when a dialog blocks CDP. If the browser process
# disappears, capture exit-info immediately and again after AMS catches up.
device shell '
    until pid=$(pidof com.android.chrome) && [ -n "$pid" ]; do sleep 1; done
    echo "Chrome main $pid"
    while [ -d "/proc/$pid" ]; do
        cat /proc/uptime
        grep -E "^(MemAvailable|SwapFree):" /proc/meminfo
        grep "^oom_kill " /proc/vmstat
        ps -A -o PID,RSS,NAME | grep com.android.chrome
        sleep 1
    done
    date
    dumpsys activity exit-info com.android.chrome
    dmesg
    logcat -b kernel -d
    cat /proc/meminfo
    grep "^oom_kill " /proc/vmstat
    sleep 1
    dumpsys activity exit-info com.android.chrome
' > evidence/pressure.txt 2>&1 </dev/null &
