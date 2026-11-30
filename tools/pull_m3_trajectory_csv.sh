#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'EOF'
用法：bash pull_m3_trajectory_csv.sh [--dry-run] [保存目录]

在 Master 上经 Pi4 下载妙算 3 的轨迹 CSV。
默认保存到 ~/UAV_RM/m3_trajectory_csv/。
--dry-run  仅列出待传文件，不创建目录或下载。
可用 PI4_SSH 和 M3_SSH 环境变量覆盖 SSH 地址。
EOF
}

case ${1:-} in
    -h|--help) usage; exit 0 ;;
esac

dry_run=()
info=progress2,stats1,name1
if [[ ${1:-} == --dry-run ]]; then
    dry_run=(--dry-run)
    info=stats1,name1
    shift
fi
if (( $# > 1 )) || [[ ${1:-} == -* ]]; then
    usage >&2
    exit 2
fi

pi4=${PI4_SSH:-pi4@192.168.125.21}
m3=${M3_SSH:-dji@10.88.77.249}
destination=${1:-"$HOME/UAV_RM/m3_trajectory_csv"}
source_dir=/open_app/m400-control-test/data/logs

# Make the destination unambiguous to rsync even if its name contains a colon.
if [[ $destination != /* ]]; then
    destination="$PWD/$destination"
fi

umask 077
if (( ${#dry_run[@]} == 0 )); then
    mkdir -p -- "$destination"
    exec 9<"$destination"
    if ! flock -n 9; then
        printf '保存目录正在同步或无法加锁：%s\n' "$destination" >&2
        exit 1
    fi
else
    printf '预览模式，文件和目录不会写入。\n'
fi

printf '轨迹 CSV 保存目录：%s\n' "$destination"
rsync -rtzh --omit-dir-times --partial-dir=.rsync-partial --timeout=45 \
    --info="$info" \
    --exclude='*/' --include='/*.csv' --exclude='*' \
    -e "ssh -o ConnectTimeout=8 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -J $pi4" \
    "${dry_run[@]}" -- "$m3:$source_dir/" "$destination/"
