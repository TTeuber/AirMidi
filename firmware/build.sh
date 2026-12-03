#!/bin/bash
# Build (and optionally flash) the firmware for one board, each in its own build directory:
#   ./build.sh [c6|s3|s3b|s3c|s3d|s3kit] [flash] [monitor]   default c6; PORT=/dev/cu.usbmodemXXXX to pick the port
#   (s3: the XIAO S3 on receiver rev A; s3b: on rev B, the four-button panel; s3c: rev C, the S3 module on the board;
#   s3d: rev D, TRS Type A or B; s3kit: a bare ESP32-S3-DevKitC-1)
set -e
cd "$(dirname "$0")"
board=${1:-c6}
case $board in
    c6) target=esp32c6 ;;
    s3) target=esp32s3 ;;
    s3b) target=esp32s3 board_defaults=sdkconfig.revb_s3 ;;
    s3c) target=esp32s3 board_defaults=sdkconfig.revc_s3 ;;
    s3d) target=esp32s3 board_defaults=sdkconfig.revd_s3 ;;
    s3kit) target=esp32s3 board_defaults=sdkconfig.devkitc_s3 ;;
    *) echo "usage: $0 [c6|s3|s3b|s3c|s3d|s3kit] [flash] [monitor]"; exit 1 ;;
esac
shift || true
export IDF_PATH=${IDF_PATH:-$HOME/Developer/esp-idf}
source "$IDF_PATH/export.sh" >/dev/null
dir=${BUILD_DIR:-build_$board}
# Images are signed at build time; a dev key is made on first use (gitignored; releases use the CI secret).
if [ ! -f keys/dev_signing_key.pem ]; then
    mkdir -p keys
    espsecure.py generate_signing_key --version 2 --scheme rsa3072 keys/dev_signing_key.pem
fi
# ESP-IDF only reads sdkconfig.defaults* when it creates sdkconfig; start over when they are newer than it.
if [ -f "$dir/sdkconfig" ] && [ -n "$(find sdkconfig.defaults* ${board_defaults:-} -newer "$dir/sdkconfig")" ]; then
    echo "sdkconfig.defaults changed: regenerating $dir/sdkconfig"
    rm "$dir/sdkconfig"
fi
# SDKCONFIG per board too, so switching boards never mixes configurations.
idf=(idf.py -B "$dir" -D SDKCONFIG="$dir/sdkconfig" -D IDF_TARGET=$target)
# Test images (tools/hil/ota_test.py): an extra defaults file and a version label.
extra="${board_defaults:-}${board_defaults:+${EXTRA_DEFAULTS:+;}}${EXTRA_DEFAULTS:-}"
if [ -n "$extra" ]; then idf+=(-D SDKCONFIG_DEFAULTS="sdkconfig.defaults;sdkconfig.defaults.$target;$extra"); fi
if [ -n "$PROJECT_VER" ]; then idf+=(-D PROJECT_VER="$PROJECT_VER"); fi
"${idf[@]}" build
if [ "$1" = flash ]; then
    port=${PORT:-}
    if [ -z "$port" ] && [ $target = esp32s3 ]; then
        # The S3 app runs TinyUSB: its serial port is the app's (named after its MAC address, 12 hex digits), not
        # the chip's USB-Serial-JTAG. esptool's reset pattern on it restarts the chip into the ROM bootloader
        # (components/usb_midi), which comes back as USB-Serial-JTAG under another name; so does console 'B', sent
        # first. The line pattern is the fallback: after 'B' the port is usually gone already.
        app=$(ls /dev/cu.usbmodem* 2>/dev/null | grep -E 'usbmodem[0-9A-F]{12}' | head -1)
        if [ -n "$app" ]; then
            before=$(ls /dev/cu.usbmodem*)
            python -c "
import serial, time
s = serial.Serial('$app'); s.write(b'B'); s.flush(); time.sleep(0.2)
try:
    s.dtr = False; s.rts = True; time.sleep(0.1); s.dtr = True; s.rts = False; time.sleep(0.1)
    s.close()
except Exception: pass"
            for _ in $(seq 1 100); do
                port=$(comm -13 <(echo "$before") <(ls /dev/cu.usbmodem* 2>/dev/null) | head -1)
                [ -n "$port" ] && break
                sleep 0.1
            done
            if [ -z "$port" ]; then echo "$app did not come back as its bootloader; PORT=... to choose"; exit 1; fi
            echo "$app -> bootloader on $port"
        fi
    fi
    port=${port:-$(ls /dev/cu.usbmodem* | head -1)}
    "${idf[@]}" -p "$port" flash
    # On the S3's USB-Serial-JTAG, macOS can hold DTR (= GPIO0 low) through esptool's RTS reset, so the chip comes back
    # in download mode; a watchdog reset starts the app. Often the app is up already and the port gone: nothing to do.
    if [ $target = esp32s3 ]; then
        sleep 1
        if [ -e "$port" ]; then
            esptool.py --chip esp32s3 -p "$port" --before no_reset --after watchdog_reset read_mac >/dev/null || true
        fi
    fi
    shift
fi
[ "$1" = monitor ] && "${idf[@]}" -p "${PORT:-$(ls /dev/cu.usbmodem* | head -1)}" monitor
exit 0
