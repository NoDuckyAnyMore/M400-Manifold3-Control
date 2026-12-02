#!/bin/sh
set -eu

cd -- "$(dirname -- "$0")"
runner=/home/pi4/.venvs/libresdr/run

# Restrict UHD to the LibreSDR B210mini installed on this Pi.
exec "$runner" python -c '
import Tx_2chans_UAV_Mobi_80211 as tx

tx.DEVICE_ARGS = "type=b200,serial=T9ETQCR"
tx.main()
'
