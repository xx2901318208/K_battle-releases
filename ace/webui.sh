#!/system/bin/sh
# ============================================================
# k_battle - webui.sh（KernelSU WebUI 后端 CLI）
#
# KernelSU 管理器把 module/webroot/index.html 渲染进 WebView，
# 页面经 window.ksu.exec 调本脚本；本脚本是前端与内核/sysfs 间
# 唯一的后端入口。后端模型取自上游的 webui.sh（KEY=VALUE
# 状态 + ksu.exec 调用 + run-bg/op-result 后台轮询），但输出改
# 为单行 JSON，逻辑只复用本仓库已有的函数，不抄上游的 votable
# 逻辑与 lib/（本仓库 module/ 下没有 lib/）。
#
# 每个子命令只向 stdout 打印，日志只写
# $UV_LOG 文件与 /dev/kmsg，绝不写 stdout——前端用 JSON.parse
# 解析 stdout，任何多余输出都会破坏解析。因此本脚本不用 uv_log
# （它会 echo 到 stdout），而用 kb_log（只写文件+kmsg）；source
# log.sh 时也把它的 stdout 重定向掉（只影响首次迁移提示那一行，
# 文件+kmsg 两路照常落盘）。
#
# 先校验、再写；写后读回校验；读回不一
# 致报 warn；拒绝任何越界值；ko 未加载时拒绝一切写操作。
#
# 用法（MODDIR 由 $0 推导，生产路径 /data/adb/modules/k_battle）：
# sh webui.sh status # 一行 JSON：全部状态 + 30 行日志尾
# sh webui.sh status-fast # 一行 JSON：轻量 live 快照（hero/实时 pill 用，
#   约 31 个文件读，无 zone 枚举/日志尾/配置文件；前端每 1s 轮询）
# sh webui.sh log [n] # 一行 JSON：最后 n 行（默认 150，上限 200）
# sh webui.sh clear-log # 清空 k_battle.log（截断）
# sh webui.sh clean-crash # 删崩溃转储目录下的文件，回报个数+释放字节
# sh webui.sh clean-backup # 清空 $BK 内容（卸载后清理；保留 .webui_op.*），回报个数+释放字节
# sh webui.sh clean-history # 清空电池历史及固定系统电池/诊断数据，回报释放字节
# sh webui.sh set-target <mV> # 下限按机型（X8U 2800 / Ace 2700）~3060：与 service.sh 解耦分支同顺序写
# sh webui.sh set-ufcs-off <0|1> # 关闭/恢复 UFCS（写 $BK/ufcs_off + 参数，ko 未加载时只改文件）
# sh webui.sh set-pps-off <0|1> # 关闭/恢复 PPS（写 $BK/pps_off + 参数，ko 未加载时只改文件）
# sh webui.sh set-chg-reset-config <max 0-10> <delay 0-300s> # 充电器复位上限/间隔（写 $BK + ko 参数；max=0 关闭复位）
# sh webui.sh set-chg-reset # 立即复位一次（写 1 到 kb_chg_reset_now；WebUI「充电器复位」区有「立即复位充电器」按钮）
# sh webui.sh set-chg-auto-reset <0|1> # 自动复位开关（写 $BK/chg_auto_reset；缺失时默认 1 开）
# sh webui.sh set-cv-ctrl <0|1> # 涓流补电总开关（写 $BK/cv_ctrl + kb_cv_ctrl）
# sh webui.sh set-cv-thr <50-300> # 涓流补电：开始补流的电压差阈值 mV（写 $BK/cv_batt_vol_thr_mv + kb_cv_batt_vol_thr_mv）
# sh webui.sh set-cv-max-ma <500-9500> # 涓流补电：恒压段电流上限 mA（写 $BK/cv_max_ma + kb_cv_max_ma）
# sh webui.sh set-cv-trickle-ma <100-400> # 涓流补电：补电电流 mA（写 $BK/cv_tc_full_ma + kb_cv_tc_full_ma）
# sh webui.sh set-cv-abs-mode <0|1> # 恒压律选择（1=绝对电压律（默认），0=旧相对差值锥形表；写 $BK/cv_abs_mode + kb_cv_abs_mode）
# sh webui.sh set-cv-abs-off <entry 0-300> <cv 0-100> <tc 0-300> <tc_full 0-300> <soc 0-95> # 绝对电压律阈值偏移（相对 FV 的 mV 差；phonecfg13）
# sh webui.sh set-pps-limits-ma <0|5000-6500 step 100> # 抬高 PPS 上限 mA，0=关闭（须先开启过压保护，且 PPS/快充上限票不得低于目标；写 $BK/pps_limits_ma + kb_pps_limits_ma）
# sh webui.sh set-fv-limits-mv <0|4500-4600 step 10> # 提高满充上限 mV，0=关闭（须先开启过压保护且过压上限≥4600；写 $BK/fv_limits_mv + kb_fv_limits_mv）
# sh webui.sh set-thermal-table-rw <0|1> # 放宽内部温度限流（须先开启过压保护；写 $BK/thermal_table_rw + kb_thermal_table_rw；Ace 上 ko 拒绝启用）
# sh webui.sh set-profile-turbo <0|1> # 极速充电总开关（v6）：1=按 log.sh 预置表成组拉满（与夜间模式互斥、自动让路）；0=只清标记不还原成员
# sh webui.sh set-profile-night <0|1> # 夜间模式总开关（v6）：1=按预置表成组设为整夜慢充充满收尾（与极速充电互斥、自动让路）；0=只清标记不还原成员
# sh webui.sh profile-state # 只读：回报两个总开关标记、极速尾段锁存与 DT 探测满充规格（JSON，供 WebUI 快捷模式卡读状态）
# sh webui.sh vooc-cap-state # 只读：回报 SVOOC 改帽开关值与 ko 应用状态（JSON，供 WebUI 改帽卡读状态）
# sh webui.sh display-state # 只读：回报充电类型枚举/协议 tag/适配器分类功率（JSON，供 WebUI 高级遥测面板显示修正，ui22）
# sh webui.sh set-plc-ignore <0|1> # 忽略旁路充电（写 switch=0|1 到 plc 节点 + $BK/plc_ignore）
# sh webui.sh set-liquid-mitigation <0|1> # 进液提示缓解（写 moisture_detection_en + $BK/liquid_mitigation）
# sh webui.sh set-curr-convergence <0|1> # 电流收敛（已接通：service.sh 策略循环执行）
# sh webui.sh set-curr-inc-wait-cycles <0-10> # 电流爬升等待周期（充电开始后每过几个采样周期才把电流上调一步；写 $BK/curr_inc_wait_cycles）
# sh webui.sh set-ovp-guard <0|1> # 过压保护看门狗（写 $BK/ovp_guard + kb_ovp_guard）
# sh webui.sh set-ovp-limit <4200-4604> # 过压保护上限 mV（写 $BK/ovp_limit_mv + kb_ovp_limit_mv）
# sh webui.sh set-vooc-target <0|100-12500> # SVOOC 目标电流 mA，0=关闭（写 $BK/vooc_target_ma + kb_vooc_target_ma；ko 向下取整到 100 并按适配器上限截断）
# sh webui.sh set-vooc-resend <0|1> # SVOOC 满血重发（写 $BK/vooc_resend + kb_vooc_resend；1=每 100ms 重发 SVOOC 目标，75% 之前保持最高电流，须同时开壳温锁定）
# sh webui.sh set-vooc-cap-raise <0|1> # SVOOC 改帽（原厂 125W 档）：1=ko 把 max_curr_level 19->23（9.5A->11.5A）+ max_power_w 100->125 并以 DEF_VOTER 本名义重投 VOOC_CURR；0=恢复出厂（只写 ko 参数 kb_vooc_cap_raise，不落盘、开机不重放，重启后回到关闭）
# sh webui.sh set-vooc-curve-boost <0|1> # SVOOC 曲线提速（phonecfg22：写 $BK/vooc_curve_boost + kb_vooc_curve_boost；1=低电量段充电电流从约 9.1A 提到下面设的上限，只对 SVOOC 生效）
# sh webui.sh set-vooc-curve-max <9100-12000> # SVOOC 曲线提速上限 mA（phonecfg22：写 $BK/vooc_curve_max_ma + kb_vooc_curve_max=值/100；须为 100 的倍数，建议 10000）
# sh webui.sh set-mmi-charging-enable <0|1> # 充电开关，0=硬停止（前端须先确认；写 $BK/mmi_charging_enable + kb_mmi_charging_enable）
# sh webui.sh set-led-suppress <0|1> # 充电指示灯，1=灯灭（写 $BK/led_suppress + kb_led_suppress）
# sh webui.sh set-ufcs-ibus-over <0|1000-15000> # UFCS 总线过流上限 mA，0=原厂值（须先开启过压保护；写 $BK/ufcs_ibus_over_ma + kb_ufcs_ibus_over_ma）
# sh webui.sh set-ufcs-ibat-over <0|1000-15000> # UFCS 电池侧过流上限 mA，0=原厂值（须先开启过压保护；写 $BK/ufcs_ibat_over_ma + kb_ufcs_ibat_over_ma）
# sh webui.sh set-lcf-remove <0|1> # 移除低电流满充判断，1=移除（写 $BK/lcf_remove + kb_lcf_remove）
# sh webui.sh set-pps-step <0|1000-5000 step 100> # PPS 策略电流 mA，0=关闭（写 $BK/pps_step_ma + kb_pps_step_ma；不得超过 PPS 最大电流）
# sh webui.sh set-cable-override <0|1> # 线材电流上限调整（已接通：写 $BK/cable_override + kb_cable_override；开启后 UFCS 不受线材自报电流上限限制，关闭恢复原厂线材票）
# sh webui.sh set-curve-vote <0|1> # 电量温度曲线限流（已接通：写 $BK/curve_vote + kb_curve_vote；开启后按电量和温度自动收紧快充电流上限，只降不升，默认关）
# sh webui.sh set-curve-interp <0|1> # 曲线限流温度平滑（已接通：写 $BK/curve_interp + kb_curve_interp；开启后温度变化时电流上限在温度档之间慢慢滑、不跳档，只影响曲线限流开时的票值，默认关）
# sh webui.sh set-real-soc <0|1> # 真实电量显示（写/删 $BK/no_real_soc + 立即绑/解绑 chip_soc->capacity；关掉系统电量平滑，状态栏显示电量计真实值，默认开）
# sh webui.sh set-official-full-mode <0|1> # 官方充满模式（已接通：service.sh 充满保持状态机）
# sh webui.sh history [status|cycles [limit]|range <start_ms> <end_ms> [max_points]|set-enabled <0|1>] # 历史记录查询
# sh webui.sh set-ufcs-step <mA> # UFCS 电流下限（0=停 或 [8500,10000] 步进 100；写 $BK/ufcs_step_ma + 参数）
# sh webui.sh set-curr <fast_mA> <pps_mA> # 充电电流上限（fast 0 或 1000~13700 步进 100，pps 0 或 1000~5000 步进 100）
# sh webui.sh set-fv <mV> # 满充电压（0 或 4400~4570 步进 10）
# sh webui.sh set-thermal <field> <value> # 温控（spoof|aggr|aggressive|comfort_on|limit_on|night_on 0/1；high_c|limit_c 350~550，comfort_c 350~450，fake_c 200~600，decidegrees；night_start|night_end HH:MM 或 0~1439 分钟，存盘 HHMM）
# sh webui.sh set-tbat-pin <0|1> # 壳温锁定（1-40：写 320/0 到壳温锁定节点 + $BK/tbat_pin；节点缺失时报错）
# sh webui.sh set-batt-spoof <0|1> [fake] # 电池温度伪装（phonecfg14：写 gauge_dbg_tbat + $BK/batt_temp_spoof_on/fake + ko 镜像参数；fake 为 decidegrees -100~600，缺省沿用已存值；节点缺失时报错）
# sh webui.sh set-thermal-remove <0|1> # 去温控总开关（phonecfg14：壳温锁定强制开 + cool_down 写 0 并 chmod 0400 锁定；关时还原；节点缺失静默跳过）
# sh webui.sh set-proto-pref <0|1> [cap_mw] # 快充协议优先级（phonecfg14：压低 UFCS 上限让 VOOC 胜出；cap 10000~150000 mW，缺省沿用已存值）
# sh webui.sh set-curr-override <0|1> [ma] # 充电电流增强（phonecfg14：UFCS/PPS 电流 vote_override 强写；ma 0~本机上限（X8U 13700 / Ace 10900），0=跟随快充目标（不强写）；开启须先开过压保护；真温到硬截止自动撤销）
# sh webui.sh set-rise-gates <wait_mv> <quick_mv> <con_soc> # 提速电压阈值（phonecfg14：0=关该门；wait/quick 0 或 3000~4700 mV；con_soc 0 或 50~100）
# sh webui.sh set-reserve-soc-zero <0|1> # 系统预留电量（1-40：写 $BK/reserve_soc_zero + kb_reserve_soc_zero；ko 未加载时报错）
# sh webui.sh ffc-state # FFC 补电延长状态（只读：回报 kb_ffc_extend 开关值 + kb_ffc_state 应用状态）
# sh webui.sh set-ffc-extend <0|1> # FFC 补电延长（ui4：写 $BK/ffc_extend + kb_ffc_extend；ko 未加载时报错）
# sh webui.sh set-dec-cv-cc <0|1> # 满充电压不随老化降低（1-40：写 $BK/dec_cv_cc + kb_dec_cv_cc；ko 未加载时报错）
# sh webui.sh set-fake-vooc-check-off <0|1> # 关闭伪 VOOC 头检测（写 $BK/fake_vooc_check_off + kb_fake_vooc_check_off；ko 未加载时报错，ko 拒绝时报 not_supported）
# sh webui.sh set-thermal-override <0|1> # 系统温控等级固定（写 $BK/thermal_override + cmd thermalservice；无 ko 参数）
# sh webui.sh reset-config # 恢复默认设置（target_mv -> 机型默认）
# sh webui.sh restore # 跑 restore.sh 恢复流程（V12：action.sh 已移除，逻辑在 restore.sh）
# sh webui.sh uninstall # 先跑 restore.sh，成功后 touch $MODDIR/remove + disable，需重启（V12 新增）
# sh webui.sh run-bg <tag> <子命令...> # 后台跑长操作，立即返回
# sh webui.sh op-result <tag> # 轮询 run-bg 的结果
#
# 主机测试覆盖（不碰真机，见 tests/test_webui.sh）：
# KB_BK=<备份目录> KB_P=<参数目录> KB_SYS=<sysfs 根>
# KB_PROBE_SECS=<ADSP 探测秒数，默认 10>
# KB_MINIDUMP_DIR=<崩溃转储目录，默认 /data/persist_log/DCS/de/minidump>
# ============================================================

case "$0" in
*/*) _kb_dir=${0%/*};;
*) _kb_dir=.;;
esac
MODDIR=$(cd "$_kb_dir" 2>/dev/null && pwd)
[ -n "$MODDIR" ] || MODDIR=/data/adb/modules/k_battle

# 公共函数：UV_BK/UV_LOG、kb_pick_ko、uv_dt_orig、uv_dt_temp_count、
# uv_capture_dev、backup_orig（log.sh）。stdout 重定向见文件头。
[ -f "$MODDIR/log.sh" ] && . "$MODDIR/log.sh" >/dev/null 2>&1
UV_BK=${UV_BK:-/data/adb/k_battle_backup}
UV_LOG=${UV_LOG:-$UV_BK/k_battle.log}
[ -n "$KB_BK" ] && { UV_BK="$KB_BK"; UV_LOG="$UV_BK/k_battle.log";}
BK="$UV_BK"
P="${KB_P:-/sys/module/k_battle/parameters}"
SYS="${KB_SYS:-/sys}"
# 崩溃转储目录（clean-crash 专用；真机写死，KB_MINIDUMP_DIR 仅供主机测试覆盖）。
MINIDUMP_DIR="${KB_MINIDUMP_DIR:-/data/persist_log/DCS/de/minidump}"
FLOOR_MV=3060

# V12 内建读数用的控制字符常量（只算一次，避免每次读数都 fork printf/tr）。
_KB_TAB=$(printf '\t')
_KB_CR=$(printf '\r')
_KB_LF=$(printf '\n')
_KB_VT=$(printf '\013')
_KB_FF=$(printf '\014')

# log.sh 缺失时的降级桩（生产上 log.sh 一定存在；桩只保证不崩溃，
# 且任何写操作仍会被 ko 未加载检查挡住）。
command -v kb_pick_ko >/dev/null 2>&1 || kb_pick_ko() { return 1;}
command -v kb_default_target_mv >/dev/null 2>&1 || kb_default_target_mv() { echo 2700; }
command -v kb_fv_ref_mv >/dev/null 2>&1 || kb_fv_ref_mv() { echo 4570; }
command -v kb_fast_ref_ma >/dev/null 2>&1 || kb_fast_ref_ma() { echo 8000; }
command -v kb_fast_cap_ma >/dev/null 2>&1 || kb_fast_cap_ma() { echo 10900; }
command -v kb_batt_num >/dev/null 2>&1 || kb_batt_num() { echo 1; }
command -v kb_design_cap_mah >/dev/null 2>&1 || kb_design_cap_mah() { return 1; }
command -v uv_dt_orig >/dev/null 2>&1 || uv_dt_orig() { return 1;}
command -v uv_capture_dev >/dev/null 2>&1 || uv_capture_dev() { return 1;}
command -v backup_orig >/dev/null 2>&1 || backup_orig() { return 1;}

# 只写文件 + /dev/kmsg 的日志（绝不写 stdout，见文件头输出纪律）。
kb_log() {
_m="k_battle: $*"
echo "$_m" > /dev/kmsg 2>/dev/null
mkdir -p "$UV_BK" 2>/dev/null
echo "[$(date '+%m-%d %H:%M:%S')] $_m" >> "$UV_LOG" 2>/dev/null
}
# backup_orig()（log.sh）调 klog；这里把它接到 kb_log，保证它也不写 stdout。
klog() { kb_log "$@";}

# ---------- JSON 输出工具 ----------
jnum() { # 整数或 null（只接受可选负号 + 纯数字）
_v=$1
case "$_v" in ''|-) printf 'null'; return;; esac
_t=${_v#-}
case "$_t" in ''|*[!0-9]*) printf 'null'; return;; esac
printf '%s' "$_v"
}
jdec() { # 已验证过的小数（如 fmt1 的输出 "30.6"），空则 null
[ -n "$1" ] && printf '%s' "$1" || printf 'null'
}
jstr() { # 字符串转义后加引号，空则 null（只处理 \ " CR，日志行无其他控制字符）
if [ -z "$1" ]; then printf 'null'; return; fi
_e=$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\r/\\r/g')
printf '"%s"' "$_e"
}
jbool() { # 1 -> true，其余 false
[ "$1" = "1" ] && printf 'true' || printf 'false'
}
err_json() { # err_json <code> <detail>：一行错误 JSON（stdout 唯一输出）
printf '{"schema":"kbwebui/1","result":"error","code":%s,"detail":%s}\n' \
"$(jstr "$1")" "$(jstr "$2")"
}

# ---------- 读数工具 ----------
# rd <sysfs相对路径>：读节点首行，去尾部空白；缺失/空 -> 失败（返回 1）
# （V12：内建 read 实现，零 fork；与旧 cat|head|tr|sed 写法逐字节等价——
#  sysfs 节点是单行值，read 只取首行；尾部空白/CR 用内建循环剥除。
#  逐字节等价性由 tests/test_webui.sh 全套断言 + 状态 JSON 对照覆盖。）
rd() {
_f="$SYS/$1"
[ -r "$_f" ] || return 1
IFS= read -r _v < "$_f" 2>/dev/null || [ -n "$_v" ] || return 1
while :; do case "$_v" in *' '|*"$_KB_TAB"|*"$_KB_CR") _v=${_v%?};; *) break;; esac; done
[ -n "$_v" ] || return 1
printf '%s' "$_v"
}
# rd_num <sysfs相对路径>：读整数节点；非整数 -> 失败
rd_num() {
_v=$(rd "$1") || return 1
_t=${_v#-}
case "$_t" in ''|*[!0-9]*) return 1;; esac
printf '%s' "$_v"
}
# rdf <绝对路径>：读文件首行并去全部空白；缺失/空 -> 失败
# （V12：内建 read 实现，零 fork；与旧 cat|head|tr 写法逐字节等价——
#  逐字剥除全部空白字符。$BK/$P 下的文件都是短行，逐字循环无性能问题。）
rdf() {
[ -r "$1" ] || return 1
IFS= read -r _v < "$1" 2>/dev/null || [ -n "$_v" ] || return 1
_r=""
while [ -n "$_v" ]; do
_c=${_v%"${_v#?}"}; _v=${_v#?}
case "$_c" in ' '|"$_KB_TAB"|"$_KB_CR"|"$_KB_LF"|"$_KB_VT"|"$_KB_FF") ;; *) _r="$_r$_c";; esac
done
[ -n "$_r" ] || return 1
printf '%s' "$_r"
}
# rdf_num <绝对路径>：读整数文件；非整数 -> 失败
rdf_num() {
_v=$(rdf "$1") || return 1
_t=${_v#-}
case "$_t" in ''|*[!0-9]*) return 1;; esac
printf '%s' "$_v"
}
# fmt1 <decic-int>：0.1°C -> "30.6"（负数正确处理）；空 -> 失败
fmt1() {
[ -n "$1" ] || return 1
_n=$1; _sign=""
case "$_n" in -*) _sign="-"; _n=${_n#-};; esac
printf '%s%d.%d' "$_sign" "$((_n / 10))" "$((_n % 10))"
}
# within <a> <b> <tol>：|a-b| <= tol 时返回 0（整数；a/b 非整数时返回 1）。
within() {
_d=$(( $1 - $2 )) 2>/dev/null || return 1
case "$_d" in -*) _d=${_d#-} ;; esac
[ "$_d" -le "$3" ] 2>/dev/null
}
# derive_term <Vs>：Ace deep_term 梯级吸附（与 ko 的
# uv_derive_term 同式：梯级 {2500,2700,2800,2850,2900,2950,
# 3000,3050,3100} 向下吸附到不大于目标的最大档，永不高于
# 请求；port/OFFSETS-PLATFORM.md §4.2）。单一定因在 log.sh
# 的 kb_derive_term，本函数只转调；log.sh 缺失时同式内联
# 回退。X8U 的 2*Vs-3060 公式派生在 Ace 不存在。
derive_term() {
if command -v kb_derive_term >/dev/null 2>&1; then
kb_derive_term "$1"
return
fi
case "$1" in ''|*[!0-9]*) return 1;; esac
_dt_t=2500
for _dt_r in 2500 2700 2800 2850 2900 2950 3000 3050 3100; do
if [ "$1" -lt "$_dt_r" ] 2>/dev/null; then break; fi
_dt_t=$_dt_r
done
printf '%s' "$_dt_t"
}
# read_adsp：触发直读 ADSP 当前 deep_term_volt（写 1 触发，读回上次
# 结果；与 service.sh / 上游的 _uv_read_adsp 同款）。>2000 才有效，
# 否则失败（uv_dev 未捕获时读回 0）。
read_adsp() {
[ -e "$P/adsp_read" ] || return 1
echo 1 > "$P/adsp_read" 2>/dev/null
_v=$(cat "$P/adsp_read" 2>/dev/null | tr -d '[:space:]')
case "$_v" in ''|*[!0-9]*) return 1;; esac
[ "$_v" -gt 2000 ] 2>/dev/null || return 1
printf '%s' "$_v"
}
# ko_profile：从 "k_battle: 1.0 ready,... profile=[...]" 行取 profile。
# 顺序：先读 $BK/.webui_profile_cache（与 $BK/ko_loaded_sha 绑定，ko
# 一换标记就变，缓存自动失效）；再读 $UV_LOG（log.sh 的 uv_log_kver
# 会把同一行落盘，grep 小文件比 dmesg 便宜）；最后才退回 dmesg。
# 这样 status 每次调用不再跑 dmesg（dmesg 要扫整个 ring buffer）。
# 取不到返回 1。
ko_profile() {
_mark=$(cat "$BK/ko_loaded_sha" 2>/dev/null | tr -d '[:space:]')
_cache="$BK/.webui_profile_cache"
if [ -n "$_mark" ] && [ -f "$_cache" ]; then
_cmark=$(sed -n '1p' "$_cache" 2>/dev/null | tr -d '[:space:]')
if [ "$_cmark" = "$_mark" ]; then
_cp=$(sed -n '2p' "$_cache" 2>/dev/null)
[ -n "$_cp" ] && { printf '%s' "$_cp"; return 0; }
fi
fi
_l=$(grep 'k_battle: 1.0 ready' "$UV_LOG" 2>/dev/null | tail -1)
[ -n "$_l" ] || _l=$(dmesg 2>/dev/null | grep 'k_battle: 1.0 ready' | tail -1)
[ -n "$_l" ] || return 1
_p=$(printf '%s' "$_l" | sed -n 's/.*profile=\[\([^]]*\)\].*/\1/p')
[ -n "$_p" ] || return 1
if [ -n "$_mark" ]; then
printf '%s\n%s\n' "$_mark" "$_p" > "$_cache.tmp" 2>/dev/null && mv -f "$_cache.tmp" "$_cache" 2>/dev/null
fi
printf '%s' "$_p"
}
# log_total：日志总行数（文件缺失记 0）
log_total() {
_t=0
if [ -f "$UV_LOG" ]; then
_t=$(wc -l < "$UV_LOG" 2>/dev/null | tr -d '[:space:]')
case "$_t" in ''|*[!0-9]*) _t=0;; esac
fi
printf '%s' "$_t"
}
# tail_file_json <file> <n>：文件最后 n 行的 JSON 数组（仅尾部进 DOM，
# 前端永远拿不到整文件；文件缺失/空 -> []）。
# 单进程 awk 逐字符转义。与旧的 shell while-read + 每行一个 sed 子
# 进程逐字节等价（见 tests/test_webui.sh 的等价性检查），另有一处
# 有意改进：旧 jstr 只处理 \ " CR，含 TAB 或其他 C0 控制字符的行会
# 输出非法 JSON；此处把 TAB 转为 \t、其余 C0 控制字符转为 \u00XX，
# 无此类字符的输入输出与旧循环逐字节一致。
tail_file_json() {
_tf=$1; _tn=$2
if [ ! -f "$_tf" ]; then printf '[]'; return 0; fi
tail -n "$_tn" "$_tf" 2>/dev/null | awk '
BEGIN {
for (n=1; n<32; n++) {
ch=sprintf("%c", n)
if (n==9) esc[ch]="\\t"
else if (n==13) esc[ch]="\\r"
else if (n==10) esc[ch]="\\n"
else esc[ch]=sprintf("\\u%04x", n)
}
esc["\\"]="\\\\"; esc["\""]="\\\""
printf "["; first=1
}
{
out=""
for (i=1; i<=length($0); i++) {
c=substr($0,i,1)
if (c in esc) out=out esc[c]
else out=out c
}
if (!first) printf ","
first=0
printf "\"%s\"", out
}
END { printf "]" }
'
}

# thermal_zone：按名字解析 shell_back zone 目录（与 service.sh 的
# kb_thermal_zone 同款；X8U zone65，Ace zone67，编号不同，绝不硬编码）。
thermal_zone() {
for _d in "$SYS"/class/thermal/thermal_zone*/type; do
[ -f "$_d" ] || continue
_t=$(cat "$_d" 2>/dev/null | tr -d "[:space:]")
[ "$_t" = "shell_back" ] || continue
echo "${_d%/type}"
return 0
done
return 1
}
# thermal_is_bound：zone temp 是否已被 bind-mount（$1=zone 目录）。
# 与 service.sh 的 kb_thermal_is_bound 同款：优先用 stat 设备+inode
# 比对（bind 后目标即是伪装文件），后备 /proc/mounts grep。
thermal_is_bound() {
_tz=$1
_f="$BK/thermal_fake_temp"
_t="$_tz/temp"
if _di=$(stat -c '%d %i' "$_t" 2>/dev/null) && _fi=$(stat -c '%d %i' "$_f" 2>/dev/null); then
[ "$_di" = "$_fi" ] && return 0
fi
_m=${KB_PROC_MOUNTS:-/proc/mounts}
grep -q " $_t " "$_m" 2>/dev/null
}
# thermal zone 类型 → 中文标签（具体部位名 + “温度”）。
# 覆盖两机已确认的节点：CPU 各核/簇、GPU、基带、WiFi、机身、充电器、USB 口、
# 快充 MOS、电源管理（含各 PMIC 温控区 pm*_tz）、晶振、内存、视频、常开系统、
# 中框/主板/风扇/闪光灯。未知类型仍直接用原始 type（前端按 label 含“温度”
# 过滤，不显示原始节点名）；故意不打标签的：*-bcl-lvl*（占位 trip，不是
# 温度）、*-ibat-lvl*（单位是 mA）、vbat（单位是 mV）、sys-therm-*（虚拟汇
# 总区，无具体部位）、pm8550_gpio04_usr（部位未确认）。
# 置 _label（不 echo、不 fork；只由 thermal_zones_json 直接调用——
# 函数调用本身不 fork，$(zone_label …) 才会 fork）。
zone_label() {
    case "$1" in
        shell_back) _label="后壳温度" ;;
        shell_front) _label="前壳温度" ;;
        shell_frame) _label="中框温度" ;;
        battery|batt_m_temp) _label="电池温度" ;;
        gpu*) _label="GPU温度" ;;
        modem*|mdm*) _label="基带温度" ;;
        wifi*) _label="WiFi温度" ;;
        skin) _label="机身温度" ;;
        charger) _label="充电器温度" ;;
        board_temp) _label="主板温度" ;;
        fan_temp) _label="风扇温度" ;;
        flash_temp) _label="闪光灯温度" ;;
        usb) _label="USB接口温度" ;;
        usb_temp) _label="USB接口温度" ;;
        svooc_mos_btb_usr) _label="快充接口温度" ;;
        svooc_mos*) _label="快充MOS温度" ;;
        pmic) _label="电源管理温度" ;;
        pm*_tz) _label="电源管理温度" ;;
        xo_therm) _label="晶振温度" ;;
        soc|socd) _label="芯片温度" ;;
        cpuss*) _label="CPU集群温度" ;;
        cpu*) _label="CPU${1#cpu}温度" ;;
        aoss*) _label="常开系统温度" ;;
        ddr*) _label="内存温度" ;;
        video*) _label="视频温度" ;;
        *) _label="$1" ;;
    esac
}

# 各部位温度：枚举全部 thermal zone，置 _zones_json（JSON 数组）。
# 每项 {"type":"shell_back","label":"后壳温度","c":28.2}；读不到 temp 的 zone 跳过。
# 性能：全量 status 每 2s 跑一次，~100 个 zone；旧写法每 zone 4 个子进程
# （cat|tr ×2、fmt1、zone_label），一次 status 约 400 个 fork，是 WebUI
# 卡顿的后端主因之一。此处只用 shell 内建（read/算术/case），零 fork；
# 输出与旧写法一致（tests/test_webui.sh 的 zone 断言 + 负温断言覆盖）。
thermal_zones_json() {
    _zones_json=""
    for _t in "$SYS"/class/thermal/thermal_zone*/type; do
        [ -f "$_t" ] || continue
        IFS= read -r _type < "$_t" 2>/dev/null
        [ -n "$_type" ] || continue
        [ -f "${_t%/type}/temp" ] || continue
        IFS= read -r _temp < "${_t%/type}/temp" 2>/dev/null
        case "$_temp" in ''|*[!0-9-]*) continue ;; esac
        # ui20 (READPATH F10): sanity 带 [-40,150]°C（毫度单位，与
        # kb_httpd 同款）——zone 报 0 或 -273000 时不冒充真实温度。
        if [ "$_temp" -lt -40000 ] || [ "$_temp" -gt 150000 ]; then continue; fi
        # decidegrees -> "28.2"（fmt1 同款，负数正确处理；不 fork）。
        _t100=$((_temp / 100))
        if [ "$_t100" -lt 0 ]; then _c="-$((-_t100 / 10)).$((-_t100 % 10))"; else _c="$((_t100 / 10)).$((_t100 % 10))"; fi
        [ -n "$_c" ] || continue
        zone_label "$_type"
        if [ -n "$_zones_json" ]; then _zones_json="$_zones_json,"; fi
        _zones_json="$_zones_json{\"type\":\"$_type\",\"label\":\"$_label\",\"c\":$_c}"
    done
    _zones_json="[$_zones_json]"
}

# thermal_info：置 _th_spoof（0/1）、_th_high_c（decidegrees）、
# _th_aggr（0/1）、_th_bound（0/1）、_th_batt_c、_th_shell_c、_th_fake_c
# （decidegrees，读不到为空）、_th_watchdog（0/1）、_th_loop（0/1，
# 心跳 15 秒内）。
# 真实壳温：未绑定时读 zone temp（millidegrees→decidegrees）；已绑定
# 时 zone temp 读回伪装值，改读 service.sh 绑定前保存的
# $BK/thermal_real_shell_c（绑定前的最后一次真实值）。
thermal_info() {
_th_spoof=$(rdf_num "$BK/thermal_spoof_on" 2>/dev/null || true)
case "$_th_spoof" in 0|1) : ;; *) _th_spoof=0 ;; esac
_th_high_c=$(rdf_num "$BK/thermal_high_c" 2>/dev/null || true)
case "$_th_high_c" in ''|*[!0-9]*) _th_high_c=550 ;; esac
_th_aggr=$(rdf_num "$BK/thermal_aggr_on" 2>/dev/null || true)
case "$_th_aggr" in 0|1) : ;; *) _th_aggr=0 ;; esac
_th_fake_mode=$(rdf_num "$BK/thermal_fake_mode" 2>/dev/null || true)
case "$_th_fake_mode" in 0|1) : ;; *) _th_fake_mode=0 ;; esac
_th_fixed_c=$(rdf_num "$BK/thermal_fake_c" 2>/dev/null || true)
case "$_th_fixed_c" in ''|*[!0-9]*) _th_fixed_c=360 ;; esac
# 温控模式（V12 四模式：舒适/极限/夜间/积极，见 cmd_set_thermal 的设置契约）：读不到/
# 非法时取默认值（与 kb_httpd 的默认值逐字一致，见 module/kb_httpd.c）。
# comfort_on 缺失=1，comfort_c 缺失/非数字=420（35~45°C 档只由 setter
# 校验，读侧不钳制）；limit_on 缺失=1；night_on 缺失=0；
# night_start 缺失/非数字=2200（22:00），night_end 缺失/非数字=700（07:00）。
_th_comfort_on=$(rdf_num "$BK/thermal_comfort_on" 2>/dev/null || true)
case "$_th_comfort_on" in 0|1) : ;; *) _th_comfort_on=1 ;; esac
_th_comfort_c=$(rdf_num "$BK/thermal_comfort_c" 2>/dev/null || true)
case "$_th_comfort_c" in ''|*[!0-9]*) _th_comfort_c=420 ;; esac
_th_limit_on=$(rdf_num "$BK/thermal_limit_on" 2>/dev/null || true)
case "$_th_limit_on" in 0|1) : ;; *) _th_limit_on=1 ;; esac
# 壳温锁定（1-40）：状态以节点实测值为准（320=开、0=关），marker
# $BK/tbat_pin 只作节点读不到时的回退——节点才是硬件真相，开关显示
# 永远不能与硬件不一致（1-41：handler 写了节点但 marker 未落盘时，
# 开关曾错误显示关）。节点是否可用（节点存在才可开启；缺失时前端显示不支持）。
_th_tbat_pin=$(rdf_num "$BK/tbat_pin" 2>/dev/null || true)
case "$_th_tbat_pin" in 0|1) : ;; *) _th_tbat_pin=0 ;; esac
_th_tbat_avail=0; [ -e "$SYS/module/oplus_chg_v2/parameters/oplus_dbg_tbat" ] && _th_tbat_avail=1
_th_tbat_node=$(rdf_num "$SYS/module/oplus_chg_v2/parameters/oplus_dbg_tbat" 2>/dev/null || true)
case "$_th_tbat_node" in
    320) _th_tbat_pin=1 ;;
    0) _th_tbat_pin=0 ;;
    *) : ;; # 节点读不到/异常：沿用 marker 值
esac
# 内部温度墙：控制类（ko 参数 + 配置文件，param 优先，文件作
# ko 未加载时的后备）；table_state 为只读（0=未启用，1=已启用，
# 2=拒绝启用——如 Ace 上 CGCL 覆盖；-1/缺失 -> null）。table_rw 为
# 生效值（参数优先，缺失时取文件，缺省 0）。
_th_table_rw_p=$(rdf_num "$P/kb_thermal_table_rw" 2>/dev/null || true)
_th_table_rw_f=$(rdf_num "$BK/thermal_table_rw" 2>/dev/null || true)
_th_table_state=$(ko_param_neg1 kb_thermal_table_state)
_th_table_rw=0
[ -n "$_th_table_rw_f" ] && _th_table_rw="$_th_table_rw_f"
[ -n "$_th_table_rw_p" ] && _th_table_rw="$_th_table_rw_p"
case "$_th_table_rw" in 0|1) : ;; *) _th_table_rw=0 ;; esac
# phonecfg14 去温控：总开关（配置文件）、电池温度伪装（节点为准，与
# tbat_pin 同款：gauge_dbg_tbat 非 0 = 开，marker 只作回退）、伪装值、
# cool_down 锁定（节点权限 0400 = 已锁）、ko 真温参数（IC 直读，
# -1/缺失 -> 空）与 ko 跳闸锁存。
_th_remove_on=$(rdf_num "$BK/thermal_remove_on" 2>/dev/null || true)
case "$_th_remove_on" in 0|1) : ;; *) _th_remove_on=0 ;; esac
_th_batt_spoof_on=$(rdf_num "$BK/batt_temp_spoof_on" 2>/dev/null || true)
case "$_th_batt_spoof_on" in 0|1) : ;; *) _th_batt_spoof_on=0 ;; esac
_th_batt_spoof_avail=0; [ -e "$SYS/module/oplus_chg_v2/parameters/gauge_dbg_tbat" ] && _th_batt_spoof_avail=1
_th_gauge_node=$(rdf_num "$SYS/module/oplus_chg_v2/parameters/gauge_dbg_tbat" 2>/dev/null || true)
case "$_th_gauge_node" in
    0) _th_batt_spoof_on=0 ;;
    ''|*[!0-9-]*) : ;; # 节点读不到/异常：沿用 marker 值
    *) _th_batt_spoof_on=1 ;;
esac
_th_batt_fake_c=$(rdf_num "$BK/batt_temp_fake" 2>/dev/null || true)
case "$_th_batt_fake_c" in ''|*[!0-9-]*) _th_batt_fake_c=320 ;; esac
_th_cd_locked=0
_cd_mode=$(stat -c %a "$SYS/class/oplus_chg/battery/cool_down" 2>/dev/null || true)
[ "$_cd_mode" = "400" ] && _th_cd_locked=1
_th_real_batt_p=$(rdf_num "$P/kb_real_batt_temp" 2>/dev/null || true)
case "$_th_real_batt_p" in ''|*[!0-9-]*|-1) _th_real_batt_p="" ;; esac
_th_tripped_p=$(rdf_num "$P/kb_thermal_tripped" 2>/dev/null || true)
case "$_th_tripped_p" in 0|1) : ;; *) _th_tripped_p=0 ;; esac
_th_night_on=$(rdf_num "$BK/thermal_night_on" 2>/dev/null || true)
case "$_th_night_on" in 0|1) : ;; *) _th_night_on=0 ;; esac
_th_night_start=$(rdf_num "$BK/thermal_night_start" 2>/dev/null || true)
case "$_th_night_start" in ''|*[!0-9]*) _th_night_start=2200 ;; esac
# 存盘格式是 HHMM（与 service.sh kb_thermal_night_active 一致）；读后去前导零
# （"0700"→700，否则 jnum 会原样输出 0700 导致非法 JSON；kb_httpd 侧 atoi 同款）。
_th_night_start=$(printf '%s' "$_th_night_start" | sed 's/^0*//'); [ -n "$_th_night_start" ] || _th_night_start=0
_th_night_end=$(rdf_num "$BK/thermal_night_end" 2>/dev/null || true)
case "$_th_night_end" in ''|*[!0-9]*) _th_night_end=700 ;; esac
_th_night_end=$(printf '%s' "$_th_night_end" | sed 's/^0*//'); [ -n "$_th_night_end" ] || _th_night_end=0
_th_batt_c=$(rd_num "class/power_supply/battery/temp" 2>/dev/null || true)
# phonecfg14：电池伪装开时 power_supply/temp 是伪值，real_batt_c 改用
# ko 的 IC 直读真温（kb_real_batt_temp）；ko 无效时留空（null），
# 绝不把伪值当真温显示。伪装关时 ko 参数与 sysfs 同源，优先 ko。
if [ -n "$_th_real_batt_p" ]; then
    _th_batt_c="$_th_real_batt_p"
elif [ "$_th_batt_spoof_on" = 1 ]; then
    _th_batt_c=""
fi
_th_shell_c=""; _th_fake_c=""
_th_bound=0; _th_watchdog=0; _th_loop=0
[ -f "$BK/thermal_watchdog_tripped" ] && _th_watchdog=1
# shell_back zone 路径缓存（status-fast 用）：fast 路径不枚举 thermal
# zone（~100 个 zone 读起来慢，是卡顿主因之一），只读缓存路径的
# type 做校验（防跨启动 zone 编号变化）+ temp。只在路径变化时写；
# 写失败不影响 status（fast 读不到缓存时 real_shell_c 为 null）。
# V12：全量 status 也先读缓存（内建 read + type 校验，零 fork），
# 命中时跳过 thermal_zone() 的全量 type 扫描（~100 个 cat+tr fork，
# 实测约 0.5s）；缓存缺失/失效（type 不再是 shell_back）时回退全量
# 扫描，结果不变。注意重定向顺序：2>/dev/null 必须在 < 之前，否则
# dash 会把“打不开文件”的报错漏到 stderr（stdout 唯一输出的契约）。
_zc="$BK/.webui_shell_zone"
_tz=""
IFS= read -r _tz 2>/dev/null < "$_zc" || _tz=""
if [ -n "$_tz" ]; then
_ty=""; IFS= read -r _ty 2>/dev/null < "$_tz/type" || _ty=""
[ "$_ty" = "shell_back" ] || _tz=""
fi
[ -z "$_tz" ] && _tz=$(thermal_zone 2>/dev/null || true)
if [ -n "$_tz" ]; then
_zold=$(cat "$_zc" 2>/dev/null | tr -d '[:space:]')
if [ "$_zold" != "$_tz" ]; then
printf '%s\n' "$_tz" > "$_zc.tmp" 2>/dev/null && mv -f "$_zc.tmp" "$_zc" 2>/dev/null
fi
fi
if [ -n "$_tz" ]; then
if thermal_is_bound "$_tz"; then
_th_bound=1
_th_shell_c=$(rdf_num "$BK/thermal_real_shell_c" 2>/dev/null || true)
_fm=$(rdf_num "$BK/thermal_fake_temp" 2>/dev/null || true)
[ -n "$_fm" ] && _th_fake_c=$((_fm / 100))
else
_sm=$(rdf_num "$_tz/temp" 2>/dev/null || true)
[ -n "$_sm" ] && _th_shell_c=$((_sm / 100))
fi
fi
_hb=$(rdf_num "$BK/thermal_loop_heartbeat" 2>/dev/null || true)
if [ -n "$_hb" ]; then
_now=$(date +%s 2>/dev/null || echo 0)
_age=$((_now - _hb))
case "$_age" in -*) _age=0 ;; esac
[ "$_age" -le 15 ] 2>/dev/null && _th_loop=1
fi
}

# driver log（battery_log_content）表头期望值（原厂 47 字段表头逐字一致）。
LOG_HEAD_EXPECT=",batt_temp,shell_temp,vbat_mv,vbat_min_mv,ibat_ma,batt_soc,ui_soc,wired_online,charge_type,notify_code,wired_ibus_ma,wired_vbus_mv,smooth_soc,led_on,fv_mv,fcc_ma,wired_icl_ma,otg_switch,cool_down,bcc_current,normal_cool_down,chg_cycle,mmi_chg,usb_status,cc_detect,batt_full,rechging,pd_svooc,prop_status,batt_qmax,batt_soh,gauge_car_c,batt_rm,batt_fcc,high_temp_vol_time,vooc_online,vooc_started,vooc_charging,vooc_online_keep,vooc_sid,adapter_id,bs_soc_centi,bs_smooth_soc,bs_smooth_soc_centi,bs_smooth_map_lower,bs_smooth_map_upper,bs_formula"
# log_trusted_info：driver log 校验 + 派生（与 batt_telemetry.sh 同款）。
# 输入 _vbat_mv/_chip_soc/_rm（实时值，调用前须已读）；置
# _log_trusted（0/1）、_shell_decic（壳温 decidegrees）、_fv_mv、
# _thermal_level、_adapter_id、_batt_full。表头须与原厂 47 字段表头
# 逐字一致；内容 f3/f6/f33 再与实时 vbat/chip_soc/rm 交叉校验（容差
# ±50mV/±2/±50mAh）。任一失败则派生字段全为空，绝不显示未校验的值。
# 全量 status 与 status-fast 共用同一份（绝不跳过校验）。
log_trusted_info() {
_log_trusted=0; _shell_decic=""; _fv_mv=""; _thermal_level=""; _adapter_id=""; _batt_full=""; _vooc_sid=""
_log_head=$(rd "class/oplus_chg/battery/battery_log_head" || true)
_log_csv=$(rd "class/oplus_chg/battery/battery_log_content" || true)
if [ -n "$_log_head" ] && [ "$_log_head" = "$LOG_HEAD_EXPECT" ] && [ -n "$_log_csv" ]; then
_log=${_log_csv#,}
_lv=$(printf '%s' "$_log" | cut -d, -f3)
_ls=$(printf '%s' "$_log" | cut -d, -f6)
_lrm=$(printf '%s' "$_log" | cut -d, -f33)
_ok=1
# 交叉校验（实时节点存在时才比；log 值非整数也算失败，fail-closed）。
if [ -n "$_vbat_mv" ] && [ -n "$_lv" ]; then within "$_lv" "$_vbat_mv" 50 || _ok=0; fi
if [ -n "$_chip_soc" ] && [ -n "$_ls" ]; then within "$_ls" "$_chip_soc" 2 || _ok=0; fi
if [ -n "$_rm" ] && [ -n "$_lrm" ]; then within "$_lrm" "$_rm" 50 || _ok=0; fi
if [ "$_ok" = "1" ]; then
_log_trusted=1
_sh=$(printf '%s' "$_log" | cut -d, -f2)
_fv=$(printf '%s' "$_log" | cut -d, -f15)
_cool=$(printf '%s' "$_log" | cut -d, -f19)
_adid=$(printf '%s' "$_log" | cut -d, -f41)
_bfull=$(printf '%s' "$_log" | cut -d, -f26)
_vsid=$(printf '%s' "$_log" | cut -d, -f40)
# shell_temp 为 0（decidegrees）= 驱动未汇报壳温，不是 0.0°C：当作缺失，
# 后端发 null，前端隐藏热点 pill（与 usb_temp 的 0 处理一致）。
case "$_sh" in ''|0|*[!0-9-]*) _sh="";; esac
case "$_fv" in ''|*[!0-9]*) _fv="";; esac
case "$_cool" in ''|*[!0-9]*) _cool="";; esac
case "$_adid" in ''|*[!0-9]*) _adid="";; esac
case "$_bfull" in ''|*[!0-9]*) _bfull="";; esac
case "$_vsid" in ''|0|*[!0-9]*) _vsid="";; esac
_shell_decic="$_sh"; _fv_mv="$_fv"
_thermal_level="$_cool"; _adapter_id="$_adid"; _batt_full="$_bfull"; _vooc_sid="$_vsid"
fi
fi
}
# derive_protocol：协议判定。
# 主判定：ko 参数 kb_charge_type = 驱动 OPLUS_CHG_USB_TYPE 枚举
# （wired_type，MMS wired item 3），按枚举表直映射：
# 1 SDP / 2 DCP / 3 CDP / 4 ACA / 5 C / 6 PD / 7 PD_DRP / 8 PD_PPS /
# 9 PD_SDP / 10 APPLE_BKID / 11 QC2 / 12 QC3 / 13 VOOC / 14 SVOOC /
# 15 UFCS；0 = 无/未知类型 -> none（但 Charging 且 vbus>0 时是插电
# 初期 5V 慢充，显示「慢充」/slow；真未插电 vbus=0 才保持 none）；
# 表外 -> unknown。
# kb_charge_type 不可用（ko 未加载/读失败 -> 空）时回落旧三标志推导：
# voocchg_ing>0 -> SVOOC；ppschg_ing=3/4 -> UFCS；=1/2 -> PPS；
# protocol_type>0 -> unknown；否则 none。
# 全量 status 与 status-fast 共用同一份。
derive_protocol() {
_proto="none"; _ptag="none"
_ct=$(ko_param_neg1 kb_charge_type)
if [ -n "$_ct" ]; then
case "$_ct" in
0) _proto="none"; _ptag="none"
# 插电初期驱动 wired_type=0 但已在 5V 慢充（Charging 且 vbus>0）：
# 显示「慢充」而非「未充电」；真未插电（vbus=0）才保持 none。
if [ "$_status" = "Charging" ] && [ -n "$_vbus" ] && [ "$_vbus" -gt 0 ] 2>/dev/null; then _proto="慢充"; _ptag="slow"; fi;;
1) _proto="SDP"; _ptag="sdp";;
2) _proto="DCP"; _ptag="dcp";;
3) _proto="CDP"; _ptag="cdp";;
4) _proto="ACA"; _ptag="aca";;
5) _proto="C"; _ptag="c";;
6) _proto="PD"; _ptag="pd";;
7) _proto="PD_DRP"; _ptag="pd_drp";;
8) _proto="PD_PPS"; _ptag="pd_pps";;
9) _proto="PD_SDP"; _ptag="pd_sdp";;
10) _proto="APPLE_BKID"; _ptag="apple_bkid";;
11) _proto="QC2"; _ptag="qc2";;
12) _proto="QC3"; _ptag="qc3";;
13) _proto="VOOC"; _ptag="vooc";;
14) _proto="SVOOC"; _ptag="svooc";;
15) _proto="UFCS"; _ptag="ufcs";;
*) _proto="unknown"; _ptag="unknown";;
esac
elif [ -n "$_vooc" ] && [ "$_vooc" -gt 0 ] 2>/dev/null; then
_proto="SVOOC"; _ptag="svooc"
elif [ "$_pps" = "3" ] || [ "$_pps" = "4" ]; then
_proto="UFCS"; _ptag="ufcs"
elif [ "$_pps" = "1" ] || [ "$_pps" = "2" ]; then
_proto="PPS"; _ptag="pps"
elif [ -n "$_ptype" ] && [ "$_ptype" -gt 0 ] 2>/dev/null; then
_proto="unknown"; _ptag="unknown"
fi
}
# derive_stage：充电阶段（官方定义，驱动 charge_type 为准）。
# 输入 _status/_batt_full/_chg_type/_vbat_mv/_fv_mv/_ibat，置 _stage。
# 未充电 / 充满 / 涓流（驱动报 Trickle）/ 恒压（电压已到 FV）/ 恒流。
# 驱动 charge_type（class/power_supply/battery/charge_type）由
# oplus_comm_check_battery_charge_type 判定：快充（UFCS/SVOOC/PPS）时恒为
# Fast，不报 Trickle；非快充且 vbat 达 FV-dec_vol（离 FV 差 0–40mV）时报
# Trickle。快充内的恒流/恒压仍按电压分（电压到 FV 即恒压）；charge_type
# 缺失时退回电流启发式（电流 <500mA 为涓流）。
# 全量 status 与 status-fast 共用同一份。
derive_stage() {
_stage="未充电"
if [ "$_status" = "Charging" ]; then
if [ "$_batt_full" = "1" ]; then _stage="充满"
elif [ "$_chg_type" = "Trickle" ]; then _stage="涓流"
elif [ -n "$_vbat_mv" ] && [ -n "$_fv_mv" ] && [ "$_vbat_mv" -ge "$_fv_mv" ] 2>/dev/null; then _stage="恒压"
elif [ "$_chg_type" = "Fast" ]; then _stage="恒流"
elif [ -n "$_ibat" ]; then _sai=${_ibat#-}; if [ "$_sai" -lt 500 ] 2>/dev/null; then _stage="涓流"; else _stage="恒流"; fi
else _stage="恒流"; fi
fi
}

# ---------- 8 点新增读数工具 ----------
# usb_volt_to_temp <volt_mv>：USB 接口 NTC 电压 -> 整摄氏度，与驱动
# oplus_wired_get_usb_temp 同式。电压来自 /sys/class/oplus_chg/usb/
# usbtemp_volt_l|r（mV，buck 充电 IC 的 USB NTC ADC）；换算表是两机 DT
# 都选的 "855" 表（oplus,adc_info_name='855'，见 Ace/X8U DTBO；
# con_volt_855/con_temp_855 共 146 项，-20~125°C，见 kernel-src
# charger_ic/op_charge.h）。查表循环与驱动逐字同式：从表尾往表头找第
# 一个 volt_table[i] >= volt，找不到时 i=0（-20°C）。NTC 补偿
# （usbtemp_ntc_temp_*_compensation）两机 DT 均为 0，故不另加。
# 电压 <=0 或 >1875（ADC 参考 1.875V，不可能的值）-> 失败（null），
# 绝不把“无读数”算成 125°C。
USB_VOLT_855="1725 1716 1707 1697 1687 1677 1666 1655 1643 1631 1618 1605 1591 1577 1562 1547 1531 1515 1499 1482 1465 1447 1429 1410 1391 1372 1352 1332 1311 1291 1270 1248 1227 1205 1183 1161 1139 1117 1094 1072 1049 1027 1004 982 960 938 915 893 872 850 829 808 787 766 746 726 706 687 668 649 631 613 595 578 561 544 528 512 497 482 467 453 439 426 412 400 387 375 363 352 341 330 320 310 300 290 281 272 264 255 247 239 232 224 217 210 204 197 191 185 179 174 168 163 158 153 148 143 139 135 131 126 123 119 115 112 108 105 102 99 96 93 90 87 85 82 80 78 75 73 71 69 67 65 63 61 60 58 56 55 53 52 50 49 47 46"
usb_volt_to_temp() {
case "$1" in ''|*[!0-9]*) return 1;; esac
[ "$1" -le 0 ] 2>/dev/null && return 1
[ "$1" -gt 1875 ] 2>/dev/null && return 1
printf '%s' "$USB_VOLT_855" | awk -v volt="$1" '
{ n=split($0, t, " ")
  j=n
  while (j > 1 && t[j] < volt) j--
  print -20+j-1
}'
}
# zone_temp_by_type <type>：按精确 type 名找 thermal zone，返回 temp
# （millidegrees，整数）；无此 zone / 读不到 -> 失败。编号绝不硬编码。
zone_temp_by_type() {
for _d in "$SYS"/class/thermal/thermal_zone*/type; do
[ -f "$_d" ] || continue
_t=$(cat "$_d" 2>/dev/null | tr -d "[:space:]")
[ "$_t" = "$1" ] || continue
_v=$(cat "${_d%/type}/temp" 2>/dev/null | tr -d "[:space:]")
case "$_v" in ''|*[!0-9-]*) return 1;; esac
printf '%s' "$_v"
return 0
done
return 1
}
# moisture_node：进液检测开关节点。CLASS_ATTR 在 qcom-battery 类上
# （charger_ic/oplus_hal_adsp.c 的 battery_class_attrs，类名 qcom-battery），
# 故路径是 /sys/class/qcom-battery/moisture_detection_en；旧内核可能挂在
# oplus_chg 类下，作第二候选。两个都不存在 -> 失败（开关隐藏，绝不伪造）。
moisture_node() {
for _c in qcom-battery oplus_chg; do
[ -e "$SYS/class/$_c/moisture_detection_en" ] && { printf '%s' "$SYS/class/$_c/moisture_detection_en"; return 0; }
done
return 1
}
# ko_param_pos <name>：读 ko 参数，只接受 >0 的整数（0/-1/缺失/非整数
# -> 空，即 null；0 对电流/电压/线阻/VID 不是有意义的值）。
ko_param_pos() {
_v=$(rdf_num "$P/$1" 2>/dev/null || true)
case "$_v" in ''|*[!0-9]*) _v="";; esac
[ -n "$_v" ] && [ "$_v" -gt 0 ] 2>/dev/null || _v=""
printf '%s' "$_v"
}
# ko_param_neg1 <name>：读 ko 整数遥测参数；-1 = 未知 -> 空（即 null），
# 缺失/非整数同样为空。-1 是 ko 的“无读数”标记，绝不能当成 -1 mA 显示。
ko_param_neg1() {
_v=$(rdf_num "$P/$1" 2>/dev/null || true)
case "$_v" in ''|*[!0-9-]*) _v="";; esac
[ "$_v" = "-1" ] && _v=""
printf '%s' "$_v"
}
# param_str <绝对路径>：读文件首行，去尾部空白（内部空格保留——PDO
# 档位列表与生效方名字是空格分隔的，绝不能用 rdf 去全部空白）。
# 文件缺失/空行 -> 空（即 null）。
param_str() {
_s=$(head -n 1 "$1" 2>/dev/null | tr -d '\r' | sed 's/[[:space:]]*$//')
printf '%s' "$_s"
}
# ko_param_write <param> <value>：写 ko 参数（节点存在才写）；成功返回 0，
# 节点缺失或写失败返回 1（ko 可能拒绝非法值，如 VOOC 类型不支持）。
ko_param_write() {
[ -e "$P/$1" ] || return 1
printf '%s' "$2" > "$P/$1" 2>/dev/null || return 1
return 0
}
# conv_state_json <file>：读 6a 电流收敛状态文件（"阶段 目标 周期数
# 开始时间"，阶段=active/done），输出 {"phase":...,"target_ma":...}；
# 文件缺失/非法时两者均为 null（前端显示“未启动”，不是错误）。
conv_state_json() {
_ph=""; _tg=""
if [ -f "$1" ]; then
read _ph _tg _cy _st < "$1" 2>/dev/null
fi
case "$_ph" in active|done) : ;; *) _ph="";; esac
case "$_tg" in ''|*[!0-9]*) _tg="";; esac
printf '{"phase":%s,"target_ma":%s}' "$(jstr "$_ph")" "$(jnum "$_tg")"
}
# official_full_json：读 6c 官方充满状态文件（"状态 进入时间 满充电压"，
# 状态=charging/hold），输出 {"state":...,"fv_mv":...}；文件缺失/非法
# 时两者均为 null（前端显示“正常”，不是错误；service.sh 只在保持中
# 才写此文件，平时删掉它）。
official_full_json() {
_st=""; _fv=""
if [ -f "$BK/official_full_state" ]; then
read _st _en _fv < "$BK/official_full_state" 2>/dev/null
fi
case "$_st" in charging|hold) : ;; *) _st="";; esac
case "$_fv" in ''|*[!0-9]*) _fv="";; esac
printf '{"state":%s,"fv_mv":%s}' "$(jstr "$_st")" "$(jnum "$_fv")"
}
# cv_enabled_file：恒压总开关配置文件（$BK/cv_enabled），缺失/非法 -> 1（默认开）。
cv_enabled_file() {
_v=$(rdf_num "$BK/cv_enabled" 2>/dev/null || true)
case "$_v" in 0|1) printf '%s' "$_v";; *) printf '1';; esac
}
# plc_parse <raw>：plc 节点读回 "status=N" -> N；格式不对 -> 失败。
plc_parse() {
case "$1" in status=*)
_v=${1#status=}
case "$_v" in ''|*[!0-9]*) return 1;; esac
printf '%s' "$_v"
return 0;;
esac
return 1
}
# derive_thermal_reason：限流原因派生。
# 词表是 stock 驱动自己的词（none / gauge_comfort / real_watch /
# real_limit / real_force / gauge_temp_voter / btb_limit，fallback
# unknown——词表与驱动的 thermal_reason_text 跳表一致；阈值是
# k_battle 自己的定义，不是驱动的内部阈值：BTB 55°C 取 stock USB_55C
# （oplus_mms_wired.c 的 USB 过温阈值）；电量计高温墙取用户配的
# thermal_high_c（默认 55.0°C）；60°C 为强制限流线；40°C 为舒适温区
# 起点。输入：_temp_decic（电量计温度 decidegrees）、_btb_decic
# （快充排线座 decidegrees）、_thermal_level（cool_down）、_th_high_c
# （decidegrees）。置 _thermal_reason。优先级：BTB 过热 > 强制 >
# 到墙 > 接近墙 > 舒适温区 > 驱动正在限流（cool_down>0 但温度未进任何
# 区间）> 无 > 未知（温度与 cool_down 都读不到）。
derive_thermal_reason() {
_thermal_reason="unknown"
if [ -n "$_btb_decic" ] && [ "$_btb_decic" -ge 550 ] 2>/dev/null; then
_thermal_reason="btb_limit"
elif [ -n "$_temp_decic" ] && [ "$_temp_decic" -ge 600 ] 2>/dev/null; then
_thermal_reason="real_force"
elif [ -n "$_temp_decic" ] && [ -n "$_th_high_c" ] && [ "$_temp_decic" -ge "$_th_high_c" ] 2>/dev/null; then
_thermal_reason="real_limit"
elif [ -n "$_temp_decic" ] && [ -n "$_th_high_c" ] && [ "$_temp_decic" -ge $((_th_high_c - 100)) ] 2>/dev/null; then
_thermal_reason="real_watch"
elif [ -n "$_temp_decic" ] && [ "$_temp_decic" -ge 400 ] 2>/dev/null; then
_thermal_reason="gauge_comfort"
elif [ -n "$_thermal_level" ] && [ "$_thermal_level" -gt 0 ] 2>/dev/null; then
_thermal_reason="gauge_temp_voter"
elif [ -n "$_temp_decic" ] || [ -n "$_thermal_level" ]; then
_thermal_reason="none"
fi
}

# adapter_vendor：读 ko 参数 kb_adapter_vendor，置 _vendor。
# 厂商分类只有 ko 能做（SID/VID 对照表在 ko 里）；值只接受
# "官方 OPLUS"/"第三方"，其余一律空（-> null），绝不编品牌名。
# 注意：rdf() 会去全部空白（含 "官方 OPLUS" 中间的空格），故这里用首行
# 去尾空白的读法，绝不能用 rdf。全量 status 与 status-fast 共用同一份。
adapter_vendor() {
_vendor_raw=$(cat "$P/kb_adapter_vendor" 2>/dev/null | head -n 1 | tr -d '\r' | sed 's/[[:space:]]*$//' || true)
_vendor=""
case "$_vendor_raw" in "官方 OPLUS"|"第三方") _vendor="$_vendor_raw";; esac
}
# usb_iface_temps：读 usbtemp_volt_l/r，经 usb_volt_to_temp（"855" 表）
# 换算，置 _usb_l_c/_usb_r_c（一位小数摄氏度字符串；读不到/换算失败
# 为空 -> null）。全量 status 与 status-fast 共用同一份；usb_btb 不在
# 这里（它要枚举 thermal zone，快路读不起，见 cmd_status_fast）。
usb_iface_temps() {
_usb_l_c=""; _usb_r_c=""
_usb_l_v=$(rd_num "class/oplus_chg/usb/usbtemp_volt_l" || true)
_usb_r_v=$(rd_num "class/oplus_chg/usb/usbtemp_volt_r" || true)
_t=$(usb_volt_to_temp "$_usb_l_v" 2>/dev/null || true)
[ -n "$_t" ] && _usb_l_c=$(fmt1 $((_t * 10)) 2>/dev/null || true)
_t=$(usb_volt_to_temp "$_usb_r_v" 2>/dev/null || true)
[ -n "$_t" ] && _usb_r_c=$(fmt1 $((_t * 10)) 2>/dev/null || true)
}

# ---------- 子命令 ----------
# ui3：系统选举读数——解析 /proc/oplus-votable/GAUGE_SHUTDOWN_
# VOLTAGE/status 的 effective 行尾 v= 值（Max 选举结果）。注意：
# 这只是原厂选举层读数，vote_override 下发后驱动实际采用的阈值
# 由模块强制（见 PHASE-UI2-NOTES §4），两者不一致是预期。读不到
# /解析不出 -> 空（JSON null）。与 kb_httpd collect_election 同
# 口径（parity）。
kb_election_mv() {
    [ -f /proc/oplus-votable/GAUGE_SHUTDOWN_VOLTAGE/status ] || return 0
    awk '/^effective=/ { for (i = 1; i <= NF; i++) if ($i ~ /^v=[0-9]+$/) { sub(/^v=/, "", $i); print $i; exit } }' \
        /proc/oplus-votable/GAUGE_SHUTDOWN_VOLTAGE/status 2>/dev/null
}

# ui3：实时 nit 换算；ui5 口径修正（BRIGHTNESS-LEVEL-DIG）：背光
# 节点值 D（0..4094）与配置表逻辑等级 L（0..4674）是两个空间，
# 中间隔 Apollo 表（display_apollo_list_*.xml，行格式
# <Level>L, D, D, 增益×6, nit</Level>）。当前 nit = 节点 D 在
# Apollo 表 (D, nit) 点列上线性插值；配置表 max= 等级（L）处的
# nit -> 服务上限 nit（公式不变）。Apollo 表读不到/解析失败时
# 回退 ui3 旧公式（D 直查 L 表），并以 _nit_src 标注口径
# （"apollo" | "legacy"，缺失为空 -> JSON null），页面据此给
# 回退值打「旧口径」标。结果写入 _nit_now / _nit_max / _nit_src
# （"%.1f" 字符串；任一环节缺失为空；表在但节点读不到时只有
# 上限）。面板后缀现场读 /proc/devinfo/lcd（与 customize.sh
# 同法，读不到通配）。与 kb_httpd collect_nit 同公式同回退
# （parity）：插值式 n1 + (n2-n1)*(t-l1)/(l2-l1)，两端夹紧；
# Apollo 的 D 有重复值（低段多个 L 共用一个 D），同 nit_interp
# 扫描形制下精确命中重复 D 时取首行（最低 L），多义约 1 nit。
kb_nit_live() {
    _nit_now=""; _nit_max=""; _nit_src=""
    _ncfg=""
    _npanel=$(sed -n 's/^Device manufacture:[[:space:]]*//p' /proc/devinfo/lcd 2>/dev/null | head -n 1 | tr -d '[:space:]')
    if [ -n "$_npanel" ] && [ -f "/my_product/vendor/etc/display_brightness_config_${_npanel}.xml" ]; then
        _ncfg="/my_product/vendor/etc/display_brightness_config_${_npanel}.xml"
    else
        for _nf in /my_product/vendor/etc/display_brightness_config_*.xml; do
            [ -f "$_nf" ] && { _ncfg="$_nf"; break; }
        done
    fi
    [ -n "$_ncfg" ] || return 0
    _napol=""
    if [ -n "$_npanel" ] && [ -f "/my_product/vendor/etc/display_apollo_list_${_npanel}.xml" ]; then
        _napol="/my_product/vendor/etc/display_apollo_list_${_npanel}.xml"
    else
        for _nf in /my_product/vendor/etc/display_apollo_list_*.xml; do
            [ -f "$_nf" ] || continue
            [ -z "$_napol" ] && _napol="$_nf"
            if [ -n "$_npanel" ]; then
                case "$_nf" in
                    *"_${_npanel}_"*|*"_${_npanel}."*) _napol="$_nf"; break ;;
                esac
            fi
        done
    fi
    _nlvl=""
    for _nn in "$SYS/class/backlight/panel0-backlight/brightness" "$SYS/class/backlight/panel1-backlight/brightness"; do
        if [ -f "$_nn" ]; then
            _nlvl=$(cat "$_nn" 2>/dev/null | tr -d '[:space:]')
            [ -n "$_nlvl" ] && break
        fi
    done
    if [ -z "$_nlvl" ]; then
        for _nn in "$SYS"/class/backlight/*/brightness; do
            if [ -f "$_nn" ]; then
                _nlvl=$(cat "$_nn" 2>/dev/null | tr -d '[:space:]')
                [ -n "$_nlvl" ] && break
            fi
        done
    fi
    case "$_nlvl" in ''|*[!0-9]*) _nlvl="" ;; esac
    _nres=$(awk -v target="${_nlvl:--1}" '
        function interp(t,   i) {
            if (t <= lv[1]) return nv[1]
            if (t >= lv[n]) return nv[n]
            for (i = 2; i <= n; i++) {
                if (t <= lv[i]) {
                    if (lv[i] == lv[i-1]) return nv[i]
                    return nv[i-1] + (nv[i] - nv[i-1]) * (t - lv[i-1]) / (lv[i] - lv[i-1])
                }
            }
            return nv[n]
        }
        /<brightness_table/ { if (match($0, /max="[0-9]+"/)) { m = substr($0, RSTART, RLENGTH); gsub(/[^0-9]/, "", m); tabmax = m + 0 } }
        /<level>/ { line = $0; sub(/.*<level>/, "", line); sub(/<\/level>.*/, "", line); k = split(line, a, ","); if (k >= 3) { n++; lv[n] = a[2] + 0; nv[n] = a[3] + 0 } }
        END {
            if (n == 0) exit
            if (tabmax == "") tabmax = lv[n]
            printf "%.1f", interp(tabmax)
            if (target >= 0) printf " %.1f", interp(target)
        }' "$_ncfg" 2>/dev/null)
    _nleg=""
    case "$_nres" in
        *\ *) _nit_max=${_nres%% *}; _nleg=${_nres##* } ;;
        ?*) _nit_max=$_nres ;;
    esac
    [ -n "$_nlvl" ] && [ -n "$_nit_max" ] || return 0
    _nit_now="$_nleg"; _nit_src="legacy"
    if [ -n "$_napol" ]; then
        _ares=$(awk -v target="$_nlvl" '
            function interp(t,   i) {
                if (t <= dd[1]) return dn[1]
                if (t >= dd[m]) return dn[m]
                for (i = 2; i <= m; i++) {
                    if (t <= dd[i]) {
                        if (dd[i] == dd[i-1]) return dn[i]
                        return dn[i-1] + (dn[i] - dn[i-1]) * (t - dd[i-1]) / (dd[i] - dd[i-1])
                    }
                }
                return dn[m]
            }
            /<Level>/ { line = $0; sub(/.*<Level>/, "", line); sub(/<\/Level>.*/, "", line); k = split(line, a, ","); if (k == 10) { m++; dd[m] = a[2] + 0; dn[m] = a[10] + 0 } }
            END { if (m > 1) printf "%.1f", interp(target) }' "$_napol" 2>/dev/null)
        if [ -n "$_ares" ]; then
            _nit_now="$_ares"; _nit_src="apollo"
        fi
    fi
}

cmd_status() {
_loaded=0
[ -e "$P/adsp_write" ] && _loaded=1
_ko_file=$(kb_pick_ko 2>/dev/null || true)
_ko_present=0
if [ -n "$_ko_file" ] && [ -f "$MODDIR/$_ko_file" ]; then _ko_present=1; fi
_profile=$(ko_profile 2>/dev/null || true)
_resume=$(rdf_num "$P/resume" 2>/dev/null || true)
_hooks=""
if [ "$_resume" = "0" ]; then _hooks=1; elif [ "$_resume" = "1" ]; then _hooks=0; fi
_apply=$(rdf_num "$P/uv_apply" 2>/dev/null || true)
# 充电功率（phase A/C/D + UFCS-max）：ko 参数 + 配置文件状态。参数缺失
# （老 ko）时为 null；配置文件缺失时为 null（= 未配置，service.sh 视为 0）。
# ufcs_max_orig 为原厂上限原值（ko 只读参数 kb_ufcs_max_orig；-1/读不到
# 时置空 -> null）。
_ufcs_p=$(rdf_num "$P/kb_ufcs_off" 2>/dev/null || true)
_ufcs_f=$(rdf_num "$BK/ufcs_off" 2>/dev/null || true)
_svooc_p=$(rdf_num "$P/kb_svooc_off" 2>/dev/null || true)
_svooc_f=$(rdf_num "$BK/svooc_off" 2>/dev/null || true)
# PPS 关闭：ko 参数 + 配置文件状态（与 ufcs/svooc 同款）。
_ppsoff_p=$(rdf_num "$P/kb_pps_off" 2>/dev/null || true)
_ppsoff_f=$(rdf_num "$BK/pps_off" 2>/dev/null || true)
# 恒压总开关：配置文件状态，缺失默认为 1（开）。
_cv_en=$(cv_enabled_file)
# 内核功能参数（ko-features）：控制类（ko 参数 + 配置文件，param
# 优先，文件作 ko 未加载时的后备）；只读遥测（-1 = 未知 -> null）。
_ovp_guard_p=$(rdf_num "$P/kb_ovp_guard" 2>/dev/null || true)
_ovp_guard_f=$(rdf_num "$BK/ovp_guard" 2>/dev/null || true)
_ovp_limit_p=$(rdf_num "$P/kb_ovp_limit_mv" 2>/dev/null || true)
_ovp_limit_f=$(rdf_num "$BK/ovp_limit_mv" 2>/dev/null || true)
_vooc_tgt_p=$(rdf_num "$P/kb_vooc_target_ma" 2>/dev/null || true)
_vooc_tgt_f=$(rdf_num "$BK/vooc_target_ma" 2>/dev/null || true)
# SVOOC 满血重发：控制类（ko 参数 + 配置文件，param 优先，
# 文件作 ko 未加载时的后备）；与上面同款。
_vooc_resend_p=$(rdf_num "$P/kb_vooc_resend" 2>/dev/null || true)
_vooc_resend_f=$(rdf_num "$BK/vooc_resend" 2>/dev/null || true)
# SVOOC 曲线提速（phonecfg22）：控制类（ko 参数 + 配置文件，param 优先）。
# 上限在页面/文件层用 mA，ko 参数是 100mA 档位（91–120），读时 ×100。
_vcurve_boost_p=$(rdf_num "$P/kb_vooc_curve_boost" 2>/dev/null || true)
_vcurve_boost_f=$(rdf_num "$BK/vooc_curve_boost" 2>/dev/null || true)
_vcurve_max_p_raw=$(rdf_num "$P/kb_vooc_curve_max" 2>/dev/null || true)
_vcurve_max_p=""
[ -n "$_vcurve_max_p_raw" ] && _vcurve_max_p=$((_vcurve_max_p_raw * 100))
_vcurve_max_f=$(rdf_num "$BK/vooc_curve_max_ma" 2>/dev/null || true)
_mmi_p=$(rdf_num "$P/kb_mmi_charging_enable" 2>/dev/null || true)
_mmi_f=$(rdf_num "$BK/mmi_charging_enable" 2>/dev/null || true)
_led_p=$(rdf_num "$P/kb_led_suppress" 2>/dev/null || true)
_led_f=$(rdf_num "$BK/led_suppress" 2>/dev/null || true)
# DTBO 过流/满充参数：控制类（ko 参数 +
# 配置文件，param 优先，文件作 ko 未加载时的后备）；与上面同款。
_ibus_over_p=$(rdf_num "$P/kb_ufcs_ibus_over_ma" 2>/dev/null || true)
_ibus_over_f=$(rdf_num "$BK/ufcs_ibus_over_ma" 2>/dev/null || true)
_ibat_over_p=$(rdf_num "$P/kb_ufcs_ibat_over_ma" 2>/dev/null || true)
_ibat_over_f=$(rdf_num "$BK/ufcs_ibat_over_ma" 2>/dev/null || true)
_lcf_p=$(rdf_num "$P/kb_lcf_remove" 2>/dev/null || true)
_lcf_f=$(rdf_num "$BK/lcf_remove" 2>/dev/null || true)
_pps_step_p=$(rdf_num "$P/kb_pps_step_ma" 2>/dev/null || true)
_pps_step_f=$(rdf_num "$BK/pps_step_ma" 2>/dev/null || true)
# 容量与满充（1-40）：控制类（ko 参数 + 配置文件，param 优先，文件作
# ko 未加载时的后备）；与上面同款。
_rsv_p=$(rdf_num "$P/kb_reserve_soc_zero" 2>/dev/null || true)
_rsv_f=$(rdf_num "$BK/reserve_soc_zero" 2>/dev/null || true)
_dec_p=$(rdf_num "$P/kb_dec_cv_cc" 2>/dev/null || true)
_dec_f=$(rdf_num "$BK/dec_cv_cc" 2>/dev/null || true)
_fakevooc_p=$(rdf_num "$P/kb_fake_vooc_check_off" 2>/dev/null || true)
_fakevooc_f=$(rdf_num "$BK/fake_vooc_check_off" 2>/dev/null || true)
_th_override_f=$(rdf_num "$BK/thermal_override" 2>/dev/null || true)
# 恒压涓流 / PPS 上限 / 满充上限：控制类（ko 参数 + 配置文件，
# param 优先，文件作 ko 未加载时的后备）；与上面同款。cv_state/
# cv_target_ma 为只读遥测（-1/缺失 -> null）。
_cv_ctrl_p=$(rdf_num "$P/kb_cv_ctrl" 2>/dev/null || true)
_cv_ctrl_f=$(rdf_num "$BK/cv_ctrl" 2>/dev/null || true)
_cv_thr_p=$(rdf_num "$P/kb_cv_batt_vol_thr_mv" 2>/dev/null || true)
_cv_thr_f=$(rdf_num "$BK/cv_batt_vol_thr_mv" 2>/dev/null || true)
_cv_max_p=$(rdf_num "$P/kb_cv_max_ma" 2>/dev/null || true)
_cv_max_f=$(rdf_num "$BK/cv_max_ma" 2>/dev/null || true)
_cv_trickle_p=$(rdf_num "$P/kb_cv_tc_full_ma" 2>/dev/null || true)
_cv_trickle_f=$(rdf_num "$BK/cv_tc_full_ma" 2>/dev/null || true)
# phonecfg13：恒压绝对电压律参数（与上面同款：param 优先，文件作后备）。
_cv_abs_mode_p=$(rdf_num "$P/kb_cv_abs_mode" 2>/dev/null || true)
_cv_abs_mode_f=$(rdf_num "$BK/cv_abs_mode" 2>/dev/null || true)
_cv_abs_entry_p=$(rdf_num "$P/kb_cv_abs_entry_off" 2>/dev/null || true)
_cv_abs_entry_f=$(rdf_num "$BK/cv_abs_entry_off" 2>/dev/null || true)
_cv_abs_cv_p=$(rdf_num "$P/kb_cv_abs_cv_off" 2>/dev/null || true)
_cv_abs_cv_f=$(rdf_num "$BK/cv_abs_cv_off" 2>/dev/null || true)
_cv_abs_tc_p=$(rdf_num "$P/kb_cv_abs_tc_off" 2>/dev/null || true)
_cv_abs_tc_f=$(rdf_num "$BK/cv_abs_tc_off" 2>/dev/null || true)
_cv_abs_tcf_p=$(rdf_num "$P/kb_cv_abs_tc_full_off" 2>/dev/null || true)
_cv_abs_tcf_f=$(rdf_num "$BK/cv_abs_tc_full_off" 2>/dev/null || true)
_cv_abs_soc_p=$(rdf_num "$P/kb_cv_abs_soc" 2>/dev/null || true)
_cv_abs_soc_f=$(rdf_num "$BK/cv_abs_soc" 2>/dev/null || true)
_cv_state=$(ko_param_neg1 kb_cv_state)
_cv_target=$(ko_param_neg1 kb_cv_target_ma)
_pps_limits_p=$(rdf_num "$P/kb_pps_limits_ma" 2>/dev/null || true)
_pps_limits_f=$(rdf_num "$BK/pps_limits_ma" 2>/dev/null || true)
_fv_limits_p=$(rdf_num "$P/kb_fv_limits_mv" 2>/dev/null || true)
_fv_limits_f=$(rdf_num "$BK/fv_limits_mv" 2>/dev/null || true)
_kf_trip=$(ko_param_neg1 kb_ovp_trip_count)
_kf_iin=$(ko_param_neg1 kb_ufcs_iin_ma)
_kf_eff=$(ko_param_neg1 kb_ufcs_curr_eff_ma)
_kf_vcable=$(ko_param_neg1 kb_ufcs_voter_cable_max_ma)
_kf_vadapter=$(ko_param_neg1 kb_ufcs_voter_adapter_imax_ma)
_kf_vmax=$(ko_param_neg1 kb_ufcs_voter_max_ma)
_kf_vbase=$(ko_param_neg1 kb_ufcs_voter_base_max_ma)
_kf_client=$(param_str "$P/kb_ufcs_curr_client")
_kf_ctype=$(ko_param_neg1 kb_charge_type)
_kf_chgdis=$(ko_param_neg1 kb_chg_disable_eff)
_kf_mmivote=$(ko_param_neg1 kb_mmi_vote)
_kf_ppsdis=$(ko_param_neg1 kb_pps_disable_eff)
_kf_ufcsdis=$(ko_param_neg1 kb_ufcs_disable_eff)
_kf_voocdis=$(ko_param_neg1 kb_vooc_disable_eff)
_kf_ppslist=$(param_str "$P/kb_pps_pdo_list")
_kf_ufcslist=$(param_str "$P/kb_ufcs_pdo_list")
# 升流等待周期：配置文件值，缺失/非法/越界 -> 4（service.sh 同款默认）。
_ciw=$(rdf_num "$BK/curr_inc_wait_cycles" 2>/dev/null || true)
case "$_ciw" in ''|*[!0-9]*) _ciw=4;; esac
[ "$_ciw" -gt 10 ] 2>/dev/null && _ciw=4
# 升流电压门控：配置文件值，缺失/非法 -> 默认值
# （3800/4250/94，与 service.sh 同款）；0 = 关该门。
_rgw=$(rdf_num "$BK/rise_wait_mv" 2>/dev/null || true)
case "$_rgw" in ''|*[!0-9]*) _rgw=3800;; esac
_rgq=$(rdf_num "$BK/rise_quickstep_mv" 2>/dev/null || true)
case "$_rgq" in ''|*[!0-9]*) _rgq=4250;; esac
_rgc=$(rdf_num "$BK/rise_con_soc" 2>/dev/null || true)
case "$_rgc" in ''|*[!0-9]*) _rgc=94;; esac
# phonecfg14 协议偏好/抬流（控制类：ko 参数 + 配置文件，param 优先）。
_p14_pref_p=$(rdf_num "$P/kb_proto_pref_vooc" 2>/dev/null || true)
_p14_pref_f=$(rdf_num "$BK/proto_pref_vooc" 2>/dev/null || true)
_p14_pref=0; [ -n "$_p14_pref_f" ] && _p14_pref="$_p14_pref_f"; [ -n "$_p14_pref_p" ] && _p14_pref="$_p14_pref_p"
case "$_p14_pref" in 0|1) : ;; *) _p14_pref=0 ;; esac
_p14_cap_p=$(rdf_num "$P/kb_proto_ufcs_cap_mw" 2>/dev/null || true)
_p14_cap_f=$(rdf_num "$BK/proto_ufcs_cap_mw" 2>/dev/null || true)
_p14_cap=65000; [ -n "$_p14_cap_f" ] && _p14_cap="$_p14_cap_f"; [ -n "$_p14_cap_p" ] && _p14_cap="$_p14_cap_p"
case "$_p14_cap" in ''|*[!0-9]*) _p14_cap=65000 ;; esac
_p14_ovr_p=$(rdf_num "$P/kb_curr_override" 2>/dev/null || true)
_p14_ovr_f=$(rdf_num "$BK/curr_override" 2>/dev/null || true)
_p14_ovr=0; [ -n "$_p14_ovr_f" ] && _p14_ovr="$_p14_ovr_f"; [ -n "$_p14_ovr_p" ] && _p14_ovr="$_p14_ovr_p"
case "$_p14_ovr" in 0|1) : ;; *) _p14_ovr=0 ;; esac
_p14_oma_p=$(rdf_num "$P/kb_curr_override_ma" 2>/dev/null || true)
_p14_oma_f=$(rdf_num "$BK/curr_override_ma" 2>/dev/null || true)
_p14_oma=0; [ -n "$_p14_oma_f" ] && _p14_oma="$_p14_oma_f"; [ -n "$_p14_oma_p" ] && _p14_oma="$_p14_oma_p"
case "$_p14_oma" in ''|*[!0-9]*) _p14_oma=0 ;; esac
_p14_avail=0; [ -e "$P/kb_proto_pref_vooc" ] && _p14_avail=1
# 充电器复位：ko 参数（-1/缺失 -> null）+ 配置文件（缺失时取默认值
# max=2/delay=180s；max=0 关闭全部复位——自动与手动都不可用）。
_chgmax_p=$(rdf_num "$P/kb_chg_reset_max" 2>/dev/null || true)
[ "$_chgmax_p" = "-1" ] && _chgmax_p=""
_chgdelay_p=$(rdf_num "$P/kb_chg_reset_delay" 2>/dev/null || true)
[ "$_chgdelay_p" = "-1" ] && _chgdelay_p=""
_chgcount_p=$(rdf_num "$P/kb_chg_reset_count" 2>/dev/null || true)
[ "$_chgcount_p" = "-1" ] && _chgcount_p=""
_chgnow_avail=0; [ -e "$P/kb_chg_reset_now" ] && _chgnow_avail=1
_chgmax_f=$(rdf_num "$BK/chg_reset_max" 2>/dev/null || true)
case "$_chgmax_f" in ''|*[!0-9]*) _chgmax_f=2;; esac
[ "$_chgmax_f" -gt 10 ] 2>/dev/null && _chgmax_f=2
_chgdelay_f=$(rdf_num "$BK/chg_reset_delay" 2>/dev/null || true)
case "$_chgdelay_f" in ''|*[!0-9]*) _chgdelay_f=180;; esac
[ "$_chgdelay_f" -gt 300 ] 2>/dev/null && _chgdelay_f=180
# 自动复位：开关缺失/非法时默认 1（开）；本次会话已自动复位
# 次数缺失/非法时默认 0；上次自动复位记录格式见 service.sh
# kb_chg_auto_reset_tick（<epoch> <trigger> <proto> ibat=<mA> soc=<pct>
# vbus=<mV> <n> <count> <max>），缺失/非法时 auto_last 为 null。
_chgauto_f=$(rdf_num "$BK/chg_auto_reset" 2>/dev/null || true)
case "$_chgauto_f" in 0|1) : ;; *) _chgauto_f=1 ;; esac
_chgauto_session=$(rdf_num "$BK/chg_auto_reset_session_count" 2>/dev/null || true)
case "$_chgauto_session" in ''|*[!0-9]*) _chgauto_session=0;; esac
_chgauto_last_json="null"
if [ -f "$BK/chg_auto_reset_last" ]; then
read _al_time _al_trigger _al_proto _al_ibat_f _al_soc_f _al_vbus_f _al_n _al_count _al_max < "$BK/chg_auto_reset_last" 2>/dev/null
# 文件值带单位后缀（ibat=80mA soc=60% vbus=9000mV，ibat 已取绝对值）；
# 逐字段校验，任一非法 -> null（不显示假记录）。第 n 次的分母是每会话
# 上限 2（固定），不是文件里的 ko max。
_al_ibat=${_al_ibat_f#ibat=}; _al_ibat=${_al_ibat%mA}
_al_soc=${_al_soc_f#soc=}; _al_soc=${_al_soc%\%}
_al_vbus=${_al_vbus_f#vbus=}; _al_vbus=${_al_vbus%mV}
_al_ok=1
case "$_al_time" in ''|*[!0-9]*) _al_ok=0 ;; esac
case "$_al_ibat" in ''|*[!0-9]*) _al_ok=0 ;; esac
case "$_al_soc" in ''|*[!0-9]*) _al_ok=0 ;; esac
case "$_al_vbus" in ''|*[!0-9]*) _al_ok=0 ;; esac
case "$_al_n" in ''|*[!0-9]*) _al_ok=0 ;; esac
case "$_al_count" in ''|*[!0-9]*) _al_ok=0 ;; esac
case "$_al_max" in ''|*[!0-9]*) _al_ok=0 ;; esac
case "$_al_trigger" in T1|T2) ;; *) _al_ok=0 ;; esac
[ -n "$_al_proto" ] || _al_ok=0
if [ "$_al_ok" = "1" ]; then
_al_reason="$_al_proto ibat=${_al_ibat}mA soc=${_al_soc}% vbus=${_al_vbus}mV 第${_al_n}/2次"
_chgauto_last_json=$(printf '{"trigger":%s,"time":%s,"reason":%s}' "$(jstr "$_al_trigger")" "$(jnum "$_al_time")" "$(jstr "$_al_reason")")
fi
fi
# 适配器 ko 参数：-1 = 未知 -> null；0 对这些量无意义 -> null。
# 厂商分类只有 ko 能做（SID/VID 对照表在 ko 里）：读 ko 参数
# kb_adapter_vendor（若 ko 提供；值只接受 "官方 OPLUS"/"第三方"，
# 其余一律 null，绝不编品牌名），无此参数时 vendor 为 null。
_emark=$(ko_param_pos kb_ufcs_emark_ma)
_line_res=$(ko_param_pos kb_ufcs_line_res_mohm)
_ufcs_vid=$(ko_param_pos kb_ufcs_vid)
_ufcs_pdo_v=$(ko_param_pos kb_ufcs_pdo_vol_mv)
_ufcs_pdo_c=$(ko_param_pos kb_ufcs_pdo_curr_ma)
_pps_pdo_v=$(ko_param_pos kb_pps_pdo_vol_mv)
_pps_pdo_c=$(ko_param_pos kb_pps_pdo_curr_ma)
# 厂商分类见 adapter_vendor（与 status-fast 共用同一份）。
adapter_vendor
# 附加开关状态：配置文件值，缺失时取默认值（plc_ignore 0 /
# liquid 0 / curr_convergence 1 / cable_override 0（ui10：ko 在线时以实时参数为准）/ curve_vote 0 /
# curve_interp 0 / real_soc 1（no_real_soc 标记存在为 0）/
# official_full_mode 1）。
_plcig_f=$(rdf_num "$BK/plc_ignore" 2>/dev/null || true)
case "$_plcig_f" in 0|1) : ;; *) _plcig_f=0 ;; esac
_liq_f=$(rdf_num "$BK/liquid_mitigation" 2>/dev/null || true)
case "$_liq_f" in 0|1) : ;; *) _liq_f=0 ;; esac
_moist_node=$(moisture_node 2>/dev/null || true)
_liq_avail=0; [ -n "$_moist_node" ] && _liq_avail=1
_moist_en=""; _moist_st=""
if [ -n "$_moist_node" ]; then
_moist_en=$(rdf_num "$_moist_node" 2>/dev/null || true)
_moist_st=$(rdf_num "${_moist_node%_en}_status" 2>/dev/null || true)
fi
_conv_f=$(rdf_num "$BK/curr_convergence" 2>/dev/null || true)
case "$_conv_f" in 0|1) : ;; *) _conv_f=1 ;; esac
_cable_f=$(rdf_num "$BK/cable_override" 2>/dev/null || true)
case "$_cable_f" in 0|1) : ;; *) _cable_f=0 ;; esac
# ui10：cable_override 显示以 ko 实时参数为准（param 优先、文件
# 作后备，与本文件 CV 参数同款）。旧实现只读配置文件且缺失默
# 认 0，而 service.sh 开机重放对缺失配置默认开启（v1.7 用户
# 指令），没点过这个开关的机器页面恒显示未开启、实时参数却
# 是 1（ui4 起多次在机抓到）。setter 恒同时写文件 + 参数，
# 两者只在这种缺省分歧下不一致，读实时值即对齐；ko 未加载
# 时参数读不到，自动回退文件值。
_cable_p=$(rdf_num "$P/kb_cable_override" 2>/dev/null || true)
case "$_cable_p" in 0|1) _cable_f=$_cable_p ;; esac
_curve_f=$(rdf_num "$BK/curve_vote" 2>/dev/null || true)
case "$_curve_f" in 0|1) : ;; *) _curve_f=0 ;; esac
_curvei_f=$(rdf_num "$BK/curve_interp" 2>/dev/null || true)
case "$_curvei_f" in 0|1) : ;; *) _curvei_f=0 ;; esac
_realsoc_f=1
[ -f "$BK/no_real_soc" ] && _realsoc_f=0
_ofm_f=$(rdf_num "$BK/official_full_mode" 2>/dev/null || true)
case "$_ofm_f" in 0|1) : ;; *) _ofm_f=1 ;; esac
_ufcsmax_p=$(rdf_num "$P/kb_ufcs_max_ma" 2>/dev/null || true)
_ufcsmax_f=$(rdf_num "$BK/ufcs_max_ma" 2>/dev/null || true)
_ufcsmax_o=$(rdf_num "$P/kb_ufcs_max_orig" 2>/dev/null || true)
[ "$_ufcsmax_o" = "-1" ] && _ufcsmax_o=""
# UFCS 电流下限（STEP_VOTER 周期重投）：ko 参数 + 配置文件状态。
_ufcsstep_p=$(rdf_num "$P/kb_ufcs_step_ma" 2>/dev/null || true)
_ufcsstep_f=$(rdf_num "$BK/ufcs_step_ma" 2>/dev/null || true)
_fast_p=$(rdf_num "$P/kb_fast_max_ma" 2>/dev/null || true)
_fast_f=$(rdf_num "$BK/curr_fast_max_ma" 2>/dev/null || true)
_pps_p=$(rdf_num "$P/kb_pps_max_ma" 2>/dev/null || true)
_pps_f=$(rdf_num "$BK/curr_pps_max_ma" 2>/dev/null || true)
_capp=$(rdf_num "$P/kb_curr_apply" 2>/dev/null || true)
_fv_p=$(rdf_num "$P/kb_fv_mv" 2>/dev/null || true)
_fv_f=$(rdf_num "$BK/fv_mv" 2>/dev/null || true)
_fvapp=$(rdf_num "$P/kb_fv_apply" 2>/dev/null || true)
# 满充电压参考值：v6.2 起优先用 DT 探测缓存（log.sh 的
# kb_fv_spec_fv，service.sh 开机探测落 $BK/fv_spec_mv）；无合
# 法缓存时回退 kb_fv_ref_mv（v1.7 起双机同为 4570，X8U 取
# opbatt batt_control 实值、Ace 按原厂 FV 推导，依据分列见
# log.sh），未知内核再回退 4570（与桩一致）。电流上限参考值
# 按机型（kb_fast_ref_mv；X8U 13700，Ace 8000）。
_fv_ref=$(kb_fv_spec_fv 2>/dev/null || kb_fv_ref_mv 2>/dev/null || echo 4570)
# ui20 (READPATH F7): fv_ref 来源标注——DT 探测缓存命中为 dt（原厂
# 规格口径，X8U 实测 4500）；回退链（kb_fv_ref_mv 4570）是模块的端
# 电压口径，与 kb_httpd 的 fv_ref_src 同值同义，页面据此区分标注。
if _sfv=$(kb_fv_spec_fv 2>/dev/null) && [ -n "$_sfv" ]; then _fv_ref_src=dt; else _fv_ref_src=fallback; fi
_fast_ref=$(kb_fast_ref_ma 2>/dev/null || echo 8000)
_ver=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -1 | tr -d '[:space:]')
_vcode=$(sed -n 's/^versionCode=//p' "$MODDIR/module.prop" 2>/dev/null | head -1 | tr -d '[:space:]')

_mode=unloaded
if [ "$_loaded" = 1 ]; then
if [ -f "$BK/skip" ]; then _mode=factory; else _mode=decoupled; fi
fi

_tfile=$(rdf_num "$BK/target_mv" 2>/dev/null || true)
# 目标下限按机型（log.sh 的 kb_default_target_mv；X8U 2800 / Ace 2700），
# 前端据此设滑块下限；未知内核回退 2800（与 set-target 的回退一致）。
_min_mv=$(kb_default_target_mv 2>/dev/null || echo 2800)
_ptarget=$(rdf_num "$P/uv_target_mv" 2>/dev/null || true)
_pterm=$(rdf_num "$P/uv_term_mv" 2>/dev/null || true)
_vs=${_ptarget:-$_tfile}
_derived=""
[ -n "$_vs" ] && _derived=$(derive_term "$_vs" 2>/dev/null || true)
_adsp=$(read_adsp 2>/dev/null || true)
_state=$(rdf_num "$BK/adsp_state" 2>/dev/null || true)
_orig=$(rdf_num "$BK/adsp_orig.txt" 2>/dev/null || true)
_dt=$(uv_dt_orig 2>/dev/null || true)
_vbat=$(rd_num "class/oplus_chg/battery/vbat_uv" || true)
_election=$(kb_election_mv 2>/dev/null || true)

_status=$(rd "class/power_supply/battery/status" || true)
_ui_soc=$(rd_num "class/power_supply/battery/capacity" || true)
_chip_soc=$(rd_num "class/oplus_chg/battery/chip_soc" || true)
_volt_uv=$(rd_num "class/power_supply/battery/voltage_now" || true)
_vbat_mv=""; [ -n "$_volt_uv" ] && _vbat_mv=$((_volt_uv / 1000))
_ibat=$(rd_num "class/power_supply/battery/ibat_ma" || true)
[ -z "$_ibat" ] && _ibat=$(rd_num "class/power_supply/battery/current_now" || true)
_power=""
# 实时功率在电芯数确定后算（见下 _battnum 处）：vbat 是单芯电压。
_temp_decic=$(rd_num "class/power_supply/battery/temp" || true)
_temp_c=$(fmt1 "$_temp_decic" 2>/dev/null || true)
_fcc=$(rd_num "class/oplus_chg/battery/battery_fcc" || true)
_rm=$(rd_num "class/oplus_chg/battery/battery_rm" || true)
_cc=$(rd_num "class/oplus_chg/battery/battery_cc" || true)
_btype=$(rd "class/oplus_chg/battery/battery_type" || true)
_manu=$(rd "class/oplus_chg/battery/battery_manu_date" || true)
_sn=$(rd "class/oplus_chg/battery/battery_sn" || true)
# ui17：原厂链在本机恒空时回退 ko 直读的参数（ko 从电量计 MANU_INFO 块读）
[ -n "$_sn" ] || _sn=$(rd "module/k_battle/parameters/batt_sn" || true)
_icsn=$(rd "class/oplus_chg/battery/batt_ic_sn" || true)
_soh=$(rd_num "class/oplus_chg/battery/battery_soh" || true)
_chg_type=$(rd "class/power_supply/battery/charge_type" || true)

# 预计充满 + 锁容：
# eta_min：线性估算，(fcc-rm)*60/|ibat|，只在充电时有意义。
# 注意本驱动 ibat 充电时为负（power_supply 约定：current_now/ibat_ma
# 充电为负、放电为正，见 stage 的取绝对值与 Battery-Test 的 I_mA_ABS），
# 故取绝对值当充电电流。充电与否以 status 节点为准（驱动的权威状态；
# 只看电流符号会在刚拔线、status 已翻为 Discharging 而电流未回落的
# 瞬间误算出 ETA）。非充电 / 电流为 0 / fcc 无效时为 null。
# design_cap：先读 design_capacity 节点，无节点时回退
# （log.sh kb_design_cap_mah：同款节点优先，缺失回退 6100）；都无时 null。
# locked = max(design-fcc, 0)，百分比 1 位小数；design/fcc 任一
# 缺失时 null，绝不编造。
_design_cap=$(rd_num "class/oplus_chg/battery/design_capacity" 2>/dev/null || true)
[ -z "$_design_cap" ] && _design_cap=$(kb_design_cap_mah 2>/dev/null || true)
_eta_min=""; _locked_mah=""; _locked_pct=""
if [ -n "$_fcc" ] && [ "$_fcc" -gt 0 ] 2>/dev/null; then
if [ -n "$_design_cap" ] && [ "$_design_cap" -gt 0 ] 2>/dev/null; then
_lk=$((_design_cap - _fcc))
[ "$_lk" -lt 0 ] 2>/dev/null && _lk=0
_locked_mah="$_lk"
_lp10=$((_lk * 1000 / _design_cap))
_locked_pct="$((_lp10 / 10)).$((_lp10 % 10))"
fi
fi
if [ "$_status" = "Charging" ] && [ -n "$_fcc" ] && [ "$_fcc" -gt 0 ] 2>/dev/null \
&& [ -n "$_rm" ] && [ "$_rm" -ge 0 ] 2>/dev/null && [ -n "$_ibat" ]; then
_ai=${_ibat#-}
if [ "$_ai" -gt 0 ] 2>/dev/null; then
_rem=$((_fcc - _rm))
[ "$_rem" -lt 0 ] 2>/dev/null && _rem=0
_eta_min=$((_rem * 60 / _ai))
fi
fi

# driver log 校验 + 派生（壳温、FV、thermal_level、adapter_id、
# batt_full）：见 log_trusted_info（全量与 status-fast 共用同一份）。
log_trusted_info
_shell_c=$(fmt1 "$_shell_decic" 2>/dev/null || true)

# 电芯：bcc_parms 字段顺序由 X8U dmesg 的 BCC 行确认（见 batt_telemetry.sh）：
# f7 voltage_cell1，f12 voltage_cell2，f4/f5 qmax_1/qmax_2。
# 只采信 2500–5000 mV 内的值（0 = 该机不报 -> null；Ace 单芯即如此）。
# qmax_1/qmax_2 只采信 >0 的值；合计 = 两者之和，两者皆无时退回
# battery_qmax 节点（>0 才采信），否则 null。
_cell1=""; _cell2=""; _cdiff=""; _qmax1=""; _qmax2=""; _qtotal=""
_bcc=$(rd "class/oplus_chg/battery/bcc_parms" || true)
if [ -n "$_bcc" ]; then
_c1=$(printf '%s' "$_bcc" | cut -d, -f7)
_c2=$(printf '%s' "$_bcc" | cut -d, -f12)
_t1=${_c1#-}; case "$_t1" in ''|*[!0-9]*) _c1="";; esac
_t2=${_c2#-}; case "$_t2" in ''|*[!0-9]*) _c2="";; esac
if [ -n "$_c1" ] && [ "$_c1" -ge 2500 ] 2>/dev/null && [ "$_c1" -le 5000 ] 2>/dev/null; then _cell1="$_c1"; fi
if [ -n "$_c2" ] && [ "$_c2" -ge 2500 ] 2>/dev/null && [ "$_c2" -le 5000 ] 2>/dev/null; then _cell2="$_c2"; fi
if [ -n "$_cell1" ] && [ -n "$_cell2" ]; then
_d=$((_cell1 - _cell2)); case "$_d" in -*) _d=${_d#-};; esac
_cdiff="$_d"
fi
_q1=$(printf '%s' "$_bcc" | cut -d, -f4)
_q2=$(printf '%s' "$_bcc" | cut -d, -f5)
case "$_q1" in ''|*[!0-9]*) _q1="";; esac
case "$_q2" in ''|*[!0-9]*) _q2="";; esac
[ -n "$_q1" ] && [ "$_q1" -gt 0 ] 2>/dev/null && _qmax1="$_q1"
[ -n "$_q2" ] && [ "$_q2" -gt 0 ] 2>/dev/null && _qmax2="$_q2"
fi
_bqmax=$(rd_num "class/oplus_chg/battery/battery_qmax" || true)
if [ -n "$_qmax1" ] && [ -n "$_qmax2" ]; then
_qtotal=$((_qmax1 + _qmax2))
elif [ -n "$_bqmax" ] && [ "$_bqmax" -gt 0 ] 2>/dev/null; then
_qtotal="$_bqmax"
fi
# 电芯数（batt_num 字段）：双电芯（cell2 存在）为 2，否则 1。
_battnum=1
[ -n "$_cell2" ] && _battnum=2
# 实时功率：vbat_mv 是单芯电压，双电芯总压 = 单芯 ×2（X8U），
# 单芯 ×1（Ace）。旧算法漏乘电芯数，双电芯功率只显示一半。
if [ -n "$_vbat_mv" ] && [ -n "$_ibat" ]; then _power=$((_vbat_mv * _ibat * _battnum / 1000)); fi
# 深放电支持（deep_support 字段）：DT 里有 ddrc_strategy
# （uv_dt_orig 能算出原值）或已备份过原值（adsp_orig.txt 存在）
# 即支持；两者皆无为 0。
_deep=0
if [ -n "$_dt" ] || [ -f "$BK/adsp_orig.txt" ]; then _deep=1; fi

_usb_online=$(rd_num "class/power_supply/usb/online" || true)
_vbus_uv=$(rd_num "class/power_supply/usb/voltage_now" || true)
_vbus=""; [ -n "$_vbus_uv" ] && _vbus=$((_vbus_uv / 1000))
_ibus_ua=$(rd_num "class/power_supply/usb/current_now" || true)
_ibus=""; [ -n "$_ibus_ua" ] && _ibus=$((_ibus_ua / 1000))
_icl_ua=$(rd_num "class/power_supply/usb/input_current_limit" || true)
_icl=""; [ -n "$_icl_ua" ] && _icl=$((_icl_ua / 1000))
_usb_temp=$(rd_num "class/power_supply/usb/temp" || true)
# 0 = 传感器不汇报（无数据），不是 0°C：当作缺失，后端发 null，前端隐藏该 pill。
[ "$_usb_temp" = "0" ] && _usb_temp=""
_ptype=$(rd_num "class/oplus_chg/common/protocol_type" || true)
_vooc=$(rd_num "class/oplus_chg/battery/voocchg_ing" || true)
_pps=$(rd_num "class/oplus_chg/battery/ppschg_ing" || true)
_adapter=$(rd_num "class/oplus_chg/common/adapter_power" || true)
_plc=$(rd "class/oplus_chg/common/plc" || true)
# 旁路充电状态：plc 节点读回 "status=N"，解析出整数；节点缺失/
# 格式不对 -> null（前端隐藏该 pill，绝不猜含义）。
_plc_status=$(plc_parse "$_plc" 2>/dev/null || true)
_plc_avail=0; [ -e "$SYS/class/oplus_chg/common/plc" ] && _plc_avail=1
# CPA 功率（stock sysfs 节点 cpa_power，mW；缺失 -> null）。
_cpa=$(rd_num "class/oplus_chg/common/cpa_power" || true)
# 适配器实时功率：总线电压(mV) × 总线电流(mA) / 1000（mW）；任一缺失 -> null。
# 注意这是总线侧功率；电池侧功率见 battery.power_mw（电芯电压 × 电池电流）。
# 修复：原先是 vbus×ibus 原值（µW）却按 mW 标示，大 1000 倍。
_adapter_calc=""
if [ -n "$_vbus" ] && [ -n "$_ibus" ]; then _adapter_calc=$((_vbus * _ibus / 1000)); fi
# 协议判定：见 derive_protocol（全量与 status-fast 共用同一份）。
derive_protocol
# phonecfg17：VOOC/SVOOC 时 usb/current_now 不报真实总线电流（buck 被
# 旁路），vbus×ibus 塌到接近 0（实测 58W 充电只显示 0.1–2W）。总线功率
# 明显小于电池侧功率时，输出电流改用电池电流 |ibat|、实时功率
# （_adapter_calc）改用电池侧功率；与 kb_httpd 同一份逻辑，保持一致。
if [ "$_ptag" = "vooc" ] || [ "$_ptag" = "svooc" ]; then
if [ -n "$_power" ] && [ -n "$_ibat" ]; then
_batt_p=$_power; [ "$_batt_p" -lt 0 ] 2>/dev/null && _batt_p=$((-_batt_p))
_bus_p=0; [ -n "$_adapter_calc" ] && _bus_p=$_adapter_calc
if [ $((_bus_p * 2)) -lt "$_batt_p" ] 2>/dev/null; then
_ibus=$_ibat; [ "$_ibus" -lt 0 ] && _ibus=$((-_ibus))
_adapter_calc=$_batt_p
fi
fi
fi

# 充电温度墙：极限温控墙参考值，默认 55.0°C。
# 现阶段无温控后端（phase B 待做），此处为默认值而非实测/可配值。
_wall=55
# 峰值功率（最大/协议/电池，单位 W，整数）：
# 最大 = 适配器功率；协议 = 当前协议的电流上限×总线电压（未配上限
# 时用适配器功率，参数优先于配置文件）；电池 = 会话峰值，只有
# kb_httpd 守护进程维护（ui23 起），本 shell 副本无进程状态、
# ui25 起恒输出 null（旧版拿瞬时 |power| 冒充，已废）。
# ui23：adapter_power=0 是「未分类」而非 0 W 额定（原厂 id 表外
# 的头），与 kb_httpd 同口径——不作 power_max_w / 协议峰值回退，
# 两者皆无时输出 null 而非 0。
_pmaxw=""; if [ -n "$_adapter" ] && [ "$_adapter" -gt 0 ] 2>/dev/null; then _pmaxw=$((_adapter / 1000)); fi
_ppw="$_pmaxw"
_cap=""
if [ "$_proto" = "PPS" ] || [ "$_proto" = "PD_PPS" ]; then
if [ -n "$_pps_p" ]; then _cap="$_pps_p"; else _cap="$_pps_f"; fi
else
if [ -n "$_fast_p" ]; then _cap="$_fast_p"; else _cap="$_fast_f"; fi
fi
if [ -n "$_cap" ] && [ "$_cap" != "0" ] && [ -n "$_vbus" ]; then
# 修复：cap(mA)×vbus(mV)=µW，/1e6 才是 W；原先 /1000 得 mW，与
# 另两支（适配器/电池，均 W）不一致，大 1000 倍。
_est=$(( _cap * _vbus / 1000000 ))
# ui25：与 kb_httpd ui23 同口径补上坍缩守卫——估算为 0（未插电 /
# 协商初期 _vbus 读 0）时不得覆盖分类回退、更不得输出 0；旧版
# 无守卫，未插电时抓的一次 status 就能把协议峰值冻成 0。
[ "$_est" -gt 0 ] 2>/dev/null && _ppw="$_est"
fi
# ui25：电池峰值是会话峰值，只有 kb_httpd 守护进程有状态维护
# （ui23 起）；本 shell 副本无进程状态，旧实现拿瞬时 |power|
# 冒充峰值——未插电时抓的一次 status 会把 ~2 W 待机功率冻在
# 峰值行（页面快刷道不合并 peak 字段，冻住后整场不刷新）。
# 宁可输出 null（页面显示 —）也不报假峰值；守护进程可用时
# 页面优先读它，不受影响。
_pbw=""
# 充电阶段：见 derive_stage（全量与 status-fast 共用同一份）。
derive_stage

_counts=$(rd_num "class/oplus_chg/common/deep_dischg_counts" || true)
_skip=0; [ -f "$BK/skip" ] && _skip=1
_naw=0; [ -f "$BK/no_adsp_write" ] && _naw=1
_ltotal=$(log_total)
_ltail=$(tail_file_json "$UV_LOG" 30)
_ts=$(date +%s 2>/dev/null || echo 0)
_model=$(getprop ro.product.model 2>/dev/null || true)
_brand=$(getprop ro.product.brand 2>/dev/null || true)
_kernel=$(uname -r 2>/dev/null || true)
thermal_info
thermal_zones_json
_th_high_s=$(fmt1 "$_th_high_c" 2>/dev/null || true)
_th_batt_s=$(fmt1 "$_th_batt_c" 2>/dev/null || true)
_th_batt_fake_s=$(fmt1 "$_th_batt_fake_c" 2>/dev/null || true)
_th_real_batt_ps=$(fmt1 "$_th_real_batt_p" 2>/dev/null || true)
_th_shell_s=$(fmt1 "$_th_shell_c" 2>/dev/null || true)
_th_fake_s=$(fmt1 "$_th_fake_c" 2>/dev/null || true)
_th_fixed_s=$(fmt1 "$_th_fixed_c" 2>/dev/null || true)
_th_comfort_s=$(fmt1 "$_th_comfort_c" 2>/dev/null || true)

# 接口温度：usb_l/r 见 usb_iface_temps（与 status-fast 共用
# 同一份）；usb_btb = svooc_mos_btb_usr
# thermal zone（与 IIO usb_con_btb 通道同一物理传感器，DTBO 确认；用户
# 态可读的只有 zone，故用 zone 作该通道的读数来源）；batt_btb 读 ko
# 参数 kb_batt_btb_temp_ddeg（0.1°C，ko 暴露 stock IIO 通道
# batt_con_btb_chan；-1 = 未知 -> null，25°C stock 默认值也报 -1）；
# real_temp = 电量计温度
# （power_supply battery/temp 节点，即 gauge 温度；stock sysfs 没有单独
# 的电量计芯片温度节点，故与 temp_c 同源——热点温度就是电量计温度，
# 不是各区最高温（早先的 max-over-zones 猜测是错的，已纠正）。
usb_iface_temps
_usb_btb_m=$(zone_temp_by_type "svooc_mos_btb_usr" 2>/dev/null || true)
_usb_btb_c=""; _btb_decic=""
if [ -n "$_usb_btb_m" ]; then
_usb_btb_c=$(fmt1 $((_usb_btb_m / 100)) 2>/dev/null || true)
_btb_decic=$((_usb_btb_m / 100))
fi
_batt_btb_d=$(ko_param_pos kb_batt_btb_temp_ddeg)
_batt_btb_c=""; [ -n "$_batt_btb_d" ] && _batt_btb_c=$(fmt1 "$_batt_btb_d" 2>/dev/null || true)
_real_temp_c="$_temp_c"
# 限流原因派生：输入为电量计温度、BTB 温度、高温墙、cool_down。
derive_thermal_reason

printf '{"schema":"kbwebui/1","result":"ok","ts":%s,"valid_until":%s,' "$(jnum "$_ts")" "$(jnum "$((_ts + 15))")"
printf '"device":{"model":%s,"brand":%s,"kernel":%s},' "$(jstr "$_model")" "$(jstr "$_brand")" "$(jstr "$_kernel")"
printf '"version":%s,"version_code":%s,' "$(jstr "$_ver")" "$(jstr "$_vcode")"
printf '"ko":{"loaded":%s,"ko_file":%s,"ko_present":%s,"profile":%s,"resume_bypass":%s,"hooks_active":%s,"uv_apply":%s},' \
"$(jbool "$_loaded")" "$(jstr "$_ko_file")" "$(jbool "$_ko_present")" "$(jstr "$_profile")" \
"$(jnum "$_resume")" "$([ -n "$_hooks" ] && jbool "$_hooks" || printf 'null')" "$(jnum "$_apply")"
printf '"mode":%s,' "$(jstr "$_mode")"
printf '"target":{"target_mv":%s,"min_mv":%s,"param_target_mv":%s,"param_term_mv":%s,"derived_adsp_mv":%s,"vbat_uv":%s,"election_mv":%s,"adsp_read":%s,"adsp_state":%s,"adsp_orig":%s,"dt_orig":%s},' \
"$(jnum "$_tfile")" "$(jnum "$_min_mv")" "$(jnum "$_ptarget")" "$(jnum "$_pterm")" "$(jnum "$_derived")" \
"$(jnum "$_vbat")" "$(jnum "$_election")" "$(jnum "$_adsp")" "$(jnum "$_state")" "$(jnum "$_orig")" "$(jnum "$_dt")"
printf '"battery":{"status":%s,"ui_soc":%s,"chip_soc":%s,"vbat_mv":%s,"ibat_ma":%s,"power_mw":%s,"temp_c":%s,"fcc_mah":%s,"rm_mah":%s,"cycle_count":%s,"battery_type":%s,"battery_manu_date":%s,"battery_sn":%s,"batt_ic_sn":%s,"batt_soh":%s,"charge_type":%s,"shell_temp_c":%s,"fv_mv":%s,"log_trusted":%s,"eta_min":%s,"design_cap_mah":%s,"locked_cap_mah":%s,"locked_cap_pct":%s},' \
"$(jstr "$_status")" "$(jnum "$_ui_soc")" "$(jnum "$_chip_soc")" "$(jnum "$_vbat_mv")" \
"$(jnum "$_ibat")" "$(jnum "$_power")" "$(jdec "$_temp_c")" "$(jnum "$_fcc")" "$(jnum "$_rm")" "$(jnum "$_cc")" \
"$(jstr "$_btype")" "$(jstr "$_manu")" "$(jstr "$_sn")" "$(jstr "$_icsn")" "$(jnum "$_soh")" "$(jstr "$_chg_type")" "$(jdec "$_shell_c")" "$(jnum "$_fv_mv")" "$(jbool "$_log_trusted")" \
"$(jnum "$_eta_min")" "$(jnum "$_design_cap")" "$(jnum "$_locked_mah")" "$(jdec "$_locked_pct")"
printf '"cells":{"vbat1_mv":%s,"vbat2_mv":%s,"cell_diff_mv":%s,"qmax1_mah":%s,"qmax2_mah":%s,"qmax_total_mah":%s,"batt_num":%s},' \
"$(jnum "$_cell1")" "$(jnum "$_cell2")" "$(jnum "$_cdiff")" "$(jnum "$_qmax1")" "$(jnum "$_qmax2")" "$(jnum "$_qtotal")" "$(jnum "$_battnum")"
printf '"charger":{"usb_online":%s,"vbus_mv":%s,"ibus_ma":%s,"icl_ma":%s,"usb_temp_c":%s,"protocol_type":%s,"voocchg_ing":%s,"ppschg_ing":%s,"adapter_power":%s,"protocol":%s,"protocol_tag":%s,"plc_raw":%s,"thermal_level":%s,"adapter_id":%s,"power_max_w":%s,"temp_wall_c":%s,"peak_proto_w":%s,"peak_batt_w":%s,"stage":%s,"cpa_power":%s,"plc_status":%s,"thermal_reason":%s},' \
"$(jnum "$_usb_online")" "$(jnum "$_vbus")" "$(jnum "$_ibus")" "$(jnum "$_icl")" "$(jnum "$_usb_temp")" \
"$(jnum "$_ptype")" "$(jnum "$_vooc")" "$(jnum "$_pps")" "$(jnum "$_adapter")" "$(jstr "$_proto")" "$(jstr "$_ptag")" "$(jstr "$_plc")" \
"$(jnum "$_thermal_level")" "$(jnum "$_adapter_id")" "$(jnum "$_pmaxw")" "$(jnum "$_wall")" "$(jnum "$_ppw")" "$(jnum "$_pbw")" "$(jstr "$_stage")" \
"$(jnum "$_cpa")" "$(jnum "$_plc_status")" "$(jstr "$_thermal_reason")"
printf '"ddrc":{"deep_dischg_counts":%s,"shutdown_voltage_mv":%s,"deep_support":%s},' \
"$(jnum "$_counts")" "$(jnum "$_vbat")" "$(jnum "$_deep")"
printf '"power":{"ufcs_off_param":%s,"ufcs_off_file":%s,"svooc_off_param":%s,"svooc_off_file":%s,"fast_max_param":%s,"fast_max_file":%s,"pps_max_param":%s,"pps_max_file":%s,"curr_apply":%s,"fv_mv_param":%s,"fv_mv_file":%s,"fv_apply":%s,"fv_ref_mv":%s,"fv_ref_src":"%s","fast_ref_ma":%s,"ufcs_max_param":%s,"ufcs_max_file":%s,"ufcs_max_orig":%s,"ufcs_step_param":%s,"ufcs_step_file":%s,"pps_off_param":%s,"pps_off_file":%s,"cv_enabled":%s,"ovp_guard_param":%s,"ovp_guard_file":%s,"ovp_limit_param":%s,"ovp_limit_file":%s,"vooc_target_param":%s,"vooc_target_file":%s,"mmi_charging_param":%s,"mmi_charging_file":%s,"led_suppress_param":%s,"led_suppress_file":%s,"ufcs_ibus_over_param":%s,"ufcs_ibus_over_file":%s,"ufcs_ibat_over_param":%s,"ufcs_ibat_over_file":%s,"lcf_remove_param":%s,"lcf_remove_file":%s,"pps_step_param":%s,"pps_step_file":%s,"reserve_soc_zero_param":%s,"reserve_soc_zero_file":%s,"dec_cv_cc_param":%s,"dec_cv_cc_file":%s,"fake_vooc_check_off_param":%s,"fake_vooc_check_off_file":%s,"vooc_resend_param":%s,"vooc_resend_file":%s,"vooc_curve_boost_param":%s,"vooc_curve_boost_file":%s,"vooc_curve_max_param":%s,"vooc_curve_max_file":%s,"cv_ctrl_param":%s,"cv_ctrl_file":%s,"cv_thr_param":%s,"cv_thr_file":%s,"cv_max_param":%s,"cv_max_file":%s,"cv_trickle_param":%s,"cv_trickle_file":%s,"cv_abs_mode_param":%s,"cv_abs_mode_file":%s,"cv_abs_entry_param":%s,"cv_abs_entry_file":%s,"cv_abs_cv_param":%s,"cv_abs_cv_file":%s,"cv_abs_tc_param":%s,"cv_abs_tc_file":%s,"cv_abs_tcf_param":%s,"cv_abs_tcf_file":%s,"cv_abs_soc_param":%s,"cv_abs_soc_file":%s,"cv_state_param":%s,"cv_target_ma_param":%s,"pps_limits_param":%s,"pps_limits_file":%s,"fv_limits_param":%s,"fv_limits_file":%s},' \
"$(jnum "$_ufcs_p")" "$(jnum "$_ufcs_f")" "$(jnum "$_svooc_p")" "$(jnum "$_svooc_f")" "$(jnum "$_fast_p")" "$(jnum "$_fast_f")" \
"$(jnum "$_pps_p")" "$(jnum "$_pps_f")" "$(jnum "$_capp")" \
"$(jnum "$_fv_p")" "$(jnum "$_fv_f")" "$(jnum "$_fvapp")" "$(jnum "$_fv_ref")" "$_fv_ref_src" "$(jnum "$_fast_ref")" \
"$(jnum "$_ufcsmax_p")" "$(jnum "$_ufcsmax_f")" "$(jnum "$_ufcsmax_o")" \
"$(jnum "$_ufcsstep_p")" "$(jnum "$_ufcsstep_f")" \
"$(jnum "$_ppsoff_p")" "$(jnum "$_ppsoff_f")" "$(jnum "$_cv_en")" \
"$(jnum "$_ovp_guard_p")" "$(jnum "$_ovp_guard_f")" "$(jnum "$_ovp_limit_p")" "$(jnum "$_ovp_limit_f")" \
"$(jnum "$_vooc_tgt_p")" "$(jnum "$_vooc_tgt_f")" "$(jnum "$_mmi_p")" "$(jnum "$_mmi_f")" "$(jnum "$_led_p")" "$(jnum "$_led_f")" \
"$(jnum "$_ibus_over_p")" "$(jnum "$_ibus_over_f")" "$(jnum "$_ibat_over_p")" "$(jnum "$_ibat_over_f")" "$(jnum "$_lcf_p")" "$(jnum "$_lcf_f")" "$(jnum "$_pps_step_p")" "$(jnum "$_pps_step_f")" \
"$(jnum "$_rsv_p")" "$(jnum "$_rsv_f")" "$(jnum "$_dec_p")" "$(jnum "$_dec_f")" "$(jnum "$_fakevooc_p")" "$(jnum "$_fakevooc_f")" \
"$(jnum "$_vooc_resend_p")" "$(jnum "$_vooc_resend_f")" \
"$(jnum "$_vcurve_boost_p")" "$(jnum "$_vcurve_boost_f")" "$(jnum "$_vcurve_max_p")" "$(jnum "$_vcurve_max_f")" \
"$(jnum "$_cv_ctrl_p")" "$(jnum "$_cv_ctrl_f")" "$(jnum "$_cv_thr_p")" "$(jnum "$_cv_thr_f")" \
"$(jnum "$_cv_max_p")" "$(jnum "$_cv_max_f")" "$(jnum "$_cv_trickle_p")" "$(jnum "$_cv_trickle_f")" \
"$(jnum "$_cv_abs_mode_p")" "$(jnum "$_cv_abs_mode_f")" "$(jnum "$_cv_abs_entry_p")" "$(jnum "$_cv_abs_entry_f")" \
"$(jnum "$_cv_abs_cv_p")" "$(jnum "$_cv_abs_cv_f")" "$(jnum "$_cv_abs_tc_p")" "$(jnum "$_cv_abs_tc_f")" \
"$(jnum "$_cv_abs_tcf_p")" "$(jnum "$_cv_abs_tcf_f")" "$(jnum "$_cv_abs_soc_p")" "$(jnum "$_cv_abs_soc_f")" \
"$(jnum "$_cv_state")" "$(jnum "$_cv_target")" \
"$(jnum "$_pps_limits_p")" "$(jnum "$_pps_limits_f")" "$(jnum "$_fv_limits_p")" "$(jnum "$_fv_limits_f")"
printf '"thermal":{"spoof_on":%s,"high_c":%s,"aggr_on":%s,"fake_mode":%s,"fixed_c":%s,"bound":%s,"real_batt_c":%s,"real_shell_c":%s,"fake_c":%s,"watchdog_tripped":%s,"loop_alive":%s,"zones":%s,"comfort_on":%s,"comfort_c":%s,"limit_on":%s,"night_on":%s,"night_start":%s,"night_end":%s,"tbat_pin":%s,"tbat_pin_available":%s,"table_rw":%s,"table_rw_param":%s,"table_rw_file":%s,"table_state_param":%s,"remove_on":%s,"batt_spoof_on":%s,"batt_spoof_available":%s,"batt_fake_c":%s,"cooldown_locked":%s,"real_batt_param_c":%s,"tripped_param":%s,"thermal_override_file":%s},' \
"$(jbool "$_th_spoof")" "$(jdec "$_th_high_s")" \
"$(jbool "$_th_aggr")" "$(jnum "$_th_fake_mode")" "$(jdec "$_th_fixed_s")" "$(jbool "$_th_bound")" "$(jdec "$_th_batt_s")" \
"$(jdec "$_th_shell_s")" "$(jdec "$_th_fake_s")" "$(jbool "$_th_watchdog")" "$(jbool "$_th_loop")" "$_zones_json" \
"$(jbool "$_th_comfort_on")" "$(jdec "$_th_comfort_s")" "$(jbool "$_th_limit_on")" "$(jbool "$_th_night_on")" "$(jnum "$_th_night_start")" "$(jnum "$_th_night_end")" \
"$(jbool "$_th_tbat_pin")" "$(jbool "$_th_tbat_avail")" \
"$(jbool "$_th_table_rw")" "$(jnum "$_th_table_rw_p")" "$(jnum "$_th_table_rw_f")" "$(jnum "$_th_table_state")" \
"$(jbool "$_th_remove_on")" "$(jbool "$_th_batt_spoof_on")" "$(jbool "$_th_batt_spoof_avail")" "$(jdec "$_th_batt_fake_s")" "$(jbool "$_th_cd_locked")" "$(jdec "$_th_real_batt_ps")" "$(jbool "$_th_tripped_p")" "$(jnum "$_th_override_f")"
# 注：v6 双总开关状态不进 status——cmd_status 与 kb_httpd（C 端口）
# 有 shell==daemon 逐字段 parity 契约（test_kb_httpd），新字段须
# 两侧同改；本轮范围只动脚本与页面，故总开关状态走 profile-state
# 命令（WebUI 快捷模式卡专用），status 保持原样。
# 适配器详情：power_mw 与 charger.adapter_power 同源（驱动读回的
# 适配器功率）；power_calc_mw 为实时总线电压 × 总线电流；cpa_power 为
# stock sysfs 节点 cpa_power（无则 null）。vooc_sid/adapter_id 来自
# battery_log（驱动的 MMS 读数）。vendor 只有 ko 能分类（见上面注释）；
# emark/线阻/VID/PDO 来自 ko 参数，缺失或 -1 时为 null。
printf '"adapter":{"power_mw":%s,"power_calc_mw":%s,"cpa_power_mw":%s,"adapter_id":%s,"vooc_sid":%s,"vendor":%s,"ufcs_emark_ma":%s,"ufcs_line_res_mohm":%s,"ufcs_vid":%s,"ufcs_pdo_vol_mv":%s,"ufcs_pdo_curr_ma":%s,"pps_pdo_vol_mv":%s,"pps_pdo_curr_ma":%s},' \
"$(jnum "$_adapter")" "$(jnum "$_adapter_calc")" "$(jnum "$_cpa")" "$(jnum "$_adapter_id")" "$(jnum "$_vooc_sid")" "$(jstr "$_vendor")" \
"$(jnum "$_emark")" "$(jnum "$_line_res")" "$(jnum "$_ufcs_vid")" "$(jnum "$_ufcs_pdo_v")" "$(jnum "$_ufcs_pdo_c")" "$(jnum "$_pps_pdo_v")" "$(jnum "$_pps_pdo_c")"
# 接口温度：null = 该机没有读数来源（不显示）。batt_btb 读 ko
# 参数 kb_batt_btb_temp_ddeg（-1/缺失 -> null）。
printf '"temps":{"usb_l_c":%s,"usb_r_c":%s,"usb_btb_c":%s,"batt_btb_c":%s,"real_temp_c":%s},' \
"$(jdec "$_usb_l_c")" "$(jdec "$_usb_r_c")" "$(jdec "$_usb_btb_c")" "$(jdec "$_batt_btb_c")" "$(jdec "$_real_temp_c")"
# 充电器复位：max/delay 取配置文件值（缺失为默认值），max_param/
# delay_param/count 取 ko 参数（无则 null）；available = 能否触发一次
# 复位（kb_chg_reset_now 节点存在）。
printf '"chg_reset":{"max":%s,"delay_s":%s,"max_param":%s,"delay_param":%s,"count":%s,"available":%s,"auto_enabled":%s,"auto_session_count":%s,"auto_last":%s},' \
"$(jnum "$_chgmax_f")" "$(jnum "$_chgdelay_f")" "$(jnum "$_chgmax_p")" "$(jnum "$_chgdelay_p")" "$(jnum "$_chgcount_p")" "$(jbool "$_chgnow_avail")" "$(jnum "$_chgauto_f")" "$(jnum "$_chgauto_session")" "$_chgauto_last_json"
# 附加开关：plc_ignore/liquid_mitigation/curr_convergence/
# cable_override（ui10 起 ko 实时参数优先、文件后备）/curve_vote/official_full_mode 取配置文件值（缺失为默认值）；
# *_available 表示该开关在该机上是否有真实生效路径（附加开关为 UI+
# plumbing 但 effect=off：available 只表示“设置可保存”，不表示生效）；
# moisture_en/moisture_status 为进液检测节点当前读数（无节点时 null）。
printf '"switches":{"plc_ignore":%s,"plc_available":%s,"liquid_mitigation":%s,"liquid_available":%s,"moisture_en":%s,"moisture_status":%s,"curr_convergence":%s,"cable_override":%s,"curve_vote":%s,"curve_interp":%s,"real_soc":%s,"official_full_mode":%s,"curr_inc_wait_cycles":%s,"rise_wait_mv":%s,"rise_quickstep_mv":%s,"rise_con_soc":%s},' \
"$(jnum "$_plcig_f")" "$(jbool "$_plc_avail")" "$(jnum "$_liq_f")" "$(jbool "$_liq_avail")" "$(jnum "$_moist_en")" "$(jnum "$_moist_st")" "$(jnum "$_conv_f")" "$(jnum "$_cable_f")" "$(jnum "$_curve_f")" "$(jnum "$_curvei_f")" "$(jnum "$_realsoc_f")" "$(jnum "$_ofm_f")" "$(jnum "$_ciw")" "$(jnum "$_rgw")" "$(jnum "$_rgq")" "$(jnum "$_rgc")"
# phonecfg14 协议偏好/抬流（控制类 param+file 对 + 生效值；available =
# ko 已加载且带新参数，旧 ko 时前端隐藏）。
printf '"p14":{"proto_pref_vooc":%s,"proto_pref_param":%s,"proto_pref_file":%s,"proto_ufcs_cap_mw":%s,"proto_ufcs_cap_param":%s,"proto_ufcs_cap_file":%s,"curr_override":%s,"curr_override_param":%s,"curr_override_file":%s,"curr_override_ma":%s,"curr_override_ma_param":%s,"curr_override_ma_file":%s,"available":%s},' \
"$(jbool "$_p14_pref")" "$(jnum "$_p14_pref_p")" "$(jnum "$_p14_pref_f")" "$(jnum "$_p14_cap")" "$(jnum "$_p14_cap_p")" "$(jnum "$_p14_cap_f")" "$(jbool "$_p14_ovr")" "$(jnum "$_p14_ovr_p")" "$(jnum "$_p14_ovr_f")" "$(jnum "$_p14_oma")" "$(jnum "$_p14_oma_p")" "$(jnum "$_p14_oma_f")" "$(jbool "$_p14_avail")"
# 内核功能只读遥测（ko-features）：-1/空一律 null，前端显示“未知”/
# 隐藏，绝不显示 -1。ufcs_iin_ma 是总线侧输入电流（不是电池电流）。
printf '"ko_features":{"ovp_trip_count":%s,"ufcs_iin_ma":%s,"ufcs_curr_eff_ma":%s,"ufcs_voter_cable_max_ma":%s,"ufcs_voter_adapter_imax_ma":%s,"ufcs_voter_max_ma":%s,"ufcs_voter_base_max_ma":%s,"ufcs_curr_client":%s,"charge_type":%s,"chg_disable_eff":%s,"mmi_vote":%s,"pps_disable_eff":%s,"ufcs_disable_eff":%s,"vooc_disable_eff":%s,"pps_pdo_list":%s,"ufcs_pdo_list":%s},' \
"$(jnum "$_kf_trip")" "$(jnum "$_kf_iin")" "$(jnum "$_kf_eff")" "$(jnum "$_kf_vcable")" "$(jnum "$_kf_vadapter")" "$(jnum "$_kf_vmax")" "$(jnum "$_kf_vbase")" "$(jstr "$_kf_client")" \
"$(jnum "$_kf_ctype")" "$(jnum "$_kf_chgdis")" "$(jnum "$_kf_mmivote")" "$(jnum "$_kf_ppsdis")" "$(jnum "$_kf_ufcsdis")" "$(jnum "$_kf_voocdis")" \
"$(jstr "$_kf_ppslist")" "$(jstr "$_kf_ufcslist")"
# 电流收敛/官方充满保持运行状态（只读，service.sh 策略循环写状态文件；缺失 = 未启动/正常）。
_ccf_json=$(conv_state_json "$BK/curr_conv_fast")
_ccp_json=$(conv_state_json "$BK/curr_conv_pps")
_off_json=$(official_full_json)
printf '"policy_state":{"curr_conv_fast":%s,"curr_conv_pps":%s,"official_full":%s},' "$_ccf_json" "$_ccp_json" "$_off_json"
printf '"flags":{"skip":%s,"no_adsp_write":%s},' \
"$(jbool "$_skip")" "$(jbool "$_naw")"
printf '"log":{"total":%s,"tail":%s}}\n' "$(jnum "$_ltotal")" "$_ltail"
}

# status-fast：轻量实时快照（快/慢分离的快路）。
# 只读 live 字段（约 31 个文件读，实测见 tests/test_8point.sh：
# 原 19 个 + adapter 10 个（adapter_power/cpa_power/vendor/7 个 ko
# 参数）+ usb 接口电压 2 个），无 thermal zone 枚举、无日志尾、无
# 配置文件、无 bcc_parms、无 sn/manu_date、无 QMAX；ko 参数只读
# adapter/temps 所需的 8 个（vendor + emark/线阻/VID/4 个 PDO），
# 不读其他 ko 参数；全量 status 一次约数百个文件读 + dmesg +
# /proc 扫描 + 日志尾，是卡顿主因。供前端每 1s 刷新 hero/实时 pill，
# 其余字段仍走全量 status（POLL_MS 选择器控制）。
# shell_temp/fv 复用 log_trusted_info（表头+交叉校验，绝不跳过）；
# protocol/stage 复用 derive_protocol/derive_stage（与全量同一份逻辑）。
# real_shell_c：读 $BK/.webui_shell_zone 缓存（thermal_info 在全量
# status 里维护）；type 校验防跨启动编号变化，对不上 -> null；已绑定
# 时 zone temp 读回的是伪装值，改读 thermal_real_shell_c（与
# thermal_info 同款）。
cmd_status_fast() {
_status=$(rd "class/power_supply/battery/status" || true)
_ui_soc=$(rd_num "class/power_supply/battery/capacity" || true)
_chip_soc=$(rd_num "class/oplus_chg/battery/chip_soc" || true)
_volt_uv=$(rd_num "class/power_supply/battery/voltage_now" || true)
_vbat_mv=""; [ -n "$_volt_uv" ] && _vbat_mv=$((_volt_uv / 1000))
_ibat=$(rd_num "class/power_supply/battery/ibat_ma" || true)
[ -z "$_ibat" ] && _ibat=$(rd_num "class/power_supply/battery/current_now" || true)
_temp_decic=$(rd_num "class/power_supply/battery/temp" || true)
_temp_c=$(fmt1 "$_temp_decic" 2>/dev/null || true)
_chg_type=$(rd "class/power_supply/battery/charge_type" || true)
_rm=$(rd_num "class/oplus_chg/battery/battery_rm" || true)
# log 校验（shell_temp/fv/batt_full 均须可信才用；_vbat_mv/_chip_soc/_rm 已读）。
log_trusted_info
_shell_c=$(fmt1 "$_shell_decic" 2>/dev/null || true)
_vooc=$(rd_num "class/oplus_chg/battery/voocchg_ing" || true)
_pps=$(rd_num "class/oplus_chg/battery/ppschg_ing" || true)
_ptype=$(rd_num "class/oplus_chg/common/protocol_type" || true)
_vbus_uv=$(rd_num "class/power_supply/usb/voltage_now" || true)
_vbus=""; [ -n "$_vbus_uv" ] && _vbus=$((_vbus_uv / 1000))
derive_protocol
derive_stage
_ibus_ua=$(rd_num "class/power_supply/usb/current_now" || true)
_ibus=""; [ -n "$_ibus_ua" ] && _ibus=$((_ibus_ua / 1000))
# usb_online：历史采样用（判断充/放电周期开合）；缺失 -> null。
_usb_online=$(rd_num "class/power_supply/usb/online" || true)
# 适配器 + 接口温度（快路新增）：与全量 status 同一份对象、
# 同一份读法（adapter_id/vooc_sid 来自上面已跑的 log_trusted_info，
# 0 个新增读数；power_calc 由已读的 vbus×ibus 算，0 个新增读数；
# vendor 见 adapter_vendor，emark/线阻/VID/PDO 见 ko_param_pos，
# 各 1 个 ko 参数读；batt_btb 见 ko 参数 kb_batt_btb_temp_ddeg，
# 1 个 ko 参数读；usb_l/r 见 usb_iface_temps，各 1 个 sysfs 读）。
# 故意不读 usb_btb：它要 zone_temp_by_type 枚举全部 thermal zone
# （约 100 个读），快路读不起——快路里它恒为 null，前端保留全量值。
# real_temp 与 temp_c 同源（已读），0 个新增读数。
_adapter=$(rd_num "class/oplus_chg/common/adapter_power" || true)
# 与全量同公式，mV×mA/1000 才是 mW（原先是 µW 原值）。
_adapter_calc=""
if [ -n "$_vbus" ] && [ -n "$_ibus" ]; then _adapter_calc=$((_vbus * _ibus / 1000)); fi
_cpa=$(rd_num "class/oplus_chg/common/cpa_power" || true)
_emark=$(ko_param_pos kb_ufcs_emark_ma)
_line_res=$(ko_param_pos kb_ufcs_line_res_mohm)
_ufcs_vid=$(ko_param_pos kb_ufcs_vid)
_ufcs_pdo_v=$(ko_param_pos kb_ufcs_pdo_vol_mv)
_ufcs_pdo_c=$(ko_param_pos kb_ufcs_pdo_curr_ma)
_pps_pdo_v=$(ko_param_pos kb_pps_pdo_vol_mv)
_pps_pdo_c=$(ko_param_pos kb_pps_pdo_curr_ma)
_batt_btb_d=$(ko_param_pos kb_batt_btb_temp_ddeg)
_batt_btb_c=""; [ -n "$_batt_btb_d" ] && _batt_btb_c=$(fmt1 "$_batt_btb_d" 2>/dev/null || true)
adapter_vendor
usb_iface_temps
# 功率 = vbat×ibat×batt_num；batt_num 走机型函数（log.sh
# kb_batt_num：X8U 2 / Ace 1），不读 bcc_parms；未知内核回退 1。
_battnum=$(kb_batt_num 2>/dev/null || echo 1)
_power=""
if [ -n "$_vbat_mv" ] && [ -n "$_ibat" ]; then _power=$((_vbat_mv * _ibat * _battnum / 1000)); fi
# phonecfg17：与全量 status 同一份 SVOOC 电流回退（见 cmd_status 处
# 注释）：协议为 VOOC/SVOOC 且总线功率明显小于电池侧功率时，输出
# 电流改用 |ibat|、实时功率改用电池侧功率。与 kb_httpd 保持一致。
if [ "$_ptag" = "vooc" ] || [ "$_ptag" = "svooc" ]; then
if [ -n "$_power" ] && [ -n "$_ibat" ]; then
_batt_p=$_power; [ "$_batt_p" -lt 0 ] 2>/dev/null && _batt_p=$((-_batt_p))
_bus_p=0; [ -n "$_adapter_calc" ] && _bus_p=$_adapter_calc
if [ $((_bus_p * 2)) -lt "$_batt_p" ] 2>/dev/null; then
_ibus=$_ibat; [ "$_ibus" -lt 0 ] && _ibus=$((-_ibus))
_adapter_calc=$_batt_p
fi
fi
fi
# 温控 live 值：spoof 开关 + 伪装温度（仅伪装开时读）+ 真实壳温
# （缓存 zone，type 校验；已绑定时读 thermal_real_shell_c）。
# real_batt_c 与 temp_c 同源（电池 temp 节点）。
# phonecfg14：电池伪装开时 temp 节点是伪值，real_batt_c 改用 ko 的
# IC 直读真温（kb_real_batt_temp，1 个参数读，与 batt_btb 同款）；
# ko 无效时 real_batt_c 为 null，temp_c 仍显示节点值（伪装值本身）。
_th_spoof=0
_sp=$(rdf_num "$BK/thermal_spoof_on" 2>/dev/null || true)
[ "$_sp" = "1" ] && _th_spoof=1
_bsp=$(rdf_num "$BK/batt_temp_spoof_on" 2>/dev/null || true)
_bspn=$(rdf_num "$SYS/module/oplus_chg_v2/parameters/gauge_dbg_tbat" 2>/dev/null || true)
case "$_bspn" in
    0) _bsp=0 ;;
    ''|*[!0-9-]*) : ;;
    *) _bsp=1 ;;
esac
_rbt=$(rdf_num "$P/kb_real_batt_temp" 2>/dev/null || true)
case "$_rbt" in ''|*[!0-9-]*|-1) _rbt="" ;; esac
_real_batt_c="$_temp_c"
if [ -n "$_rbt" ]; then
_real_batt_c=$(fmt1 "$_rbt" 2>/dev/null || true)
elif [ "$_bsp" = "1" ]; then
_real_batt_c=""
fi
# 壳温锁定（1-40）：状态以节点实测值为准（320=开、0=关），marker
# $BK/tbat_pin 只作节点读不到时的回退（与全量 status 同款，见上）。
_th_tbat_pin=0
_tp=$(rdf_num "$BK/tbat_pin" 2>/dev/null || true)
[ "$_tp" = "1" ] && _th_tbat_pin=1
_tpn=$(rdf_num "$SYS/module/oplus_chg_v2/parameters/oplus_dbg_tbat" 2>/dev/null || true)
case "$_tpn" in
    320) _th_tbat_pin=1 ;;
    0) _th_tbat_pin=0 ;;
    *) : ;;
esac
_fake_c=""
if [ "$_th_spoof" = "1" ]; then
_fm=$(rdf_num "$BK/thermal_fake_temp" 2>/dev/null || true)
[ -n "$_fm" ] && _fake_c=$(fmt1 $((_fm / 100)) 2>/dev/null || true)
fi
_real_shell_c=""
_zc=$(cat "$BK/.webui_shell_zone" 2>/dev/null | tr -d '[:space:]')
if [ -n "$_zc" ] && [ -f "$_zc/type" ]; then
_zt=$(cat "$_zc/type" 2>/dev/null | tr -d '[:space:]')
if [ "$_zt" = "shell_back" ]; then
if thermal_is_bound "$_zc"; then
_rs=$(rdf_num "$BK/thermal_real_shell_c" 2>/dev/null || true)
[ -n "$_rs" ] && _real_shell_c=$(fmt1 "$_rs" 2>/dev/null || true)
else
_zsm=$(cat "$_zc/temp" 2>/dev/null | tr -d '[:space:]')
case "$_zsm" in ''|*[!0-9-]*) _zsm="";; esac
[ -n "$_zsm" ] && _real_shell_c=$(fmt1 $((_zsm / 100)) 2>/dev/null || true)
fi
fi
fi
kb_nit_live
_ts=$(date +%s 2>/dev/null || echo 0)
printf '{"schema":"kbwebui/1","result":"ok","ts":%s,"valid_until":%s,' "$(jnum "$_ts")" "$(jnum "$((_ts + 15))")"
printf '"live":{"status":%s,"ui_soc":%s,"chip_soc":%s,"vbat_mv":%s,"ibat_ma":%s,"power_mw":%s,"temp_c":%s,"charge_type":%s,"shell_temp_c":%s,"fv_mv":%s,"protocol":%s,"protocol_tag":%s,"vbus_mv":%s,"ibus_ma":%s,"real_batt_c":%s,"real_shell_c":%s,"fake_c":%s,"spoof_on":%s,"tbat_pin":%s,"stage":%s,"usb_online":%s,"nit_now":%s,"nit_max":%s,"nit_src":%s},' \
"$(jstr "$_status")" "$(jnum "$_ui_soc")" "$(jnum "$_chip_soc")" "$(jnum "$_vbat_mv")" \
"$(jnum "$_ibat")" "$(jnum "$_power")" "$(jdec "$_temp_c")" "$(jstr "$_chg_type")" "$(jdec "$_shell_c")" "$(jnum "$_fv_mv")" \
"$(jstr "$_proto")" "$(jstr "$_ptag")" "$(jnum "$_vbus")" "$(jnum "$_ibus")" "$(jdec "$_real_batt_c")" "$(jdec "$_real_shell_c")" "$(jdec "$_fake_c")" \
"$(jbool "$_th_spoof")" "$(jbool "$_th_tbat_pin")" "$(jstr "$_stage")" "$(jnum "$_usb_online")" "$(jdec "$_nit_now")" "$(jdec "$_nit_max")" "$(jstr "$_nit_src")"
# adapter/temps 与全量 status 同 key、同语义（见 cmd_status）；usb_btb
# 快路不读，恒为 null（前端保留全量值）；batt_btb 读 ko 参数，同全量。
printf '"adapter":{"power_mw":%s,"power_calc_mw":%s,"cpa_power_mw":%s,"adapter_id":%s,"vooc_sid":%s,"vendor":%s,"ufcs_emark_ma":%s,"ufcs_line_res_mohm":%s,"ufcs_vid":%s,"ufcs_pdo_vol_mv":%s,"ufcs_pdo_curr_ma":%s,"pps_pdo_vol_mv":%s,"pps_pdo_curr_ma":%s},' \
"$(jnum "$_adapter")" "$(jnum "$_adapter_calc")" "$(jnum "$_cpa")" "$(jnum "$_adapter_id")" "$(jnum "$_vooc_sid")" "$(jstr "$_vendor")" \
"$(jnum "$_emark")" "$(jnum "$_line_res")" "$(jnum "$_ufcs_vid")" "$(jnum "$_ufcs_pdo_v")" "$(jnum "$_ufcs_pdo_c")" "$(jnum "$_pps_pdo_v")" "$(jnum "$_pps_pdo_c")"
printf '"temps":{"usb_l_c":%s,"usb_r_c":%s,"usb_btb_c":null,"batt_btb_c":%s,"real_temp_c":%s}}\n' \
"$(jdec "$_usb_l_c")" "$(jdec "$_usb_r_c")" "$(jdec "$_batt_btb_c")" "$(jdec "$_temp_c")"
}

cmd_log() {
_n=${1:-150}
case "$_n" in ''|*[!0-9]*) err_json invalid_value "log 行数须为数字"; exit 1;; esac
_n=$(printf '%s' "$_n" | sed 's/^0*//'); [ -n "$_n" ] || _n=0
[ "$_n" -lt 1 ] 2>/dev/null && _n=1
[ "$_n" -gt 200 ] 2>/dev/null && _n=200
_total=$(log_total)
_ret=$_n
[ "$_total" -lt "$_n" ] 2>/dev/null && _ret=$_total
_arr=$(tail_file_json "$UV_LOG" "$_n")
printf '{"schema":"kbwebui/1","result":"ok","requested":%s,"returned":%s,"total":%s,"lines":%s}\n' \
"$(jnum "$_n")" "$(jnum "$_ret")" "$(jnum "$_total")" "$_arr"
}

# clear-log：清空 k_battle.log。TRUNCATE，不删除重建：service.sh
# 的 uv_log 每次用 >> 追加（O_APPEND 打开），截断后下一次追加仍写到
# 文件开头，不会产生空洞；若某处持有已打开的文件句柄，截断也不影响
# 它（inode 不变）。截断后记一行标记，证明清空生效且追加路径仍通。
# 输出 {"result":"ok","cleared":1,"total":1}（total 含标记行）。
cmd_clear_log() {
mkdir -p "$BK" 2>/dev/null
: > "$UV_LOG" 2>/dev/null || { err_json internal "无法清空日志文件"; exit 1; }
kb_log "日志已清空（WebUI）"
_total=$(log_total)
printf '{"schema":"kbwebui/1","result":"ok","cleared":1,"total":%s}\n' "$(jnum "$_total")"
}

# clean-crash：删崩溃转储目录（$MINIDUMP_DIR）下的文件，只删该目录内
# 的普通文件，不动子目录。目录不存在时 deleted=0。输出
# {"result":"ok","deleted":N,"freed_bytes":B}。
cmd_clean_crash() {
_n=0; _bytes=0
if [ -d "$MINIDUMP_DIR" ]; then
for _f in "$MINIDUMP_DIR"/*; do
[ -f "$_f" ] || continue
_sz=$(wc -c < "$_f" 2>/dev/null | tr -d '[:space:]')
case "$_sz" in ''|*[!0-9]*) _sz=0 ;; esac
if rm -f "$_f" 2>/dev/null; then
_n=$((_n+1)); _bytes=$((_bytes+_sz))
fi
done
fi
kb_log "崩溃记录已清理（WebUI）：删除 $_n 个文件，释放 $_bytes 字节"
printf '{"schema":"kbwebui/1","result":"ok","deleted":%s,"freed_bytes":%s}\n' "$(jnum "$_n")" "$(jnum "$_bytes")"
}

# clean-backup：清空 $BK 内容（卸载后清理用）。保留 .webui_op.*：那是
# 正在执行的操作的记账文件（本次清理自己就跑在 run-bg 里），删了
# WebUI 就等不到本次结果。BK 异常（空或 /）时拒绝。输出同 clean-crash。
cmd_clean_backup() {
case "$BK" in ''|/) err_json internal "备份目录异常，拒绝清理"; exit 1 ;; esac
_n=0; _bytes=0
if [ -d "$BK" ]; then
for _f in "$BK"/* "$BK"/.[!.]*; do
[ -e "$_f" ] || continue
case "${_f##*/}" in .webui_op.*) continue ;; esac
if [ -f "$_f" ]; then
_sz=$(wc -c < "$_f" 2>/dev/null | tr -d '[:space:]')
case "$_sz" in ''|*[!0-9]*) _sz=0 ;; esac
else
_sz=0
fi
if rm -rf "$_f" 2>/dev/null; then
_n=$((_n+1)); _bytes=$((_bytes+_sz))
fi
done
fi
kb_log "备份文件已清理（WebUI）：删除 $_n 个文件，释放 $_bytes 字节"
printf '{"schema":"kbwebui/1","result":"ok","deleted":%s,"freed_bytes":%s}\n' "$(jnum "$_n")" "$(jnum "$_bytes")"
}

# clean-system-battery：清空系统电池/崩溃诊断数据的固定目录内容。
# 只删除目录内条目，保留目录本身；critical.log 只截断不删除。
# 目录和文件均使用固定绝对路径，禁止从 WebUI 传入路径。
kb_clear_dir_contents() {
_d=$1
_n=0; _bytes=0
[ -d "$_d" ] || { KB_CLEAR_N=0; KB_CLEAR_BYTES=0; return 0; }
for _f in "$_d"/* "$_d"/.[!.]* "$_d"/..?*; do
[ -e "$_f" ] || [ -L "$_f" ] || continue
if [ -f "$_f" ] && [ ! -L "$_f" ]; then
_sz=$(wc -c < "$_f" 2>/dev/null | tr -d '[:space:]')
case "$_sz" in ''|*[!0-9]*) _sz=0 ;; esac
else
_sz=0
fi
if rm -rf "$_f" 2>/dev/null; then
_n=$((_n+1)); _bytes=$((_bytes+_sz))
fi
done
KB_CLEAR_N=$_n
KB_CLEAR_BYTES=$_bytes
}

kb_clean_system_battery() {
_sys_n=0; _sys_bytes=0
for _d in \
/data/persist_log/backup \
/data/persist_log/DCS/kevent \
/data/persist_log/olc/com.oplus.crashbox \
/data/vendor/battery \
/data/data/com.oplus.powermonitor; do
kb_clear_dir_contents "$_d"
_sys_n=$((_sys_n+KB_CLEAR_N)); _sys_bytes=$((_sys_bytes+KB_CLEAR_BYTES))
done
_f=/data/persist_log/criticallog/persist/critical.log
if [ -f "$_f" ] && [ ! -L "$_f" ]; then
_sz=$(wc -c < "$_f" 2>/dev/null | tr -d '[:space:]')
case "$_sz" in ''|*[!0-9]*) _sz=0 ;; esac
if : > "$_f" 2>/dev/null; then
_sys_n=$((_sys_n+1)); _sys_bytes=$((_sys_bytes+_sz))
fi
fi
KB_SYSTEM_DELETED=$_sys_n
KB_SYSTEM_BYTES=$_sys_bytes
}

# clean-history：清空电池采样记录，并清空固定的系统电池/诊断数据。
# 目录只清空内容、保留目录本身；critical.log 只截断不删除。
# 输出 freed_bytes 为两部分合计，system_deleted/system_freed_bytes 便于诊断。
cmd_clean_history() {
mkdir -p "$BK" 2>/dev/null
_bytes=0
if [ -f "$BK/history.jsonl" ]; then
_bytes=$(wc -c < "$BK/history.jsonl" 2>/dev/null | tr -d '[:space:]')
case "$_bytes" in ''|*[!0-9]*) _bytes=0 ;; esac
fi
: > "$BK/history.jsonl" 2>/dev/null || { err_json internal "无法清空电池记录文件"; exit 1; }
printf '0\n' > "$BK/history_dropped" 2>/dev/null
kb_clean_system_battery
_total_bytes=$((_bytes+KB_SYSTEM_BYTES))
kb_log "电池记录及系统电池数据已清理（WebUI）：系统删除 $KB_SYSTEM_DELETED 个条目，合计释放 $_total_bytes 字节"
printf '{"schema":"kbwebui/1","result":"ok","cleared":1,"freed_bytes":%s,"system_deleted":%s,"system_freed_bytes":%s}\n' \
"$(jnum "$_total_bytes")" "$(jnum "$KB_SYSTEM_DELETED")" "$(jnum "$KB_SYSTEM_BYTES")"
}

# set-target：与 service.sh 解耦分支同顺序、同语义。
# 顺序：校验 下限按机型~3060 -> 拒 no_adsp_write -> 拒 ko 未加载 -> 移除
# skip（显式重新启用解耦）-> resume 复位（旁路时写 1）-> 触发捕获
# uv_dev -> 持久化 target_mv -> 写 uv_target_mv（派生 term 并重放
# votable override 由 ko 在 set 内完成）-> 探测 adsp_read 就绪
# （最多 KB_PROBE_SECS 秒）-> backup_orig（首次写前备份原值）->
# 写 adsp_write -> 读回校验 -> 一致才记 adsp_state（最后一次成功写入
# 的终止电压记录：状态显示 / restore 回写判定 / service.sh adsp_known
# 共用；ui21 前它还喂已删除的重钉监督，见 service.sh 的删除说明）。
# 不写 uv_adsp_mv/uv_term_mv：ko 会忽略独立写入（恒由 uv_target_mv
# 派生），service.sh 同款。
cmd_set_target() {
_mv=${1:-}
# Vs 静态范围（按化学类型静态钳制；log.sh 的 kb_vs_range）：
# 纯碳 2800–3400、硅碳 2400–3200。取代旧的 [默认值,3060]+DT 原值守卫。
# 不用 set -- 解析（会覆盖本函数的参数 $1，下文日志仍要用）。
_vs_range=$(kb_vs_range 2>/dev/null)
_min_mv=${_vs_range%% *}; case "$_min_mv" in ''|*[!0-9]*) _min_mv=2800 ;; esac
_max_mv=${_vs_range##* }; case "$_max_mv" in ''|*[!0-9]*) _max_mv=3400 ;; esac
case "$_mv" in ''|*[!0-9]*)
err_json invalid_value "目标电压须为 ${_min_mv}~${_max_mv} 的整数"
exit 1;;
esac
_mv=$(printf '%s' "$_mv" | sed 's/^0*//'); [ -n "$_mv" ] || _mv=0
if [ "$_mv" -lt "$_min_mv" ] 2>/dev/null || [ "$_mv" -gt "$_max_mv" ] 2>/dev/null; then
err_json invalid_value "目标电压 ${_mv} 超出范围 ${_min_mv}~${_max_mv}"
exit 1
fi
if [ -f "$BK/no_adsp_write" ]; then
err_json test_marker "检测到 no_adsp_write 测试标记，拒绝写入"
exit 1
fi
if [ ! -e "$P/adsp_write" ]; then
err_json module_not_loaded "ko 未加载（无 $P/adsp_write），拒绝写入"
exit 1
fi
mkdir -p "$BK" 2>/dev/null
if [ -f "$BK/skip" ]; then
rm -f "$BK/skip"
kb_log "WebUI set-target ${1}：已移除 skip 标记（重新启用解耦）"
fi
_term=$(derive_term "$_mv")
# hook 被旁路（resume 读回 1 = uv_bypass=1）时先写 resume=1 复位。
_rb=$(rdf_num "$P/resume" 2>/dev/null || true)
if [ "$_rb" = "1" ]; then
echo 1 > "$P/resume" 2>/dev/null
sleep 1
kb_log "WebUI set-target ${_mv}：hook 处于旁路（resume=1），已写 resume=1 复位"
fi
# 触发捕获 uv_dev（读不到时主动触发一次 deep_dischg 入口）。
_cur=$(read_adsp 2>/dev/null || true)
if [ -z "$_cur" ]; then
uv_capture_dev 2>/dev/null
sleep 1
_cur=$(read_adsp 2>/dev/null || true)
fi
# 持久化目标（原子写：先写.tmp 再 mv，与上游的 cmd_apply 同款）。
if ! printf '%s\n' "$_mv" > "$BK/target_mv.tmp" 2>/dev/null; then
err_json internal "无法写入 $BK/target_mv.tmp"
exit 1
fi
if ! mv -f "$BK/target_mv.tmp" "$BK/target_mv" 2>/dev/null; then
err_json internal "无法写入 $BK/target_mv"
exit 1
fi
# 写 hook 强制值（ko 在 set 内派生 term 并重放 votable override）。
_pt=$(rdf_num "$P/uv_target_mv" 2>/dev/null || true)
if [ "$_pt" != "$_mv" ]; then
echo "$_mv" > "$P/uv_target_mv" 2>/dev/null
kb_log "WebUI set-target：hook 强制值 -> ${_mv} mV"
kb_log "WebUI set-target ${_mv}：强制点在驱动消费侧（votable override + comm/FG 钩子）；/proc votable status 仍显示原厂选举值属正常，不代表未生效"
fi
# 探测 uv_dev 就绪（最多 KB_PROBE_SECS 秒；skip 出现立即停手）。
_probe=${KB_PROBE_SECS:-10}
_i=0; _cur=""
while [ "$_i" -lt "$_probe" ]; do
[ -f "$BK/skip" ] && break
_cur=$(read_adsp 2>/dev/null || true)
[ -n "$_cur" ] && break
_cur=""
sleep 1
_i=$((_i+1))
done
if [ -z "$_cur" ]; then
# 与 service.sh 分支②同款：hook 已是新值，ADSP 本次写不了，
# 不做后台补写，下次开机 service.sh 重试。
kb_log "WebUI set-target ${_mv}：uv_dev 未捕获，ADSP 本次未写入 ${_term} mV（hook 已设 ${_mv}，下次开机重试）"
printf '{"schema":"kbwebui/1","result":"warn","code":"adsp_not_ready","target_mv":%s,"derived_adsp_mv":%s,"adsp_read":null,"detail":%s}\n' \
"$(jnum "$_mv")" "$(jnum "$_term")" "$(jstr "hook 已设为 ${_mv} mV；uv_dev 未捕获，ADSP 本次未写入，下次开机 service.sh 重试")"
exit 0
fi
if [ "$_cur" != "$_term" ]; then
backup_orig "$_cur" 2>/dev/null
echo "$_term" > "$P/adsp_write" 2>/dev/null
_rb2=$(read_adsp 2>/dev/null || true)
kb_log "WebUI set-target ${_mv}：ADSP ${_cur} -> ${_term} mV（读回 ${_rb2:-?}）"
if [ "$_rb2" = "$_term" ]; then
echo "$_term" > "$BK/adsp_state" 2>/dev/null
printf '{"schema":"kbwebui/1","result":"ok","code":"ok","target_mv":%s,"derived_adsp_mv":%s,"adsp_read":%s,"detail":%s}\n' \
"$(jnum "$_mv")" "$(jnum "$_term")" "$(jnum "$_rb2")" "$(jstr "已应用：关机电压 ${_mv} mV，ADSP ${_term} mV（读回一致）")"
exit 0
else
printf '{"schema":"kbwebui/1","result":"warn","code":"readback_mismatch","target_mv":%s,"derived_adsp_mv":%s,"adsp_read":%s,"detail":%s}\n' \
"$(jnum "$_mv")" "$(jnum "$_term")" "$(jnum "$_rb2")" "$(jstr "已写 ADSP ${_term} mV，但读回 ${_rb2:-?} 不一致，未记录 adsp_state")"
exit 0
fi
else
echo "$_term" > "$BK/adsp_state" 2>/dev/null
if [ ! -f "$BK/adsp_orig.txt" ]; then
_dt=$(uv_dt_orig 2>/dev/null || true)
[ -n "$_dt" ] && echo "$_dt" > "$BK/adsp_orig.txt" 2>/dev/null
fi
kb_log "WebUI set-target ${_mv}：ADSP 已是 ${_term} mV，无需写入"
printf '{"schema":"kbwebui/1","result":"ok","code":"ok","target_mv":%s,"derived_adsp_mv":%s,"adsp_read":%s,"detail":%s}\n' \
"$(jnum "$_mv")" "$(jnum "$_term")" "$(jnum "$_cur")" "$(jstr "ADSP 已是 ${_term} mV，无需写入")"
exit 0
fi
}

# reset-config：恢复默认设置（target_mv -> 机型默认 + 重钉监督 on）。
# 与 set-target 同款写序：原子写 target_mv；skip 存在时移除（写目标即
# 重新启用解耦）；ko 已加载（adsp_write 存在）时同步写 uv_target_mv
# （ko 在 set 内派生 term 并重放 votable override），ADSP 的写入留待
# 下次开机 service.sh。ko 未加载时只改文件（下次开机生效），仍返回
# ok（applied=false）；不碰 adsp_state/adsp_orig（恢复原厂才是那条路）。
cmd_reset_config() {
_def=$(kb_default_target_mv 2>/dev/null || echo 2800)
# Vs 静态范围钳制（按化学类型）：机型默认恒在范围内，
# 此处仅作防御（如未知机型默认 2800 落在硅碳范围外时钳回边界）。
_vs_range=$(kb_vs_range 2>/dev/null)
_rmin=${_vs_range%% *}; case "$_rmin" in ''|*[!0-9]*) _rmin=2800 ;; esac
_rmax=${_vs_range##* }; case "$_rmax" in ''|*[!0-9]*) _rmax=3400 ;; esac
[ "$_def" -lt "$_rmin" ] 2>/dev/null && _def=$_rmin
[ "$_def" -gt "$_rmax" ] 2>/dev/null && _def=$_rmax
mkdir -p "$BK" 2>/dev/null
_skip_note=""
if [ -f "$BK/skip" ]; then
rm -f "$BK/skip"
_skip_note="（已移除 skip 标记，重新启用解耦）"
kb_log "WebUI reset-config：已移除 skip 标记（重新启用解耦）"
fi
if ! printf '%s\n' "$_def" > "$BK/target_mv.tmp" 2>/dev/null; then
err_json internal "无法写入 $BK/target_mv.tmp"
exit 1
fi
if ! mv -f "$BK/target_mv.tmp" "$BK/target_mv" 2>/dev/null; then
err_json internal "无法写入 $BK/target_mv"
exit 1
fi
_applied=0
if [ -e "$P/adsp_write" ] && [ -e "$P/uv_target_mv" ]; then
_pt=$(rdf_num "$P/uv_target_mv" 2>/dev/null || true)
if [ "$_pt" != "$_def" ]; then
echo "$_def" > "$P/uv_target_mv" 2>/dev/null
fi
_applied=1
fi
kb_log "WebUI reset-config：目标电压 -> ${_def} mV（机型默认）"
if [ "$_applied" = 1 ]; then
_detail="已恢复默认设置：目标电压 ${_def} mV（已即时生效）${_skip_note}"
else
_detail="已恢复默认设置：目标电压 ${_def} mV（ko 未加载，下次开机生效）${_skip_note}"
fi
printf '{"schema":"kbwebui/1","result":"ok","code":"ok","target_mv":%s,"applied":%s,"detail":%s}\n' \
"$(jnum "$_def")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-ufcs-off <0|1>：关闭/恢复 UFCS（phase D）。
# 与 reset-config 同款写序：原子写 $BK/ufcs_off；ko 已加载（kb_ufcs_off
# 存在）时同步写参数（ko 的 set 处理器立即投票，无需单独 apply），
# 下次协商时生效（进行中的 UFCS 会话不受影响，需插拔充电器重新协商）。
# ko 未加载时只改文件（下次开机 service.sh 重放），仍返回 ok
# （applied=false）。只接受 0/1，其余拒绝（-EINVAL 风格，绝不钳制）。
cmd_set_ufcs_off() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "ufcs_off 参数须为 0（启用 UFCS）或 1（关闭 UFCS）"
            exit 1
            ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/ufcs_off.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/ufcs_off.tmp"
        exit 1
    fi
    if ! mv -f "$BK/ufcs_off.tmp" "$BK/ufcs_off" 2>/dev/null; then
        err_json internal "无法写入 $BK/ufcs_off"
        exit 1
    fi
    _applied=0
    if [ -e "$P/kb_ufcs_off" ]; then
        echo "$_v" > "$P/kb_ufcs_off" 2>/dev/null
        _applied=1
    fi
    if [ "$_v" = "1" ]; then
        _detail="已关闭 UFCS，改走 PPS（下次协商时生效；进行中的会话需插拔充电器后重新协商）"
    else
        _detail="已恢复 UFCS（下次协商时可走 UFCS）"
    fi
    if [ "$_applied" = 0 ]; then
        _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
    fi
    kb_log "WebUI set-ufcs-off：ufcs_off -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","ufcs_off":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-svooc-off <0|1>：关闭/恢复 SVOOC（SVOOC-off，mirror set-ufcs-off）。
# 与 set-ufcs-off 同款写序：原子写 $BK/svooc_off；ko 已加载（kb_svooc_off
# 存在）时同步写参数（ko 的 set 处理器立即投票，无需单独 apply），
# 下次协商时生效（进行中的 SVOOC 会话不受影响，需插拔充电器重新协商）。
# ko 未加载时只改文件（下次开机 service.sh 重放），仍返回 ok
# （applied=false）。只接受 0/1，其余拒绝（-EINVAL 风格，绝不钳制）。
cmd_set_svooc_off() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "svooc_off 参数须为 0（启用 SVOOC）或 1（关闭 SVOOC）"
            exit 1
            ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/svooc_off.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/svooc_off.tmp"
        exit 1
    fi
    if ! mv -f "$BK/svooc_off.tmp" "$BK/svooc_off" 2>/dev/null; then
        err_json internal "无法写入 $BK/svooc_off"
        exit 1
    fi
    _applied=0
    if [ -e "$P/kb_svooc_off" ]; then
        echo "$_v" > "$P/kb_svooc_off" 2>/dev/null
        _applied=1
    fi
    if [ "$_v" = "1" ]; then
        _detail="已关闭 SVOOC，改走 UFCS/PPS（下次协商时生效；进行中的会话需插拔充电器后重新协商）"
    else
        _detail="已恢复 SVOOC（下次协商时可走 SVOOC）"
    fi
    if [ "$_applied" = 0 ]; then
        _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
    fi
    kb_log "WebUI set-svooc-off：svooc_off -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","svooc_off":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-pps-off <0|1>：关闭/恢复 PPS（mirror set-svooc-off）。
# 与 set-svooc-off 同款写序：原子写 $BK/pps_off；ko 已加载（kb_pps_off
# 存在）时同步写参数（ko 的 set 处理器立即投票，无需单独 apply），
# 下次协商时生效（进行中的 PPS 会话不受影响，需插拔充电器重新协商）。
# ko 未加载时只改文件（下次开机 service.sh 重放），仍返回 ok
# （applied=false）。只接受 0/1，其余拒绝（-EINVAL 风格，绝不钳制）。
cmd_set_pps_off() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "pps_off 参数须为 0（启用 PPS）或 1（关闭 PPS）"
            exit 1
            ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/pps_off.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/pps_off.tmp"
        exit 1
    fi
    if ! mv -f "$BK/pps_off.tmp" "$BK/pps_off" 2>/dev/null; then
        err_json internal "无法写入 $BK/pps_off"
        exit 1
    fi
    _applied=0
    if [ -e "$P/kb_pps_off" ]; then
        echo "$_v" > "$P/kb_pps_off" 2>/dev/null
        _applied=1
    fi
    if [ "$_v" = "1" ]; then
        _detail="已关闭 PPS，改走 UFCS/SVOOC（下次协商时生效；进行中的会话需插拔充电器后重新协商）"
    else
        _detail="已恢复 PPS（下次协商时可走 PPS）"
    fi
    if [ "$_applied" = 0 ]; then
        _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
    fi
    kb_log "WebUI set-pps-off：pps_off -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","pps_off":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-chg-reset-config <max 0-10> <delay_s 0-300>：充电器复位策略。
# max = 同一次充电会话里最多自动复位几次（0 = 关闭复位，自动与手动
# 都不可用）；delay = 协商失败后等几秒再复位。原子写 $BK/chg_reset_max、
# $BK/chg_reset_delay；ko 已加载时同步写 kb_chg_reset_max /
# kb_chg_reset_delay（ko 的 set 处理器立即更新策略）。ko 未加载时只改
# 文件（下次开机 service.sh 重放），仍返回 ok（applied=false）。
# 越界/非整数拒绝（-EINVAL 风格，绝不钳制）。service.sh 绝不会在开
# 机时自动触发复位——这里只保存策略，复位由 ko 在协商失败时触发，
# 或由 service.sh 自动复位 watcher 触发（自动复位开时），
# 或由 set-chg-reset 手动触发一次。
cmd_set_chg_reset_config() {
    _max=${1:-}
    _delay=${2:-}
    case "$_max" in ''|*[!0-9]*)
        err_json invalid_value "复位次数须为 0-10 的整数（0 = 关闭复位）"
        exit 1;;
    esac
    case "$_delay" in ''|*[!0-9]*)
        err_json invalid_value "复位等待时间须为 0-300 秒的整数"
        exit 1;;
    esac
    _max=$(printf '%s' "$_max" | sed 's/^0*//'); [ -n "$_max" ] || _max=0
    _delay=$(printf '%s' "$_delay" | sed 's/^0*//'); [ -n "$_delay" ] || _delay=0
    if [ "$_max" -gt 10 ] 2>/dev/null || [ "$_delay" -gt 300 ] 2>/dev/null; then
        err_json invalid_value "复位次数须为 0-10，复位等待时间须为 0-300 秒"
        exit 1
    fi
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_max" > "$BK/chg_reset_max.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/chg_reset_max.tmp"
        exit 1
    fi
    mv -f "$BK/chg_reset_max.tmp" "$BK/chg_reset_max" 2>/dev/null || {
        err_json internal "无法写入 $BK/chg_reset_max"
        exit 1
    }
    if ! printf '%s\n' "$_delay" > "$BK/chg_reset_delay.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/chg_reset_delay.tmp"
        exit 1
    fi
    mv -f "$BK/chg_reset_delay.tmp" "$BK/chg_reset_delay" 2>/dev/null || {
        err_json internal "无法写入 $BK/chg_reset_delay"
        exit 1
    }
    _applied=0
    if [ -e "$P/kb_chg_reset_max" ]; then
        echo "$_max" > "$P/kb_chg_reset_max" 2>/dev/null
        _applied=1
    fi
    if [ -e "$P/kb_chg_reset_delay" ]; then
        echo "$_delay" > "$P/kb_chg_reset_delay" 2>/dev/null
        _applied=1
    fi
    _detail="已保存：最多复位 $_max 次，协商失败后等 $_delay 秒再复位"
    if [ "$_max" = "0" ]; then
        _detail="$_detail（0 次 = 关闭复位）"
    fi
    if [ "$_applied" = 0 ]; then
        _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
    fi
    kb_log "WebUI set-chg-reset-config：max=${_max} delay=${_delay}s（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","chg_reset_max":%s,"chg_reset_delay":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_max")" "$(jnum "$_delay")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-chg-reset：手动触发一次充电器复位。向 kb_chg_reset_now 写 1
# （ko 收到后复位一次适配器协商，等同于插拔一次充电器）；ko 未加载或
# 节点不存在时报错 chg_reset_unavailable（不写文件，不假装成功）。
cmd_set_chg_reset() {
    if [ ! -e "$P/kb_chg_reset_now" ]; then
        err_json chg_reset_unavailable "充电器复位当前不可用（ko 未加载）"
        exit 1
    fi
    echo 1 > "$P/kb_chg_reset_now" 2>/dev/null || {
        err_json internal "无法写入 kb_chg_reset_now"
        exit 1
    }
    kb_log "WebUI set-chg-reset：已触发一次充电器复位"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","chg_reset":"triggered","detail":%s}\n' \
        "$(jstr "已触发一次充电器复位（等同于插拔一次充电器，重新协商一次）")"
}

# set-chg-auto-reset <0|1>：自动复位开关。只写 $BK/chg_auto_reset
# （无对应 ko 参数；service.sh 策略循环每 5 秒读一次该文件，开关立即
# 生效，无需 ko 重放）。缺失时默认 1（开）。只接受 0/1，其余拒绝。
cmd_set_chg_auto_reset() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "自动复位参数须为 0（关）或 1（开）"
            exit 1
            ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/chg_auto_reset.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/chg_auto_reset.tmp"
        exit 1
    fi
    if ! mv -f "$BK/chg_auto_reset.tmp" "$BK/chg_auto_reset" 2>/dev/null; then
        err_json internal "无法写入 $BK/chg_auto_reset"
        exit 1
    fi
    if [ "$_v" = "1" ]; then
        _detail="已开启自动复位：充电异常时按上面保存的次数和等待时间自动复位"
    else
        _detail="已关闭自动复位：充电异常时不再自动复位"
    fi
    kb_log "WebUI set-chg-auto-reset：chg_auto_reset -> ${_v}"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","chg_auto_reset":%s,"applied":true,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jstr "$_detail")"
}

# set-plc-ignore <0|1>：旁路充电（PLC）忽略开关。
# ignore=1 -> 向 /sys/class/oplus_chg/common/plc 写
# "switch=0|callname=k_battle"（关闭 PLC，即旁路充电不参与限流）；
# ignore=0 -> 写 "switch=1|callname=k_battle"（恢复 PLC）。
# 节点不存在 -> 报错 plc_unavailable，配置文件不写（绝不假装已关）。
# 与 set-ufcs-off 同款写序：原子写 $BK/plc_ignore。plc 节点是 stock
# 驱动节点（oplus_mms_common.c 的 plc 属性），与 ko 无关。
cmd_set_plc_ignore() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "plc_ignore 参数须为 0（恢复旁路充电）或 1（忽略旁路充电）"
            exit 1
            ;;
    esac
    _node="$SYS/class/oplus_chg/common/plc"
    if [ ! -e "$_node" ]; then
        err_json plc_unavailable "旁路充电开关当前不可用（该机没有 plc 节点）"
        exit 1
    fi
    if [ "$_v" = "1" ]; then
        _w="switch=0|callname=k_battle"
        _detail="已忽略旁路充电状态（旁路充电不再参与限流判断）"
    else
        _w="switch=1|callname=k_battle"
        _detail="已恢复旁路充电状态（旁路充电重新参与限流判断）"
    fi
    if ! printf '%s' "$_w" > "$_node" 2>/dev/null; then
        err_json internal "无法写入 plc 节点"
        exit 1
    fi
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/plc_ignore.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/plc_ignore.tmp"
        exit 1
    fi
    mv -f "$BK/plc_ignore.tmp" "$BK/plc_ignore" 2>/dev/null || {
        err_json internal "无法写入 $BK/plc_ignore"
        exit 1
    }
    kb_log "WebUI set-plc-ignore：plc_ignore -> ${_v}"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","plc_ignore":%s,"applied":true,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jstr "$_detail")"
}

# set-liquid-mitigation <0|1>：进液提示缓解。注意语义是反的：
# mitigation=1（缓解开）-> 向 moisture_detection_en 节点写 0（关闭进
# 液检测，提示不再弹出）；mitigation=0（缓解关）-> 写 1（恢复检测）。
# 节点由 moisture_node() 定位（qcom-battery 类优先，oplus_chg 类候补）；
# 两个都不存在 -> 报错 liquid_unavailable，配置文件不写（开关隐藏，
# 绝不假装已缓解）。这是 stock 驱动的进液检测开关，与任何第三方工具
# 的进液处理无关（WebUI 上不宣称来源）。
cmd_set_liquid_mitigation() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "liquid_mitigation 参数须为 0（恢复进液提示）或 1（缓解进液提示）"
            exit 1
            ;;
    esac
    _node=$(moisture_node 2>/dev/null || true)
    if [ -z "$_node" ]; then
        err_json liquid_unavailable "进液提示缓解当前不可用（该机没有进液检测节点）"
        exit 1
    fi
    if [ "$_v" = "1" ]; then
        _w=0
        _detail="已缓解进液提示（进液检测已关闭，提示不再弹出；接口干透后请手动关掉本开关恢复检测）"
    else
        _w=1
        _detail="已恢复进液检测（进液提示重新生效）"
    fi
    if ! printf '%s' "$_w" > "$_node" 2>/dev/null; then
        err_json internal "无法写入进液检测节点"
        exit 1
    fi
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/liquid_mitigation.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/liquid_mitigation.tmp"
        exit 1
    fi
    mv -f "$BK/liquid_mitigation.tmp" "$BK/liquid_mitigation" 2>/dev/null || {
        err_json internal "无法写入 $BK/liquid_mitigation"
        exit 1
    }
    kb_log "WebUI set-liquid-mitigation：liquid_mitigation -> ${_v}"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","liquid_mitigation":%s,"applied":true,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jstr "$_detail")"
}

# set_flag_only <file> <value> <label>：只保存设置的通用 setter。
# 只做原子写 $BK/<file>，不碰任何 ko 参数、不改任何充电行为，
# 返回 "effect":"off"（明确告诉前端：本开关当前不改变充电行为）。
# 调用方必须在前端用大字标明“只保存设置，当前不改变充电行为”，
# 绝不能让用户误以为开关已经生效。
set_flag_only() {
    _f=$1; _v=$2; _label=$3
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "$_label 参数须为 0 或 1"
            exit 1
            ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/$_f.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/$_f.tmp"
        exit 1
    fi
    mv -f "$BK/$_f.tmp" "$BK/$_f" 2>/dev/null || {
        err_json internal "无法写入 $BK/$_f"
        exit 1
    }
    kb_log "WebUI set-flag-only：$_f -> ${_v}（effect=off，仅保存设置）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","effect":"off","detail":%s}\n' \
        "$(jstr "已保存设置（当前不改变充电行为）；生效逻辑待定")"
}

# set_flag_live <file> <value> <label> <detail>：保存设置 + 生效。
# 与 set_flag_only 同款原子写 $BK/<file>，但返回 "effect":"on"：本开关
# 由 service.sh 充电策略循环实时执行（不是只保存）。detail 说明生效方式。
set_flag_live() {
    _f=$1; _v=$2; _label=$3; _detail=$4
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "$_label 参数须为 0 或 1"
            exit 1
            ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/$_f.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/$_f.tmp"
        exit 1
    fi
    mv -f "$BK/$_f.tmp" "$BK/$_f" 2>/dev/null || {
        err_json internal "无法写入 $BK/$_f"
        exit 1
    }
    kb_log "WebUI set-flag-live：$_f -> ${_v}（effect=on，策略循环执行）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","effect":"on","detail":%s}\n' \
        "$(jstr "$_detail")"
}

# set-curr-convergence <0|1>（已接通用户态等价实现）：
# “电流收敛”指：充电开始时不立即按已配 fast_max/pps_max 投票，先读
# 实际总线电流并跟随它，再按 curr_inc_wait_cycles（默认 4）个采样周期
# 一步、每次 +1000 mA 向目标爬升；120 s 内未到目标则直接投目标（逃生）。
# 只管“升流”，降目标立即生效。执行方是 service.sh 的充电策略循环
# （kb_curr_conv_tick，每 5 s），不是 ko——驱动的 ko 里也没有收敛
# 机制（daemon/payload 侧），所以用户态等价实现是本模块自己的设计。开关关
# 时策略循环把 ko 参数立即恢复到已配目标。
cmd_set_curr_convergence() { set_flag_live curr_convergence "$1" "电流收敛" "已保存；充电开始时电流从实际值逐步爬升到目标（等待周期可在恒压页调节，120s 未到目标则直接投目标）"; }

# set-cable-override <0|1>（线材电流上限调整，已接通 ko 参数 kb_cable_override）。
# 原厂落点：驱动 oplus_chg_ufcs.c 把线材 e-mark 电流以 client
# CABLE_MAX_VOTER 投票到 UFCS_CURR（拔线时取消）。ko 的
# kb_cable_override=1 时接管同一 client 槽位、改投本机设计上限
# （X8U 13700 / Ace 10900），开启瞬间先快照原票，关闭（及模块
# 卸载）时原样恢复；只对 UFCS 起作用，其余协议不碰。ko 写失败
# 时 ko 侧参数回滚为 0，这里按 applied=false 诚实回报。
cmd_set_cable_override() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "线材电流上限调整参数须为 0（关闭）或 1（开启）"
            exit 1
            ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/cable_override.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/cable_override.tmp"
        exit 1
    fi
    if ! mv -f "$BK/cable_override.tmp" "$BK/cable_override" 2>/dev/null; then
        err_json internal "无法写入 $BK/cable_override"
        exit 1
    fi
    _applied=0
    if ko_param_write kb_cable_override "$_v"; then _applied=1; fi
    if [ "$_v" = "1" ]; then
        _detail="线材电流上限调整已开启（UFCS 快充时不再受线材自报的电流上限限制，按本机最高快充电流充；线材太差可能发热）"
    else
        _detail="线材电流上限调整已关闭（已恢复线材自报的电流上限）"
    fi
    if [ "$_applied" = 0 ]; then
        if [ -e "$P/kb_cable_override" ]; then
            _detail="$_detail；配置已保存，但系统这次没有接受这个值，下次开机会再试一次"
        else
            _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
        fi
    fi
    kb_log "WebUI set-cable-override：cable_override -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","effect":"on","cable_override":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-curve-vote <0|1>（电量温度曲线限流，已接通 ko 参数 kb_curve_vote）。
# 开启后 ko 按电量（SOC）和电池温度查 opbatt 曲线表，把快充电流上限
# 投进 UFCS/PPS 的电流投票（CURVE_VOTER）：只降不升——曲线值比当前
# 生效电流高时不起作用；充满前的恒压阶段由恒压控制接管，曲线自动
# 让开。默认关闭。写序与 set-cable-override 同款：先原子写
# $BK/curve_vote，再同步写 ko 参数并按诚实回读口径报 applied。
cmd_set_curve_vote() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "曲线限流参数须为 0（关闭）或 1（开启）"
            exit 1
            ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/curve_vote.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/curve_vote.tmp"
        exit 1
    fi
    if ! mv -f "$BK/curve_vote.tmp" "$BK/curve_vote" 2>/dev/null; then
        err_json internal "无法写入 $BK/curve_vote"
        exit 1
    fi
    _applied=0
    if ko_param_write kb_curve_vote "$_v"; then _applied=1; fi
    if [ "$_v" = "1" ]; then
        _detail="曲线限流已开启（按电量和温度自动收紧快充电流上限，只降不升；电量高或温度偏高时充得慢一点，换电池更耐用）"
    else
        _detail="曲线限流已关闭（快充电流上限不再按电量温度曲线收紧）"
    fi
    if [ "$_applied" = 0 ]; then
        if [ -e "$P/kb_curve_vote" ]; then
            _detail="$_detail；配置已保存，但系统这次没有接受这个值，下次开机会再试一次"
        else
            _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
        fi
    fi
    kb_log "WebUI set-curve-vote：curve_vote -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","effect":"on","curve_vote":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-curve-interp <0|1>（曲线限流的温度平滑子开关，已接通 ko 参数
# kb_curve_interp）。只在曲线限流（set-curve-vote）开启时有意义：
# 开启后 ko 在相邻温度档之间线性插值电流上限，温度变化时上限慢慢
# 滑、不跳档；关闭时按整档取值（原行为）。只改票值的形状，仍是
# 只降不升。写序与 set-curve-vote 同款：先原子写 $BK/curve_interp，
# 再同步写 ko 参数并按诚实回读口径报 applied。
cmd_set_curve_interp() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "温度平滑参数须为 0（关闭）或 1（开启）"
            exit 1
            ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/curve_interp.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/curve_interp.tmp"
        exit 1
    fi
    if ! mv -f "$BK/curve_interp.tmp" "$BK/curve_interp" 2>/dev/null; then
        err_json internal "无法写入 $BK/curve_interp"
        exit 1
    fi
    _applied=0
    if ko_param_write kb_curve_interp "$_v"; then _applied=1; fi
    if [ "$_v" = "1" ]; then
        _detail="温度平滑已开启（曲线限流开着时，温度变化时电流上限在温度档之间慢慢滑，不跳档）"
    else
        _detail="温度平滑已关闭（曲线限流按整档温度取值，温度跨档时上限会跳一档）"
    fi
    if [ "$_applied" = 0 ]; then
        if [ -e "$P/kb_curve_interp" ]; then
            _detail="$_detail；配置已保存，但系统这次没有接受这个值，下次开机会再试一次"
        else
            _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
        fi
    fi
    kb_log "WebUI set-curve-interp：curve_interp -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","effect":"on","curve_interp":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# _rs_is_bound：capacity 是否正被 chip_soc bind（stat 设备+inode
# 比对，与 thermal_is_bound 同款；本命名空间查不到再进 PID 1
# 命名空间查——WebUI 上下文的绑定优先落在那里；stat 全面失败时
# 回退 capacity 与 chip_soc 数值比对）。用调用方设的 _CS/_CAP。
_rs_is_bound() {
    _di=$(stat -c '%d %i' "$_CAP" 2>/dev/null || true)
    _fi=$(stat -c '%d %i' "$_CS" 2>/dev/null || true)
    if [ -n "$_di" ] && [ -n "$_fi" ]; then
        [ "$_di" = "$_fi" ] && return 0
        if command -v nsenter >/dev/null 2>&1; then
            _ni=$(nsenter -t 1 -m -- stat -c '%d %i' "$_CAP" 2>/dev/null || true)
            [ -n "$_ni" ] && [ "$_ni" = "$_fi" ] && return 0
        fi
        return 1
    fi
    _cv=$(rd_num "class/power_supply/battery/capacity" 2>/dev/null || true)
    _sv=$(rd_num "class/oplus_chg/battery/chip_soc" 2>/dev/null || true)
    [ -n "$_cv" ] && [ -n "$_sv" ] && [ "$_cv" = "$_sv" ]
}

# set-real-soc <0|1>（真实电量显示，A3 的运行时等效实现）：
# 系统 capacity 是驱动平滑过的 ui_soc（涨 1% 至少约 10 s、跌按
# 电压分档延迟），高负载持续放电时严重滞后于真实电量。把电量计
# 原始 SOC（chip_soc，configfs 缓存读、不走 ADSP 往返）bind-mount
# 到 capacity 后，状态栏/框架读到的就是真实值。service.sh 开机
# 默认就绑（$BK/no_real_soc 存在则不绑），本命令是它的即时开关，
# 绑/解绑与 service.sh 共用 log.sh 的 uv_bind_capacity /
# uv_unbind_capacity，不另写 mount 逻辑：
#   1 = 删 $BK/no_real_soc + 立即绑定（WebUI 上下文优先 PID 1
#       命名空间，框架才看得到）
#   0 = 写 $BK/no_real_soc + 立即解绑，恢复官方平滑显示
# applied 按 _rs_is_bound 回读判定，不按 mount 返回值自报。
cmd_set_real_soc() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "真实电量参数须为 0（关闭）或 1（开启）"
            exit 1
            ;;
    esac
    _CS="$SYS/class/oplus_chg/battery/chip_soc"
    _CAP="$SYS/class/power_supply/battery/capacity"
    _CAPUE="$SYS/class/power_supply/battery/uevent"
    mkdir -p "$BK" 2>/dev/null
    _applied=0
    if [ "$_v" = "1" ]; then
        rm -f "$BK/no_real_soc" 2>/dev/null
        if [ -e "$_CS" ] && [ -e "$_CAP" ]; then
            UV_BIND_PREFER_NS1=1 uv_bind_capacity "$_CS" "$_CAP" "$_CAPUE"
            if _rs_is_bound; then _applied=1; fi
        fi
        _detail="真实电量显示已开启（状态栏显示电量计的真实值，不再被系统平滑拖慢）"
        if [ "$_applied" = 0 ]; then
            _detail="$_detail；配置已保存，但这次绑定没有成功，下次开机会再绑一次"
        fi
    else
        if ! : > "$BK/no_real_soc" 2>/dev/null; then
            err_json internal "无法写入 $BK/no_real_soc"
            exit 1
        fi
        uv_unbind_capacity "$_CAP" "$_CAPUE" >/dev/null 2>&1
        _applied=1
        if _rs_is_bound; then _applied=0; fi
        _detail="真实电量显示已关闭（恢复系统平滑电量显示）"
        if [ "$_applied" = 0 ]; then
            _detail="$_detail；配置已保存，但这次解绑没有完全成功，下次开机会再解绑一次"
        fi
    fi
    kb_log "WebUI set-real-soc：real_soc -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","effect":"on","real_soc":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-official-full-mode <0|1>（已接通用户态状态机）：
# “官方满充模式”指：充满后按官方满充策略走（充满即停，不再补电；
# 与 k_battle 的“满充电压投票”相对——k_battle 抬高 FV 后，电池会
# 在官方满充点之上继续充到新 FV）。实现为“充满后保持”状态机
# （service.sh kb_official_full_tick，每 5 s）：驱动报 batt_full=1 但
# 电压仍低于 k_battle FV 时，保持 FV 投票 + 充电使能，直到官方满充
# 退出（batt_full 清除 / 电压到 FV / 拔线 / 保持超 30 分钟）。保持绝不
# 投高于已配 FV 的电压；OVP 看门狗是硬性后盾。开关关时不保持，驱动
# 按官方满充正常停充。状态写 $BK/official_full_state（WebUI 显示）。
cmd_set_official_full_mode() { set_flag_live official_full_mode "$1" "官方满充模式" "已保存；驱动报充满但电压未到满充电压时，保持充电直到官方满充退出（最长 30 分钟）"; }

# --- ko-feature 控制（WebUI 暴露层） ---
# 写序（与 set-ufcs-off 同款）：先校验、原子写 $BK/<file>、ko 已加载时
# 同步写 ko 参数。ko 未加载时只改文件（applied=false，下次开机生效——
# 注意：service.sh 目前没有这些参数的开机重放，重启后需重新设置，见
# 报告；文件已留好，重放接上即可）。越界/非数字一律拒绝，绝不钳制。
# set-ovp-guard <0|1>：过压保护看门狗开关（1=启用，0=关闭，默认 0）。
cmd_set_ovp_guard() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "过压保护参数须为 0（关闭）或 1（开启）"
            exit 1
            ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/ovp_guard.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/ovp_guard.tmp"
        exit 1
    fi
    if ! mv -f "$BK/ovp_guard.tmp" "$BK/ovp_guard" 2>/dev/null; then
        err_json internal "无法写入 $BK/ovp_guard"
        exit 1
    fi
    _applied=0
    if ko_param_write kb_ovp_guard "$_v"; then _applied=1; fi
    if [ "$_v" = "1" ]; then
        _detail="过压保护已开启（单芯电压持续高于上限 30mV 约 3 秒，即撤销电流与满充电压设置）"
    else
        _detail="过压保护已关闭"
    fi
    if [ "$_applied" = 0 ]; then
        if [ -e "$P/kb_ovp_guard" ]; then
            _detail="$_detail；配置已保存，但系统这次没有接受这个值，下次开机会再试一次"
        else
            _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
        fi
    fi
    kb_log "WebUI set-ovp-guard：ovp_guard -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","ovp_guard":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-ovp-limit <mV>：过压保护上限（4200~4604，默认 4600 = Ace
# ko 出厂默认；触发电压 = 上限 + 30mV）。只在看门狗开启时起
# 作用；越界拒绝。
cmd_set_ovp_limit() {
    _v=${1:-}
    case "$_v" in ''|*[!0-9]*)
        err_json invalid_value "过压保护上限须为 4200~4604 的整数（mV）"
        exit 1;;
    esac
    _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
    if [ "$_v" -lt 4200 ] 2>/dev/null || [ "$_v" -gt 4604 ] 2>/dev/null; then
        err_json invalid_value "过压保护上限 ${_v} 超出范围 4200~4604 mV"
        exit 1
    fi
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/ovp_limit_mv.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/ovp_limit_mv.tmp"
        exit 1
    fi
    if ! mv -f "$BK/ovp_limit_mv.tmp" "$BK/ovp_limit_mv" 2>/dev/null; then
        err_json internal "无法写入 $BK/ovp_limit_mv"
        exit 1
    fi
    _applied=0
    if ko_param_write kb_ovp_limit_mv "$_v"; then _applied=1; fi
    _detail="过压保护上限已设为 ${_v} mV"
    if [ "$_applied" = 0 ]; then
        if [ -e "$P/kb_ovp_limit_mv" ]; then
            _detail="$_detail；配置已保存，但系统这次没有接受这个值，下次开机会再试一次"
        else
            _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
        fi
    fi
    kb_log "WebUI set-ovp-limit：ovp_limit_mv -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","ovp_limit_mv":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-vooc-target <mA>：SVOOC 目标电流（0=关闭；其余 100~12500）。
# ko 会把请求值向下取整到 100mA、再按适配器上限截断，读回值即实际
# 应用值（applied_ma），与请求值不同时以读回值为准。
# 应用目标电流时同时把三项电流上限自动顶到额定最大值（隐藏的
# 安全顶，见 _kb_limit_max_apply），上限不再约束目标电流。
cmd_set_vooc_target() {
    _v=${1:-}
    case "$_v" in ''|*[!0-9]*)
        err_json invalid_value "SVOOC 目标电流须为 0（关闭）或 100~12500 的整数（mA）"
        exit 1;;
    esac
    _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
    if [ "$_v" -ne 0 ] 2>/dev/null; then
        if [ "$_v" -lt 100 ] 2>/dev/null || [ "$_v" -gt 12500 ] 2>/dev/null; then
            err_json invalid_value "SVOOC 目标电流 ${_v} 超出范围 0 或 100~12500 mA"
            exit 1
        fi
    fi
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/vooc_target_ma.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/vooc_target_ma.tmp"
        exit 1
    fi
    if ! mv -f "$BK/vooc_target_ma.tmp" "$BK/vooc_target_ma" 2>/dev/null; then
        err_json internal "无法写入 $BK/vooc_target_ma"
        exit 1
    fi
    _kb_limit_max_apply
    _applied=0
    if ko_param_write kb_vooc_target_ma "$_v"; then _applied=1; fi
    _applied_ma=$(rdf_num "$P/kb_vooc_target_ma" 2>/dev/null || true)
    if [ "$_v" = "0" ]; then
        _detail="SVOOC 目标电流已清除（恢复原厂）"
    elif [ "$_applied" = 1 ] && [ -n "$_applied_ma" ]; then
        _detail="SVOOC 目标电流已设为 ${_applied_ma} mA"
    elif [ "$_applied" = 1 ]; then
        _detail="SVOOC 目标电流已设为 ${_v} mA"
    else
        _detail="SVOOC 目标电流已保存为 ${_v} mA"
    fi
    if [ "$_applied" = 0 ]; then
        if [ -e "$P/kb_vooc_target_ma" ]; then
            _detail="$_detail；配置已保存，但系统这次没有接受这个值，下次开机会再试一次"
        else
            _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
        fi
    fi
    kb_log "WebUI set-vooc-target：vooc_target_ma -> ${_v}（applied=${_applied}，applied_ma=${_applied_ma}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","vooc_target_ma":%s,"applied_ma":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jnum "$_applied_ma")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-mmi-charging-enable <0|1>：充电开关（1=允许充电，0=硬停止）。
# 0 是硬停止（不是限流），前端必须先让用户确认再调用。ko 在首次覆
# 写时保存原值，写 1 与模块卸载时恢复。ko 未加载时只改文件。
cmd_set_mmi_charging_enable() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "充电开关参数须为 0（停止充电）或 1（允许充电）"
            exit 1
            ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/mmi_charging_enable.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/mmi_charging_enable.tmp"
        exit 1
    fi
    if ! mv -f "$BK/mmi_charging_enable.tmp" "$BK/mmi_charging_enable" 2>/dev/null; then
        err_json internal "无法写入 $BK/mmi_charging_enable"
        exit 1
    fi
    _applied=0
    if ko_param_write kb_mmi_charging_enable "$_v"; then _applied=1; fi
    if [ "$_v" = "1" ]; then
        _detail="充电已恢复"
    else
        _detail="充电已停止（硬停止，不是限流；再点开启恢复）"
    fi
    if [ "$_applied" = 0 ]; then
        if [ -e "$P/kb_mmi_charging_enable" ]; then
            _detail="$_detail；配置已保存，但系统这次没有接受这个值，下次开机会再试一次"
        else
            _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
        fi
    fi
    kb_log "WebUI set-mmi-charging-enable：mmi_charging_enable -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","mmi_charging_enable":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-led-suppress <0|1>：充电指示灯（1=模块工作时指示灯灭，0=亮）。
cmd_set_led_suppress() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "充电指示灯参数须为 0（亮）或 1（灭）"
            exit 1
            ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/led_suppress.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/led_suppress.tmp"
        exit 1
    fi
    if ! mv -f "$BK/led_suppress.tmp" "$BK/led_suppress" 2>/dev/null; then
        err_json internal "无法写入 $BK/led_suppress"
        exit 1
    fi
    _applied=0
    if ko_param_write kb_led_suppress "$_v"; then _applied=1; fi
    if [ "$_v" = "1" ]; then
        _detail="充电指示灯已关闭（模块工作时灯灭）"
    else
        _detail="充电指示灯已恢复"
    fi
    if [ "$_applied" = 0 ]; then
        if [ -e "$P/kb_led_suppress" ]; then
            _detail="$_detail；配置已保存，但系统这次没有接受这个值，下次开机会再试一次"
        else
            _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
        fi
    fi
    kb_log "WebUI set-led-suppress：led_suppress -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","led_suppress":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-curr-inc-wait-cycles <0-10>：电流收敛爬升等待周期。只写
# $BK/curr_inc_wait_cycles（service.sh 策略循环每采样读一次，默认 4）；
# 无 ko 参数。越界/非整数拒绝。
cmd_set_curr_inc_wait_cycles() {
    _v=${1:-}
    case "$_v" in ''|*[!0-9]*)
        err_json invalid_value "电流爬升等待周期须为 0~10 的整数"
        exit 1;;
    esac
    _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
    if [ "$_v" -gt 10 ] 2>/dev/null; then
        err_json invalid_value "电流爬升等待周期 ${_v} 超出范围 0~10"
        exit 1
    fi
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/curr_inc_wait_cycles.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/curr_inc_wait_cycles.tmp"
        exit 1
    fi
    if ! mv -f "$BK/curr_inc_wait_cycles.tmp" "$BK/curr_inc_wait_cycles" 2>/dev/null; then
        err_json internal "无法写入 $BK/curr_inc_wait_cycles"
        exit 1
    fi
    kb_log "WebUI set-curr-inc-wait-cycles：curr_inc_wait_cycles -> ${_v}"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","curr_inc_wait_cycles":%s,"applied":true,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jstr "电流爬升等待周期已设为 ${_v}（充电开始后每过 ${_v} 个采样周期才把电流上调一步）")"
}

# _dtbo_guard_on：过压保护是否开启（ko 参数优先，配置文件作后备）。
# 抬高 UFCS 过流上限须先开启过压保护（ko 的 set 处理器同款门禁：
# 看门狗未武装时拒绝非 0 值）。返回 0 = 开启，1 = 关闭/未知。
_dtbo_guard_on() {
    _g=$(rdf_num "$P/kb_ovp_guard" 2>/dev/null || true)
    [ -z "$_g" ] && _g=$(rdf_num "$BK/ovp_guard" 2>/dev/null || true)
    [ "$_g" = "1" ]
}

# _dtbo_write <config名> <ko参数名> <值>：原子写 $BK/<config名>，ko 已加载
# 时同步写参数；返回 0 = ko 已应用，1 = ko 未加载（只改了文件）。
_dtbo_write() {
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$3" > "$BK/$1.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/$1.tmp"
        exit 1
    fi
    if ! mv -f "$BK/$1.tmp" "$BK/$1" 2>/dev/null; then
        err_json internal "无法写入 $BK/$1"
        exit 1
    fi
    if ko_param_write "$2" "$3"; then return 0; fi
    return 1
}

# set-ufcs-ibus-over <0|1000-15000>：UFCS 总线过流上限（DTBO Rank 1）。
# 0 = 恢复原厂值（11000 mA）；其余须在 [1000, 15000]。非 0 值须先开启
# 过压保护（看门狗守护，ko 的 set 处理器同款门禁）。ko 未加载时只改
# 文件（下次开机 service.sh 重放），仍返回 ok（applied=false）。
cmd_set_ufcs_ibus_over() {
    _v=${1:-}
    case "$_v" in ''|*[!0-9]*)
        err_json invalid_value "UFCS 总线过流上限须为 0 或 1000~15000 的整数（mA）"
        exit 1;;
    esac
    _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
    if [ "$_v" != "0" ]; then
        if [ "$_v" -lt 1000 ] 2>/dev/null || [ "$_v" -gt 15000 ] 2>/dev/null; then
            err_json invalid_value "UFCS 总线过流上限 ${_v} 超出范围 1000~15000 mA（0 = 恢复原厂值）"
            exit 1
        fi
        if ! _dtbo_guard_on; then
            err_json invalid_value "须先开启过压保护，才能抬高 UFCS 过流上限（过压保护是抬高上限的安全防线）"
            exit 1
        fi
    fi
    _applied=0
    if _dtbo_write ufcs_ibus_over_ma kb_ufcs_ibus_over_ma "$_v"; then _applied=1; fi
    if [ "$_v" = "0" ]; then
        _detail="已恢复原厂过流上限（11000 mA）"
    else
        _detail="UFCS 总线过流上限已设为 ${_v} mA（设 0 恢复原厂值）"
    fi
    if [ "$_applied" = 0 ]; then
        if [ -e "$P/kb_ufcs_ibus_over_ma" ]; then
            _detail="$_detail；配置已保存，但系统这次没有接受这个值，下次开机会再试一次"
        else
            _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
        fi
    fi
    kb_log "WebUI set-ufcs-ibus-over：ufcs_ibus_over_ma -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","ufcs_ibus_over_ma":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-ufcs-ibat-over <0|1000-15000>：UFCS 电池侧过流上限（DTBO Rank 1，
# 与总线上限一起用；一个值同时写 third 与 oplus 两路）。0 = 恢复原厂值；
# 其余须在 [1000, 15000]；非 0 值须先开启过压保护（同款门禁）。
cmd_set_ufcs_ibat_over() {
    _v=${1:-}
    case "$_v" in ''|*[!0-9]*)
        err_json invalid_value "UFCS 电池侧过流上限须为 0 或 1000~15000 的整数（mA）"
        exit 1;;
    esac
    _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
    if [ "$_v" != "0" ]; then
        if [ "$_v" -lt 1000 ] 2>/dev/null || [ "$_v" -gt 15000 ] 2>/dev/null; then
            err_json invalid_value "UFCS 电池侧过流上限 ${_v} 超出范围 1000~15000 mA（0 = 恢复原厂值）"
            exit 1
        fi
        if ! _dtbo_guard_on; then
            err_json invalid_value "须先开启过压保护，才能抬高 UFCS 过流上限（过压保护是抬高上限的安全防线）"
            exit 1
        fi
    fi
    _applied=0
    if _dtbo_write ufcs_ibat_over_ma kb_ufcs_ibat_over_ma "$_v"; then _applied=1; fi
    if [ "$_v" = "0" ]; then
        _detail="已恢复原厂过流上限"
    else
        _detail="UFCS 电池侧过流上限已设为 ${_v} mA（与总线上限一起用；设 0 恢复原厂值）"
    fi
    if [ "$_applied" = 0 ]; then
        if [ -e "$P/kb_ufcs_ibat_over_ma" ]; then
            _detail="$_detail；配置已保存，但系统这次没有接受这个值，下次开机会再试一次"
        else
            _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
        fi
    fi
    kb_log "WebUI set-ufcs-ibat-over：ufcs_ibat_over_ma -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","ufcs_ibat_over_ma":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-lcf-remove <0|1>：移除低电流满充判断（DTBO Rank 3）。1 = 移除
# （ko 把 UFCS/PPS 的低电流满充策略指针置空，驱动不再因电流过低提前
# 判满充；真实满充判断不受影响）；0 = 恢复原厂行为。只接受 0/1。
cmd_set_lcf_remove() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "低电流满充判断参数须为 0（保留）或 1（移除）"
            exit 1
            ;;
    esac
    _applied=0
    if _dtbo_write lcf_remove kb_lcf_remove "$_v"; then _applied=1; fi
    if [ "$_v" = "1" ]; then
        _detail="低电流满充判断已移除（驱动不再因电流过低提前判满充；真实满充判断不受影响）"
    else
        _detail="低电流满充判断已恢复（原厂行为）"
    fi
    if [ "$_applied" = 0 ]; then
        if [ -e "$P/kb_lcf_remove" ]; then
            _detail="$_detail；配置已保存，但系统这次没有接受这个值，下次开机会再试一次"
        else
            _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
        fi
    fi
    kb_log "WebUI set-lcf-remove：lcf_remove -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","lcf_remove":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-pps-step <0|1000-5000 step 100>：PPS 策略电流（PPS STEP 重投）。
# 0 = 关闭（只投 PPS 最大电流）；其余须在 [1000, 5000] 步进 100，
# 且不得超过 PPS 最大电流（ko 参数 kb_pps_max_ma，读不到时不校验——
# ko 本身不校验上限，超过时实际以最大电流为准）。ko 未加载时只改文件。
# 电流上限是隐藏的安全顶，不再由用户直接调。策略电流（UFCS/PPS/
# SVOOC）单独就能设定并封顶电流；上限只在策略值下方时才起约束作用，
# 所以把它自动顶到额定最大值后，它永不约束策略电流。
# 本函数在每次策略应用 / 开关 / 重放时调用：把三项上限（UFCS /
# fast = 本机设计高 kb_fast_cap_ma，X8U 13700 / Ace 10900；PPS
# 6500 两台同，v1.7 起顶到 ko 天花板；phonecfg15 时为 5000）同时写进 $BK 配置文件与 ko 参数。$BK 文件
# 必须同步归一化：收敛循环以 $BK 文件为目标，旧的低值会让收敛把参
# 数往下拉。cv=0 时 fast/pps 参数不写（投票已取消，保持取消）；
# ufcs_max 参数恒写（它不受 cv 门控）；$BK 文件恒写。永不失败（调用
# 方不检查返回值），老 ko 缺参数时静默跳过。
_kb_limit_max_apply() {
    mkdir -p "$BK" 2>/dev/null
    _cap=$(kb_fast_cap_ma 2>/dev/null || echo 10900)
    printf '%s\n' "$_cap" > "$BK/ufcs_max_ma.tmp" 2>/dev/null && mv -f "$BK/ufcs_max_ma.tmp" "$BK/ufcs_max_ma" 2>/dev/null
    printf '%s\n' 6500 > "$BK/curr_pps_max_ma.tmp" 2>/dev/null && mv -f "$BK/curr_pps_max_ma.tmp" "$BK/curr_pps_max_ma" 2>/dev/null
    printf '%s\n' "$_cap" > "$BK/curr_fast_max_ma.tmp" 2>/dev/null && mv -f "$BK/curr_fast_max_ma.tmp" "$BK/curr_fast_max_ma" 2>/dev/null
    [ -e "$P/kb_ufcs_max_ma" ] && echo "$_cap" > "$P/kb_ufcs_max_ma" 2>/dev/null
    _cv=$(cv_enabled_file)
    if [ "$_cv" = "1" ] && [ -e "$P/kb_curr_apply" ]; then
        [ -e "$P/kb_fast_max_ma" ] && echo "$_cap" > "$P/kb_fast_max_ma" 2>/dev/null
        [ -e "$P/kb_pps_max_ma" ] && echo 6500 > "$P/kb_pps_max_ma" 2>/dev/null
        echo 1 > "$P/kb_curr_apply" 2>/dev/null
    fi
    return 0
}

cmd_set_pps_step() {
    _v=${1:-}
    case "$_v" in ''|*[!0-9]*)
        err_json invalid_value "PPS 策略电流须为 0 或 1000~5000 的整数（mA，步进 100）"
        exit 1;;
    esac
    _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
    if [ "$_v" != "0" ]; then
        if [ "$_v" -lt 1000 ] 2>/dev/null || [ "$_v" -gt 5000 ] 2>/dev/null || [ $(( _v % 100 )) -ne 0 ] 2>/dev/null; then
            err_json invalid_value "PPS 策略电流 ${_v} 超出范围 1000~5000 mA（步进 100，0 = 关闭）"
            exit 1
        fi
        # 先把上限自动顶到最大再校验——旧的低上限不再拦住策略电流。
        _kb_limit_max_apply
        _max=$(rdf_num "$P/kb_pps_max_ma" 2>/dev/null || true)
        [ -z "$_max" ] && _max=$(rdf_num "$BK/curr_pps_max_ma" 2>/dev/null || true)
        # _max=0 = PPS 最大电流未设（无上限投票），不校验；>0 时才校验。
        if [ -n "$_max" ] && [ "$_max" != "0" ] && [ "$_v" -gt "$_max" ] 2>/dev/null; then
            err_json invalid_value "PPS 策略电流 ${_v} mA 不能超过 PPS 最大电流 ${_max} mA"
            exit 1
        fi
    fi
    _applied=0
    if _dtbo_write pps_step_ma kb_pps_step_ma "$_v"; then _applied=1; fi
    if [ "$_v" = "0" ]; then
        _detail="PPS 策略电流已关闭（恢复原厂）"
    else
        _detail="PPS 策略电流已设为 ${_v} mA（充电时每 100ms 重投一次）"
    fi
    if [ "$_applied" = 0 ]; then
        if [ -e "$P/kb_pps_step_ma" ]; then
            _detail="$_detail；配置已保存，但系统这次没有接受这个值，下次开机会再试一次"
        else
            _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
        fi
    fi
    kb_log "WebUI set-pps-step：pps_step_ma -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","pps_step_ma":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-pps-limits-ma <0|5000-6500 step 100>：抬高 PPS 上限。
# 0 = 关闭（PPS 上限恢复原厂值）；其余须在 [5000, 6500] 步进 100。
# 非 0 值须先开启过压保护（同款门禁：抬高上限的安全防线，ko 侧
# -EPERM 同款），且两张上限票不得压住目标：ko 侧（6.12）
# kb_pps_limits_ma_set 在 kb_pps_max_ma / kb_fast_max_ma 落在
# [1, 目标) 时直接 -EINVAL（上限票会把抬升压回去）。与
# set-pps-step 同款写序：原子写 $BK/pps_limits_ma；
# ko 已加载时同步写 kb_pps_limits_ma。ko 未加载时只改文件（下次开机
# service.sh 重放），仍返回 ok（applied=false）。越界/非步进拒绝
# （-EINVAL 风格，绝不钳制）。注意：这是“抬高”不是上限——
# _kb_limit_max_apply 绝不碰 kb_pps_limits_ma。
cmd_set_pps_limits_ma() {
    _v=${1:-}
    case "$_v" in ''|*[!0-9]*)
        err_json invalid_value "PPS 上限须为 0 或 5000~6500 的整数（mA，步进 100）"
        exit 1;;
    esac
    _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
    if [ "$_v" != "0" ]; then
        if [ "$_v" -lt 5000 ] 2>/dev/null || [ "$_v" -gt 6500 ] 2>/dev/null || [ $(( _v % 100 )) -ne 0 ] 2>/dev/null; then
            err_json invalid_value "PPS 上限 ${_v} 超出范围 5000~6500 mA（步进 100，0 = 关闭）"
            exit 1
        fi
        if ! _dtbo_guard_on; then
            err_json invalid_value "须先开启过压保护，才能抬高 PPS 上限（过压保护是抬高上限的安全防线）"
            exit 1
        fi
        # ko 侧同款门禁（6.12）：kb_pps_max_ma / kb_fast_max_ma 在
        # [1, 目标) 区间时 kb_pps_limits_ma_set 直接 -EINVAL（上限
        # 票会压住抬升）。只查 guard 时写入被 ko 拒掉、applied=0，
        # 旧文案却报「ko 未加载」，误导排查（Ace 真机实测：PPS 电
        # 流 5000 时写 6500 连拒三次）。这里先查清并给真实原因。
        # 读不到（ko 未加载且无配置）时不拦，走下面只存配置的路；
        # 上限为 0 = 未设上限票，不拦（同 set-pps-step 校验口径）。
        _pm=$(rdf_num "$P/kb_pps_max_ma" 2>/dev/null || true)
        [ -z "$_pm" ] && _pm=$(rdf_num "$BK/curr_pps_max_ma" 2>/dev/null || true)
        if [ -n "$_pm" ] && [ "$_pm" != "0" ] && [ "$_pm" -lt "$_v" ] 2>/dev/null; then
            err_json invalid_value "PPS 电流现在是 ${_pm} mA，比要抬到的 ${_v} mA 还低，会把这次抬高挡住；先把「PPS 电流」设为 0（不限）或调到不低于 ${_v}，再开这个开关"
            exit 1
        fi
        _fm=$(rdf_num "$P/kb_fast_max_ma" 2>/dev/null || true)
        [ -z "$_fm" ] && _fm=$(rdf_num "$BK/curr_fast_max_ma" 2>/dev/null || true)
        if [ -n "$_fm" ] && [ "$_fm" != "0" ] && [ "$_fm" -lt "$_v" ] 2>/dev/null; then
            err_json invalid_value "快充电流上限现在是 ${_fm} mA，比要抬到的 ${_v} mA 还低，会把这次抬高挡住；先把快充电流上限调到不低于 ${_v}（或设为 0 不限），再开这个开关"
            exit 1
        fi
    fi
    _applied=0
    if _dtbo_write pps_limits_ma kb_pps_limits_ma "$_v"; then _applied=1; fi
    if [ "$_v" = "0" ]; then
        _detail="PPS 上限已恢复原厂值"
    else
        _detail="PPS 上限已抬高到 ${_v} mA（下次协商时生效；进行中的会话需插拔充电器后重新协商）"
    fi
    if [ "$_applied" = 0 ]; then
        if [ -e "$P/kb_pps_limits_ma" ]; then
            _detail="$_detail；配置已保存，但系统这次没有接受这个值，下次开机会再试一次"
        else
            _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
        fi
    fi
    kb_log "WebUI set-pps-limits-ma：pps_limits_ma -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","pps_limits_ma":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-ufcs-step <mA>：UFCS 电流下限（STEP_VOTER 周期重投）。
# 与 set-fv 同款写序：原子写 $BK/ufcs_step_ma；ko 已加载
# （kb_ufcs_step_ma 存在）时同步写参数（ko 的 set 处理器立即启动
# 周期重投 worker，每 100ms 以 STEP_VOTER 名义重投一次；写 0 时
# worker 停止，策略在 500ms 内把 STEP_VOTER 投回 8500）。
# ko 未加载时只改文件（下次开机 service.sh 重放），仍返回 ok
# （applied=false）。范围：0 = 停（不重投，策略原样工作）；其余须在
# [8500,10000] 步进 100（上限 10000 是 10A，STEP+IMP 一起重投；下限 8500
# 是策略 level 2 的值），越界/非步进拒绝（-EINVAL 风格，绝不钳制）。
# 应用电流下限时同时把三项电流上限自动顶到额定最大值（隐藏的
# 安全顶，见 _kb_limit_max_apply），上限不再约束电流下限。
# 设非 0 值与放宽内部温度限流互斥：按「自动让路」先关掉放宽
# 限流再设本项（见函数内注），与 set-thermal-table-rw 对称。
cmd_set_ufcs_step() {
    _v=${1:-}
    case "$_v" in ''|*[!0-9]*)
        err_json invalid_value "UFCS 电流下限须为 0（停）或 [8500,10000] 的整数（步进 100）"
        exit 1;;
    esac
    _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
    if [ "$_v" -ne 0 ] 2>/dev/null; then
        _bad=0
        [ "$_v" -lt 8500 ] 2>/dev/null && _bad=1
        [ "$_v" -gt 10000 ] 2>/dev/null && _bad=1
        [ $(( _v % 100 )) -ne 0 ] 2>/dev/null && _bad=1
        if [ "$_bad" = 1 ]; then
            err_json invalid_value "UFCS 电流下限 ${_v} 超出范围 8500~10000（步进 100）"
            exit 1
        fi
    fi
    # 与放宽内部温度限流互斥（ko 硬规则：kb_ufcs_step_ma 非 0 时
    # kb_thermal_table_rw=1 存不进去，见 set-thermal-table-rw 的
    # 让路）。「自动让路」对称方向：设非 0 值时若放宽限流还开
    # 着（ko 参数或配置任一为 1），先按它自己的写序关掉
    # （_dtbo_write：原子写配置 0 + 同步写参数 0），回读确认
    # 两边都已关再继续设本项；关不掉则报错中止，本项不落盘。
    # 两边配置始终收敛到只有一边开着。
    _yielded=0
    if [ "$_v" != "0" ]; then
        _tt_p=$(rdf_num "$P/kb_thermal_table_rw" 2>/dev/null || true)
        _tt_f=$(rdf_num "$BK/thermal_table_rw" 2>/dev/null || true)
        if [ "$_tt_p" = "1" ] || [ "$_tt_f" = "1" ]; then
            _dtbo_write thermal_table_rw kb_thermal_table_rw 0
            _tt_rb=$(rdf_num "$P/kb_thermal_table_rw" 2>/dev/null || true)
            _tt_fr=$(rdf_num "$BK/thermal_table_rw" 2>/dev/null || true)
            if [ "$_tt_rb" = "1" ] || [ "$_tt_fr" != "0" ]; then
                err_json internal "自动关闭放宽内部温度限流失败，已中止：UFCS 电流下限未改动"
                exit 1
            fi
            _yielded=1
            kb_log "WebUI set-ufcs-step：与放宽内部温度限流互斥，已自动关闭放宽限流（原参数 ${_tt_p:-?} / 原配置 ${_tt_f:-?}）"
        fi
    fi
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/ufcs_step_ma.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/ufcs_step_ma.tmp"
        exit 1
    fi
    if ! mv -f "$BK/ufcs_step_ma.tmp" "$BK/ufcs_step_ma" 2>/dev/null; then
        err_json internal "无法写入 $BK/ufcs_step_ma"
        exit 1
    fi
    _kb_limit_max_apply
    _applied=0
    if [ -e "$P/kb_ufcs_step_ma" ]; then
        echo "$_v" > "$P/kb_ufcs_step_ma" 2>/dev/null
        _applied=1
    fi
    _param=$(rdf_num "$P/kb_ufcs_step_ma" 2>/dev/null || true)
    if [ "$_v" = "0" ]; then
        _detail="已停止 UFCS 电流下限重投（策略在 500ms 内投回 8500）"
        [ "$_applied" = 0 ] && _detail="已保存：停止 UFCS 电流下限重投（ko 未加载，下次开机生效）"
    elif [ "$_applied" = 1 ]; then
        _detail="已应用 UFCS 电流下限：${_v} mA（每 100ms 重投一次；只在 UFCS 充电时生效）"
    else
        _detail="已保存 UFCS 电流下限：${_v} mA（ko 未加载，下次开机生效）"
    fi
    if [ "$_yielded" = "1" ]; then
        _detail="${_detail}；放宽内部温度限流与它不能同时开，已自动关闭"
    fi
    kb_log "WebUI set-ufcs-step：ufcs_step_ma=${_v}（applied=${_applied}，kb_ufcs_step_ma=${_param:-?}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","ufcs_step_ma":%s,"ufcs_step_param":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jnum "$_param")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-vooc-resend <0|1>：SVOOC 满血重发总开关。
# 与 set-ufcs-step 同款写序：原子写 $BK/vooc_resend；ko 已加载
# （kb_vooc_resend 存在）时同步写参数（ko 的 set 处理器立即启动
# 100ms 周期重发 worker；写 0 时 worker 停止并恢复抬高过的字段）。
# ko 未加载时只改文件（下次开机 service.sh 重放），仍返回 ok
# （applied=false）。只接受 0/1，其余拒绝（绝不钳制）。
# 开启重发时同时把三项电流上限自动顶到额定最大值（隐藏的
# 安全顶，见 _kb_limit_max_apply），上限不再约束重发电流。
cmd_set_vooc_resend() {
    _v=${1:-}
    case "$_v" in 0|1) ;;
        *)
        err_json invalid_value "SVOOC 满血重发只接受 0（关）或 1（开）"
        exit 1;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/vooc_resend.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/vooc_resend.tmp"
        exit 1
    fi
    if ! mv -f "$BK/vooc_resend.tmp" "$BK/vooc_resend" 2>/dev/null; then
        err_json internal "无法写入 $BK/vooc_resend"
        exit 1
    fi
    if [ "$_v" = "1" ]; then _kb_limit_max_apply; fi
    _applied=0
    if [ -e "$P/kb_vooc_resend" ]; then
        echo "$_v" > "$P/kb_vooc_resend" 2>/dev/null
        _applied=1
    fi
    _param=$(rdf_num "$P/kb_vooc_resend" 2>/dev/null || true)
    if [ "$_v" = "0" ]; then
        _detail="已停止 SVOOC 满血重发（已恢复抬高过的字段）"
        [ "$_applied" = 0 ] && _detail="已保存：停止 SVOOC 满血重发（ko 未加载，下次开机生效）"
    elif [ "$_applied" = 1 ]; then
        _detail="已开启 SVOOC 满血重发（每 100ms 重发一次；只在 SVOOC 充电时生效；须同时开壳温锁定，否则温度一高还是会降档）"
    else
        _detail="已保存 SVOOC 满血重发：开（ko 未加载，下次开机生效）"
    fi
    kb_log "WebUI set-vooc-resend：vooc_resend=${_v}（applied=${_applied}，kb_vooc_resend=${_param:-?}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","vooc_resend":%s,"vooc_resend_param":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jnum "$_param")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-vooc-curve-boost <0|1>：SVOOC 曲线提速总开关（phonecfg22）。
# 与 set-vooc-resend 同款写序：原子写 $BK/vooc_curve_boost；ko 已加载
# （kb_vooc_curve_boost 存在）时同步写参数（ko 的 set 处理器立即改写
# 曲线表 + current_default；写 0 立即恢复原厂曲线）。ko 未加载时只改
# 文件（下次开机 service.sh 重放），仍返回 ok（applied=false）。
# 只接受 0/1，其余拒绝（绝不钳制）。Ace 的 ko 没有这个参数：
# [ -e ] 守卫使它只保存文件、applied=false，不报错。
cmd_set_vooc_curve_boost() {
    _v=${1:-}
    case "$_v" in 0|1) ;;
        *)
        err_json invalid_value "SVOOC 曲线提速只接受 0（关）或 1（开）"
        exit 1;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/vooc_curve_boost.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/vooc_curve_boost.tmp"
        exit 1
    fi
    if ! mv -f "$BK/vooc_curve_boost.tmp" "$BK/vooc_curve_boost" 2>/dev/null; then
        err_json internal "无法写入 $BK/vooc_curve_boost"
        exit 1
    fi
    _applied=0
    if [ -e "$P/kb_vooc_curve_boost" ]; then
        echo "$_v" > "$P/kb_vooc_curve_boost" 2>/dev/null
        _applied=1
    fi
    _param=$(rdf_num "$P/kb_vooc_curve_boost" 2>/dev/null || true)
    if [ "$_v" = "0" ]; then
        _detail="已关闭 SVOOC 曲线提速（曲线已恢复原厂，电流回到约 9.1A 上限）"
        [ "$_applied" = 0 ] && _detail="已保存：关闭 SVOOC 曲线提速（ko 未加载或不支持，下次开机生效）"
    elif [ "$_applied" = 1 ]; then
        _detail="已开启 SVOOC 曲线提速（低电量时电流上限按下面设的值走；插着线开启也可以，下一次插线效果最完整）"
    else
        _detail="已保存 SVOOC 曲线提速：开（ko 未加载或不支持，下次开机生效）"
    fi
    kb_log "WebUI set-vooc-curve-boost：vooc_curve_boost=${_v}（applied=${_applied}，kb_vooc_curve_boost=${_param:-?}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","vooc_curve_boost":%s,"vooc_curve_boost_param":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jnum "$_param")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-vooc-curve-max <9100-12000>：SVOOC 曲线提速上限（mA，phonecfg22）。
# 页面/文件层用 mA，ko 参数 kb_vooc_curve_max 是 100mA 档位（91–120），
# 写入时 /100。只接受 9100–12000 且为 100 的倍数，其余拒绝（绝不钳制；
# ko 侧对参数本身还有一层 [91,120] 钳制兜底）。建议值 10000（10.0A，
# 正好是 150W 头 SVOOC 的设计档）；调大充得更快但发热更大，调小更稳。
cmd_set_vooc_curve_max() {
    _v=${1:-}
    case "$_v" in ''|*[!0-9]*)
        err_json invalid_value "提速上限必须是整数 mA（9100–12000）"
        exit 1;;
    esac
    if [ "$_v" -lt 9100 ] || [ "$_v" -gt 12000 ] || [ $((_v % 100)) -ne 0 ]; then
        err_json invalid_value "提速上限只接受 9100–12000 mA 且为 100 的倍数（建议 10000）"
        exit 1
    fi
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/vooc_curve_max_ma.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/vooc_curve_max_ma.tmp"
        exit 1
    fi
    if ! mv -f "$BK/vooc_curve_max_ma.tmp" "$BK/vooc_curve_max_ma" 2>/dev/null; then
        err_json internal "无法写入 $BK/vooc_curve_max_ma"
        exit 1
    fi
    _applied=0
    if [ -e "$P/kb_vooc_curve_max" ]; then
        echo $((_v / 100)) > "$P/kb_vooc_curve_max" 2>/dev/null
        _applied=1
    fi
    _param=$(rdf_num "$P/kb_vooc_curve_max" 2>/dev/null || true)
    if [ "$_applied" = 1 ]; then
        _detail="已应用提速上限：${_v} mA（提速开关打开时生效；调大充得更快、发热更大，调小更稳）"
    else
        _detail="已保存提速上限：${_v} mA（ko 未加载或不支持，下次开机生效）"
    fi
    kb_log "WebUI set-vooc-curve-max：vooc_curve_max_ma=${_v}（applied=${_applied}，kb_vooc_curve_max=${_param:-?}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","vooc_curve_max_ma":%s,"vooc_curve_max_param":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jnum "$_param")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-thermal <field> <value>：温控配置（Phase B + V12 四模式温控）。
# field：spoof（伪装总开关 0/1）、
#   high_c（高温墙/极限温控温度 decidegrees，350–550，即 35.0–55.0°C）、
#   limit_c（high_c 的别名，同文件）、
#   aggr|aggressive（积极温控 0/1，>9A 时高温墙再降 5°C）、
#   comfort_on（舒适温控开关 0/1，默认 1）、
#   comfort_c（舒适温控温度 decidegrees，350–450，即 35.0–45.0°C，默认 420）、
#   limit_on（极限温控开关 0/1，默认 1）、
#   night_on（夜间舒适模式开关 0/1，默认 0）、
#   night_start|night_end（夜间时段，HH:MM 或 0~1439 分钟；存盘 HHMM，
#   默认 22:00/07:00，即 2200/700；start > end 即跨午夜）。
# 设置契约（ko-feature 的墙机制读同一份文件；kb_httpd 的 status 也上报同一份）：
#   $BK/thermal_comfort_on（0/1，缺失=1）、$BK/thermal_comfort_c（decidegrees，缺失=420）、
#   $BK/thermal_limit_on（0/1，缺失=1）、$BK/thermal_high_c（极限墙，缺失=550，见 thermal_info）、
#   $BK/thermal_night_on（0/1，缺失=0）、$BK/thermal_night_start（HHMM，缺失=2200）、
#   $BK/thermal_night_end（HHMM，缺失=700）、$BK/thermal_aggr_on（0/1，缺失=0）。
#   夜间的起止以 HHMM 存盘（22:00=2200，07:00=700；start > end 即跨午夜，
#   与 service.sh kb_thermal_night_active 的读法一致；status 上报的也是 HHMM）。
#   真实电量：k_battle 已有等价实现，不另设后端开关——显示切换是前端
#   localStorage kb_soc_mode（ui 默认/chip），系统级是 service.sh 的
#   chip_soc->capacity 绑定（默认开，touch $BK/no_real_soc 关闭）；status
#   已同时上报 ui_soc 与 chip_soc，故无需新增字段。
# 硬校验：越界/非数字一律拒绝（-EINVAL 风格，绝不钳制）。舒适温度高于
# 极限温度、或极限温度低于舒适温度时同样拒绝（双向校验，与当前另一墙
# 的已存值比较，缺失时按默认 420/550 算）。
# 写序：原子写 $BK/thermal_<field>；spoof=1 时清看门狗标记、启动
#   循环并立即绑定一次（即刻生效，无需重启）；spoof=0 时停止循环并
#   解绑。墙/开关改动只需写文件，循环下轮即采用。
# ko 与温控无关（纯用户态），故无 ko 未加载分支。
cmd_set_thermal() {
    _field=${1:-}; _v=${2:-}
    case "$_field" in
        spoof|aggr|aggressive|comfort_on|limit_on|night_on)
            case "$_v" in 0|1) ;; *)
                err_json invalid_value "thermal ${_field} 参数须为 0 或 1"
                exit 1;;
            esac
            case "$_field" in
                spoof) _file="thermal_spoof_on" ;;
                aggr|aggressive) _file="thermal_aggr_on" ;;
                comfort_on) _file="thermal_comfort_on" ;;
                limit_on) _file="thermal_limit_on" ;;
                night_on) _file="thermal_night_on" ;;
            esac
            ;;
        fake_mode)
            case "$_v" in 0|1) ;; *)
                err_json invalid_value "thermal fake_mode 参数须为 0 或 1（0=跟随极限温度，1=固定温度）"
                exit 1;;
            esac
            _file="thermal_fake_mode"
            ;;
        fake_c)
            case "$_v" in ''|*[!0-9]*)
                err_json invalid_value "固定温度须为 200~600 的整数（decidegrees，即 20.0~60.0°C）"
                exit 1;;
            esac
            _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
            if [ "$_v" -lt 200 ] 2>/dev/null || [ "$_v" -gt 600 ] 2>/dev/null; then
                err_json invalid_value "固定温度 ${_v} 超出范围 200~600（20.0~60.0°C）"
                exit 1
            fi
            _file="thermal_fake_c"
            ;;
        comfort_c)
            case "$_v" in ''|*[!0-9]*)
                err_json invalid_value "舒适温控温度须为 350~450 的整数（decidegrees，即 35.0~45.0°C）"
                exit 1;;
            esac
            _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
            if [ "$_v" -lt 350 ] 2>/dev/null || [ "$_v" -gt 450 ] 2>/dev/null; then
                err_json invalid_value "舒适温控温度 ${_v} 超出范围 350~450（35.0~45.0°C）"
                exit 1
            fi
            # 舒适温度不能高于极限温度（否则舒适墙永远够不着，等于没设）：
            # 与当前极限墙（缺失=550）比较，高于即拒绝，不钳制。
            _hc=$(rdf_num "$BK/thermal_high_c" 2>/dev/null || true)
            case "$_hc" in ''|*[!0-9]*) _hc=550 ;; esac
            if [ "$_v" -gt "$_hc" ] 2>/dev/null; then
                err_json invalid_value "舒适温控温度 ${_v} 高于极限温控温度 ${_hc}（舒适温度不能高于极限温度）"
                exit 1
            fi
            _file="thermal_comfort_c"
            ;;
        high_c|limit_c)
            case "$_v" in ''|*[!0-9]*)
                err_json invalid_value "极限温度须为 350~550 的整数（decidegrees，即 35.0~55.0°C）"
                exit 1;;
            esac
            _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
            if [ "$_v" -lt 350 ] 2>/dev/null || [ "$_v" -gt 550 ] 2>/dev/null; then
                err_json invalid_value "极限温度 ${_v} 超出范围 350~550（35.0~55.0°C）"
                exit 1
            fi
            # 极限温度不能低于舒适温度（与 comfort_c 分支同款双向校验）：
            # 与当前舒适温度（缺失=420）比较，低于即拒绝，不钳制。
            _cc=$(rdf_num "$BK/thermal_comfort_c" 2>/dev/null || true)
            case "$_cc" in ''|*[!0-9]*) _cc=420 ;; esac
            if [ "$_v" -lt "$_cc" ] 2>/dev/null; then
                err_json invalid_value "极限温控温度 ${_v} 低于舒适温控温度 ${_cc}（极限温度不能低于舒适温度）"
                exit 1
            fi
            _file="thermal_high_c"
            ;;
        night_start|night_end)
            # 接受 "HH:MM" 或纯分钟数（0~1439）；一律存盘为 HHMM 整数
            # （22:00=2200，07:00=700）——service.sh 的墙机制
            # kb_thermal_night_active 按 HHMM 读同一文件（date +%H%M
            # 对比；start > end 即跨午夜），故 setter 必须存 HHMM。
            # 返回的 value 也是 HHMM（前端按 HHMM 格式化显示）。
            case "$_v" in
                *:*)
                    _hh=${_v%%:*}; _mm=${_v##*:}
                    case "$_hh" in ''|*[!0-9]*) err_json invalid_value "夜间时间须为 HH:MM（如 22:00）或 0~1439 分钟"; exit 1;; esac
                    case "$_mm" in ''|*[!0-9]*) err_json invalid_value "夜间时间须为 HH:MM（如 22:00）或 0~1439 分钟"; exit 1;; esac
                    _hh=$(printf '%s' "$_hh" | sed 's/^0*//'); [ -n "$_hh" ] || _hh=0
                    _mm=$(printf '%s' "$_mm" | sed 's/^0*//'); [ -n "$_mm" ] || _mm=0
                    if [ "$_hh" -gt 23 ] 2>/dev/null || [ "$_mm" -gt 59 ] 2>/dev/null; then
                        err_json invalid_value "夜间时间 ${_v} 非法（小时 0~23，分钟 0~59）"
                        exit 1
                    fi
                    _v=$((_hh * 100 + _mm))
                    ;;
                ''|*[!0-9]*)
                    err_json invalid_value "夜间时间须为 HH:MM（如 22:00）或 0~1439 分钟"
                    exit 1;;
                *)
                    _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
                    if [ "$_v" -gt 1439 ] 2>/dev/null; then
                        err_json invalid_value "夜间时间 ${_v} 超出范围 0~1439 分钟"
                        exit 1
                    fi
                    # 分钟数 → HHMM（1320 分钟 = 22:00 → 2200）。
                    _v=$((_v / 60 * 100 + _v % 60))
                    ;;
            esac
            _file="thermal_${_field}"
            ;;
        *)
            err_json invalid_value "thermal field 须为 spoof|high_c|limit_c|aggr|aggressive|comfort_on|comfort_c|limit_on|night_on|night_start|night_end|fake_mode|fake_c"
            exit 1;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/$_file.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/$_file.tmp"
        exit 1
    fi
    if ! mv -f "$BK/$_file.tmp" "$BK/$_file" 2>/dev/null; then
        err_json internal "无法写入 $BK/$_file"
        exit 1
    fi
    # phonecfg14：高温墙变更同步 ko 硬截止参数（夹到 450~550，与
    # service.sh 开机重放同款钳制），CV 悬置/抬流撤销即时跟随。
    if [ "$_file" = "thermal_high_c" ] && [ -w "$P/kb_thermal_hard_c" ]; then
        _hc=$_v
        [ "$_hc" -lt 450 ] 2>/dev/null && _hc=450
        [ "$_hc" -gt 550 ] 2>/dev/null && _hc=550
        printf '%s' "$_hc" > "$P/kb_thermal_hard_c" 2>/dev/null
    fi
    _applied=0
    if [ "$_field" = "spoof" ]; then
        if [ "$_v" = "1" ]; then
            rm -f "$BK/thermal_watchdog_tripped" 2>/dev/null
            if [ -f "$MODDIR/service.sh" ]; then
                sh "$MODDIR/service.sh" thermal-start >/dev/null 2>&1
                sh "$MODDIR/service.sh" thermal-bind-once >/dev/null 2>&1
            fi
            _applied=1
            _detail="温控伪装已开启（循环已启动，伪装即刻生效）"
        else
            if [ -f "$MODDIR/service.sh" ]; then
                sh "$MODDIR/service.sh" thermal-stop >/dev/null 2>&1
            fi
            _applied=1
            _detail="温控伪装已关闭（已解绑，恢复真实壳温）"
        fi
    else
        # 非 spoof 字段：配置文件已原子写入，温控循环每 5s 重读配置，
        # 下个周期即生效，故同样记为已应用（之前漏设 _applied=1，
        # 导致 aggr/high_c 等上报 applied=0 的假失败）。
        _applied=1
        case "$_field" in
            night_start|night_end)
                _detail="温控配置已保存：${_field}=$(printf '%02d:%02d' $((_v / 100)) $((_v % 100)))"
                ;;
            *)
                _detail="温控配置已保存：${_field}=${_v}"
                ;;
        esac
    fi
    kb_log "WebUI set-thermal：${_field} -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","field":%s,"value":%s,"applied":%s,"detail":%s}\n' \
        "$(jstr "$_field")" "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-thermal-table-rw <0|1>：放宽内部温度限流。
# 1 = 驱动内部的温度墙跟着舒适/极限温度走（ko 侧按编译期常量抬高
# 各档电流上限）；0 = 恢复原厂温度墙。只接受 0/1。
# 开启（1）须先开启过压保护（同款门禁，ko 侧 -EPERM 同款）；Ace 上
# ko 拒绝启用（CGCL 覆盖，table_state=2），此时写参数会被 ko 拒绝，
# 读回不一致报 warn（不假装成功）。与 set-lcf-remove 同款写序：
# 原子写 $BK/thermal_table_rw；ko 已加载时同步写 kb_thermal_table_rw。
# 开启（1）与 UFCS 电流下限互斥（ko 侧 =1 被拒）：按「自动让路」
# 处理——下限开着时先顺手关掉它再开本项（见函数内注），两边
# 配置始终收敛到只有一边开着。
cmd_set_thermal_table_rw() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "内部温度限流参数须为 0（原厂限流）或 1（放宽限流）"
            exit 1
            ;;
    esac
    if [ "$_v" = "1" ] && ! _dtbo_guard_on; then
        err_json invalid_value "须先开启过压保护，才能放宽内部温度限流"
        exit 1
    fi
    # 与 UFCS 电流下限互斥（ko 硬规则：kb_ufcs_step_ma 非 0 时
    # kb_thermal_table_rw_set 拒绝 =1，-EINVAL——UFCS 策略电流
    # 重投与降额表放宽不能同时在场）。用户方针是「自动让路」：
    # 后开的赢。开启本项时若下限还开着（ko 参数或配置任一非
    # 0），先按 set-ufcs-step 的同款写序把它关掉（参数写 0 并
    # 回读确认 + 原子写配置 0），再照原流程开本项；两边配置
    # 始终收敛到只有一边开着。关不掉（参数写不进/回读不符）
    # 才报错中止——此时本项尚未落盘、下限未动，不保存任何
    # 一边。下限本来就关着（含 ko 未加载且无配置）时不触发
    # 让路，走原流程。
    _yielded=0
    if [ "$_v" = "1" ]; then
        _us_p=$(rdf_num "$P/kb_ufcs_step_ma" 2>/dev/null || true)
        _us_f=$(rdf_num "$BK/ufcs_step_ma" 2>/dev/null || true)
        case "$_us_p" in ''|0) _us_p=0 ;; esac
        case "$_us_f" in ''|0) _us_f=0 ;; esac
        if [ "$_us_p" != "0" ] || [ "$_us_f" != "0" ]; then
            if [ -e "$P/kb_ufcs_step_ma" ]; then
                if ! ko_param_write kb_ufcs_step_ma 0; then
                    err_json internal "自动关闭 UFCS 电流下限失败（参数写不进去），已中止：两项都未改动"
                    exit 1
                fi
                _us_rb=$(rdf_num "$P/kb_ufcs_step_ma" 2>/dev/null || true)
                if [ "$_us_rb" != "0" ]; then
                    err_json internal "自动关闭 UFCS 电流下限失败（回读 ${_us_rb:-空}，期望 0），已中止：两项都未改动"
                    exit 1
                fi
            fi
            mkdir -p "$BK" 2>/dev/null
            if ! printf '0\n' > "$BK/ufcs_step_ma.tmp" 2>/dev/null || ! mv -f "$BK/ufcs_step_ma.tmp" "$BK/ufcs_step_ma" 2>/dev/null; then
                err_json internal "自动关闭 UFCS 电流下限失败（配置写不进去），已中止开启本项"
                exit 1
            fi
            _yielded=1
            kb_log "WebUI set-thermal-table-rw：与 UFCS 电流下限互斥，已自动关闭 UFCS 电流下限（原参数 ${_us_p} / 原配置 ${_us_f}）"
        fi
    fi
    _applied=0
    if _dtbo_write thermal_table_rw kb_thermal_table_rw "$_v"; then _applied=1; fi
    _param=$(rdf_num "$P/kb_thermal_table_state" 2>/dev/null || true)
    if [ "$_v" = "1" ]; then
        _detail="内部温度限流已放宽（驱动内部的限流跟着舒适/极限温度走）"
    else
        _detail="内部温度限流已恢复原厂值"
    fi
    if [ "$_yielded" = "1" ]; then
        _detail="内部温度限流已放宽；UFCS 电流下限与它不能同时开，已自动关闭"
    fi
    if [ "$_param" = "2" ]; then
        _detail="$_detail；但本机拒绝启用（内部温度限流未放宽）"
    fi
    if [ "$_applied" = 0 ]; then
        if [ -e "$P/kb_thermal_table_rw" ]; then
            _detail="$_detail；配置已保存，但系统这次没有接受这个值，下次开机会再试一次"
        else
            _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
        fi
    fi
    kb_log "WebUI set-thermal-table-rw：thermal_table_rw -> ${_v}（applied=${_applied}，kb_thermal_table_state=${_param:-?}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","thermal_table_rw":%s,"table_state":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jnum "$_param")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# ===== v6 双总开关：极速充电 / 夜间模式 =================================
# 预置表在 log.sh 的 kb_profile_table（单一定因，webui 即时应用 /
# service.sh 开机收敛 / 极速尾段切换三处共用数值）。总开关标记
# $BK/profile_turbo、$BK/profile_night（0/1）：开一个先清另一个的
# 标记（只清标记，不回滚对方成员——成员随即被本表整组覆盖），再
# 逐项按各功能现有的正规写序落盘+写参数；任一关键项失败 -> 报错
# 并点名卡住的项，已写成的项不回滚、标记不置 1（状态诚实）。
# 关总开关 = 只清本标记，不还原任何成员设置（文案明示）。
# 写序原语与各 setter 的区别：_dtbo_write 在文件写失败时直接
# err_json+exit，无法点名是哪一项，故这里用返回码版 _pf_pair。
_pf_file() {
    mkdir -p "$BK" 2>/dev/null
    printf '%s\n' "$2" > "$BK/$1.tmp" 2>/dev/null || return 1
    mv -f "$BK/$1.tmp" "$BK/$1" 2>/dev/null || return 1
    return 0
}
# 参数节点缺失 = ko 未加载，只落配置视为成功（与各 setter 口径
# 一致，下次开机 service.sh 重放）；节点存在但写失败 = 真失败。
_pf_param() {
    [ -e "$P/$1" ] || return 0
    ko_param_write "$1" "$2"
}
_pf_pair() {
    _pf_file "$1" "$3" || return 1
    _pf_param "$2" "$3"
}
_pf_label() {
    case "$1" in
        ovp_guard) printf '过压保护' ;;
        ovp_limit_mv) printf '过压保护上限' ;;
        caps_max) printf '电流上限拉满' ;;
        curr_max) printf '充电电流上限' ;;
        ufcs_max_ma) printf 'UFCS 电流上限' ;;
        pps_limits_ma) printf 'PPS 上限抬高' ;;
        pps_step_ma) printf 'PPS 策略电流' ;;
        vooc_target_ma) printf 'SVOOC 目标电流' ;;
        vooc_curve_max_ma) printf 'SVOOC 提速上限' ;;
        vooc_curve_boost) printf 'SVOOC 曲线提速' ;;
        vooc_resend) printf 'SVOOC 满血重发' ;;
        cv_ctrl) printf '恒压管理总开关' ;;
        cv_max_ma) printf '恒压段电流上限' ;;
        cv_tc_full_ma) printf '涓流补电电流' ;;
        cv_abs_soc) printf '恒压收尾介入点' ;;
        cv_abs_mode) printf '恒压律（绝对电压）' ;;
        fv_mv) printf '满充电压' ;;
        fv_raise_mv) printf '满充电压抬升' ;;
        fv_limits_mv) printf '满充上限抬高' ;;
        ufcs_step_ma) printf 'UFCS 电流下限' ;;
        curve_vote) printf '电量温度曲线限流' ;;
        thermal_table_rw) printf '放宽内部温度限流' ;;
        thermal_remove_on) printf '去温控总开关' ;;
        tbat_pin) printf '壳温锁定' ;;
        batt_spoof_on) printf '电池温度伪装' ;;
        th_comfort_on) printf '舒适温控开关' ;;
        th_comfort_c) printf '舒适温控温度' ;;
        th_limit_on) printf '极限温控开关' ;;
        th_high_c) printf '极限温控温度' ;;
        th_aggr_on) printf '积极温控' ;;
        th_night_on) printf '夜间舒适模式' ;;
        official_full_mode) printf '官方充满保持' ;;
        curr_convergence) printf '电流收敛' ;;
        curr_override) printf '充电电流增强' ;;
        proto_pref) printf '协议优先（SVOOC）' ;;
        chg_auto_reset) printf '充电器自动复位' ;;
        *) printf '%s' "$1" ;;
    esac
}
# _pf_member <键> <值> [值2]：按该功能现有的正规写序应用一项；
# 成功 0、失败 1（不 exit、不出 JSON，点名交给调用方）。
_pf_member() {
    _pm_k=$1; _pm_v=${2:-}; _pm_v2=${3:-}
    case "$_pm_k" in
        ovp_guard) _pf_pair ovp_guard kb_ovp_guard "$_pm_v" ;;
        ovp_limit_mv) _pf_pair ovp_limit_mv kb_ovp_limit_mv "$_pm_v" ;;
        caps_max)
            # 三项电流上限顶到额定最大值：该 helper 是模块自己的
            # 归一化写序（永不失败，老 ko 缺参数静默跳过）。
            _kb_limit_max_apply
            return 0
            ;;
        curr_max)
            _pf_file curr_fast_max_ma "$_pm_v" || return 1
            _pf_file curr_pps_max_ma "$_pm_v2" || return 1
            if [ "$(cv_enabled_file)" = "1" ] && [ -e "$P/kb_curr_apply" ]; then
                _pf_param kb_fast_max_ma "$_pm_v" || return 1
                _pf_param kb_pps_max_ma "$_pm_v2" || return 1
                _pf_param kb_curr_apply 1 || return 1
            fi
            return 0
            ;;
        ufcs_max_ma) _pf_pair ufcs_max_ma kb_ufcs_max_ma "$_pm_v" ;;
        pps_limits_ma) _pf_pair pps_limits_ma kb_pps_limits_ma "$_pm_v" ;;
        pps_step_ma) _pf_pair pps_step_ma kb_pps_step_ma "$_pm_v" ;;
        vooc_target_ma) _pf_pair vooc_target_ma kb_vooc_target_ma "$_pm_v" ;;
        vooc_curve_max_ma)
            _pf_file vooc_curve_max_ma "$_pm_v" || return 1
            _pf_param kb_vooc_curve_max $((_pm_v / 100))
            ;;
        vooc_curve_boost) _pf_pair vooc_curve_boost kb_vooc_curve_boost "$_pm_v" ;;
        vooc_resend) _pf_pair vooc_resend kb_vooc_resend "$_pm_v" ;;
        cv_ctrl) _pf_pair cv_ctrl kb_cv_ctrl "$_pm_v" ;;
        cv_max_ma) _pf_pair cv_max_ma kb_cv_max_ma "$_pm_v" ;;
        cv_tc_full_ma) _pf_pair cv_tc_full_ma kb_cv_tc_full_ma "$_pm_v" ;;
        cv_abs_soc) _pf_pair cv_abs_soc kb_cv_abs_soc "$_pm_v" ;;
        cv_abs_mode) _pf_pair cv_abs_mode kb_cv_abs_mode "$_pm_v" ;;
        fv_mv)
            _pf_file fv_mv "$_pm_v" || return 1
            if [ "$(cv_enabled_file)" = "1" ] && [ -e "$P/kb_fv_apply" ]; then
                _pf_param kb_fv_mv "$_pm_v" || return 1
                _pf_param kb_fv_apply 1 || return 1
            fi
            return 0
            ;;
        fv_raise_mv)
            # ui3：极速满充抬升（仅极速表带此成员，值 4550——
            # Ace ko kb_fv_mv_set 合法域 [4400,4570] 步进 10，
            # 4550 合法；且 ko setter 本身亦要求 kb_ovp_guard=1）。
            # 本臂再查一遍护栏（先参数回读、缺失再查文件，与
            # curr_override 臂同款）：不过 -> 大声记日志、按不
            # 抬升处理（fv 写 0 撤票，与 fv_mv 0 同语义）、返回
            # 成功——绝不因这一项打断整表应用。
            _guard=$(rdf_num "$P/kb_ovp_guard" 2>/dev/null || true)
            case "$_guard" in ''|*[!0-9]*)
                _guard=$(rdf_num "$BK/ovp_guard" 2>/dev/null || true)
                case "$_guard" in ''|*[!0-9]*) _guard=0 ;; esac ;;
            esac
            _fv_v=$_pm_v
            if [ "$_guard" != "1" ]; then
                kb_log "⚠️ 满充电压抬升被拒绝：kb_ovp_guard 未开启（参数/文件均非 1），本次按不抬升处理（fv_mv=0，不钉满充）"
                _fv_v=0
            fi
            _pf_file fv_mv "$_fv_v" || return 1
            if [ "$(cv_enabled_file)" = "1" ] && [ -e "$P/kb_fv_apply" ]; then
                _pf_param kb_fv_mv "$_fv_v" || return 1
                _pf_param kb_fv_apply 1 || return 1
            fi
            return 0
            ;;
        fv_limits_mv) _pf_pair fv_limits_mv kb_fv_limits_mv "$_pm_v" ;;
        ufcs_step_ma) _pf_pair ufcs_step_ma kb_ufcs_step_ma "$_pm_v" ;;
        curve_vote) _pf_pair curve_vote kb_curve_vote "$_pm_v" ;;
        thermal_table_rw)
            # 与 set-thermal-table-rw 同款让路：开 1 前若 UFCS 电流
            # 下限还开着，先按其写序关掉（参数回读确认 + 配置 0）。
            # 表内 ufcs_step_ma 0 已排在本项之前，这里是防表序变动
            # 的双保险，逻辑与 cmd_set_thermal_table_rw 逐字同款。
            if [ "$_pm_v" = "1" ]; then
                _us_p=$(rdf_num "$P/kb_ufcs_step_ma" 2>/dev/null || true)
                _us_f=$(rdf_num "$BK/ufcs_step_ma" 2>/dev/null || true)
                case "$_us_p" in ''|*[!0-9]*) _us_p=0 ;; esac
                case "$_us_f" in ''|*[!0-9]*) _us_f=0 ;; esac
                if [ "$_us_p" != "0" ] || [ "$_us_f" != "0" ]; then
                    if [ -e "$P/kb_ufcs_step_ma" ]; then
                        ko_param_write kb_ufcs_step_ma 0 || return 1
                        _us_rb=$(rdf_num "$P/kb_ufcs_step_ma" 2>/dev/null || true)
                        [ "$_us_rb" = "0" ] || return 1
                    fi
                    _pf_file ufcs_step_ma 0 || return 1
                fi
            fi
            _pf_pair thermal_table_rw kb_thermal_table_rw "$_pm_v" || return 1
            if [ "$_pm_v" = "1" ]; then
                _st=$(rdf_num "$P/kb_thermal_table_state" 2>/dev/null || true)
                [ "$_st" = "2" ] && return 1
            fi
            return 0
            ;;
        thermal_remove_on)
            # 与 set-thermal-remove 同款写序（节点缺失静默跳过，
            # fail-safe 不算失败）：壳温节点 + cool_down 锁定。
            _pf_file thermal_remove_on "$_pm_v" || return 1
            _sn="$SYS/module/oplus_chg_v2/parameters/oplus_dbg_tbat"
            if [ -w "$_sn" ]; then
                if [ "$_pm_v" = "1" ]; then
                    printf '%s' 320 > "$_sn" 2>/dev/null
                else
                    _pin=$(rdf_num "$BK/tbat_pin" 2>/dev/null || true)
                    if [ "$_pin" = "1" ]; then printf '%s' 320 > "$_sn" 2>/dev/null; else printf '%s' 0 > "$_sn" 2>/dev/null; fi
                fi
            fi
            for _n in cool_down normal_cool_down; do
                _cn="$SYS/class/oplus_chg/battery/$_n"
                [ -e "$_cn" ] || continue
                if [ "$_pm_v" = "1" ]; then
                    chmod 0644 "$_cn" 2>/dev/null; printf '%s' 0 > "$_cn" 2>/dev/null; chmod 0400 "$_cn" 2>/dev/null
                else
                    chmod 0644 "$_cn" 2>/dev/null
                fi
            done
            return 0
            ;;
        tbat_pin)
            # 与 set-tbat-pin 同款 fail-closed：节点缺失/读回不一致
            # = 本项失败（绝不假装已开）。
            _node="$SYS/module/oplus_chg_v2/parameters/oplus_dbg_tbat"
            [ -e "$_node" ] || return 1
            _val=0; [ "$_pm_v" = "1" ] && _val=320
            printf '%s' "$_val" > "$_node" 2>/dev/null || return 1
            _rb=$(rdf_num "$_node" 2>/dev/null || true)
            [ "$_rb" = "$_val" ] || return 1
            _pf_file tbat_pin "$_pm_v"
            ;;
        batt_spoof_on)
            # 与 set-batt-spoof 同款 fail-closed：节点先行、读回
            # 校验，再落配置与 ko 镜像；伪装值沿已存值（缺省 320）。
            _node="$SYS/module/oplus_chg_v2/parameters/gauge_dbg_tbat"
            [ -e "$_node" ] || return 1
            _fake=$(rdf_num "$BK/batt_temp_fake" 2>/dev/null || true)
            case "$_fake" in ''|*[!0-9-]*) _fake=320 ;; esac
            if [ "$_fake" -lt -100 ] 2>/dev/null || [ "$_fake" -gt 600 ] 2>/dev/null; then _fake=320; fi
            _val=0; [ "$_pm_v" = "1" ] && _val=$_fake
            printf '%s' "$_val" > "$_node" 2>/dev/null || return 1
            _rb=$(rdf_num "$_node" 2>/dev/null || true)
            [ "$_rb" = "$_val" ] || return 1
            _pf_file batt_temp_spoof_on "$_pm_v" || return 1
            _pf_file batt_temp_fake "$_fake" || return 1
            [ -w "$P/kb_batt_temp_fake" ] && printf '%s' "$_fake" > "$P/kb_batt_temp_fake" 2>/dev/null
            [ -w "$P/kb_batt_temp_spoof" ] && printf '%s' "$_pm_v" > "$P/kb_batt_temp_spoof" 2>/dev/null
            return 0
            ;;
        th_comfort_on) _pf_file thermal_comfort_on "$_pm_v" ;;
        th_comfort_c) _pf_file thermal_comfort_c "$_pm_v" ;;
        th_limit_on) _pf_file thermal_limit_on "$_pm_v" ;;
        th_high_c)
            _pf_file thermal_high_c "$_pm_v" || return 1
            # 与 set-thermal 同款：高温墙同步 ko 硬截止（夹 450~550）。
            if [ -w "$P/kb_thermal_hard_c" ]; then
                _hc=$_pm_v
                [ "$_hc" -lt 450 ] 2>/dev/null && _hc=450
                [ "$_hc" -gt 550 ] 2>/dev/null && _hc=550
                printf '%s' "$_hc" > "$P/kb_thermal_hard_c" 2>/dev/null
            fi
            return 0
            ;;
        th_aggr_on) _pf_file thermal_aggr_on "$_pm_v" ;;
        th_night_on) _pf_file thermal_night_on "$_pm_v" ;;
        official_full_mode) _pf_file official_full_mode "$_pm_v" ;;
        curr_convergence) _pf_file curr_convergence "$_pm_v" ;;
        curr_override)
            # ui28：与 set-curr-override 同款写序与翻译规则——
            # 目标沿已存 curr_override_ma 先行、开关最后；ma=0
            # （跟随快充目标）时开请求翻译为关，配置落生效值
            # （与 cmd 口径一致）；开 1 须先开过压保护（先查
            # 参数回读、缺失再查配置，与 cmd 同款），未开 =
            # 本项失败（表内 ovp_guard 排首位，正常不会触发）；
            # ko setter 同样以 -EPERM 拒绝，双保险。
            # ui2 根因修正：curr_override_ma 文件【缺失】（新装
            # 从未单独设置过）时不得按 0 处理——service.sh 开机
            # 重放与收敛臂对缺失文件的口径是本机设计高（Ace
            # 10900），ui1 的本臂按 0 把极速表的 1 翻译成关并
            # 把参数 1/10900 双双清零（2026-12-07 真机实证）。
            # 与 service.sh 两臂对齐：文件存在按文件（非法按
            # 0），缺失按 kb_fast_cap_ma。
            if [ -f "$BK/curr_override_ma" ]; then
                _oma=$(rdf_num "$BK/curr_override_ma" 2>/dev/null || true)
                case "$_oma" in ''|*[!0-9]*) _oma=0 ;; esac
            else
                _oma=$(kb_fast_cap_ma 2>/dev/null || echo 10900)
                case "$_oma" in ''|*[!0-9]*) _oma=10900 ;; esac
            fi
            _eff=$_pm_v
            if [ "$_pm_v" = "1" ] && [ "$_oma" = "0" ]; then
                _eff=0
            elif [ "$_pm_v" = "1" ]; then
                _guard=$(rdf_num "$P/kb_ovp_guard" 2>/dev/null || true)
                case "$_guard" in ''|*[!0-9]*)
                    _guard=$(rdf_num "$BK/ovp_guard" 2>/dev/null || true)
                    case "$_guard" in ''|*[!0-9]*) _guard=0 ;; esac ;;
                esac
                [ "$_guard" = "1" ] || return 1
            fi
            _pf_file curr_override_ma "$_oma" || return 1
            _pf_file curr_override "$_eff" || return 1
            _pf_param kb_curr_override_ma "$_oma" || return 1
            _pf_param kb_curr_override "$_eff" || return 1
            return 0
            ;;
        proto_pref)
            # Ace Phase-3c：与 set-proto-pref 同款写序——UFCS
            # 功率顶（沿已存 proto_ufcs_cap_mw、缺省 65000）先落
            # 文件与参数，协议优先开关最后（ko 在 pref 置 1 时
            # 按当时 cap 生效）。turbo 1 = SVOOC 优先（运行时
            # proto_pref，不刷 DTBO）；night 0 = 恢复原厂顺序。
            _capf=$(rdf_num "$BK/proto_ufcs_cap_mw" 2>/dev/null || true)
            case "$_capf" in ''|*[!0-9]*) _capf=65000 ;; esac
            _pf_file proto_ufcs_cap_mw "$_capf" || return 1
            _pf_file proto_pref_vooc "$_pm_v" || return 1
            _pf_param kb_proto_ufcs_cap_mw "$_capf" || return 1
            _pf_param kb_proto_pref_vooc "$_pm_v" || return 1
            return 0
            ;;
        chg_auto_reset) _pf_file chg_auto_reset "$_pm_v" ;;
        *) return 1 ;;
    esac
}
# _pf_apply <turbo|night>：逐项应用预置表；首个失败即停，失败项
# 键名写入 _pf_fail（已写成的项不回滚，状态诚实）。
_pf_apply() {
    _pf_fail=""
    _tab=$(kb_profile_table "$1") || return 1
    while read -r _k _a _b; do
        [ -n "$_k" ] || continue
        # v6.2：fv_mv 落值前过探测替换（night 的静态 4530 是回
        # 退；有合法 DT 探测缓存时用探测值——Ace 探测值 4535
        # 会被步进校验拒绝、仍回落 4530，属预期。极速表的 0
        # 不受影响——kb_profile_fv_value 对 0 原样返回）。
        [ "$_k" = "fv_mv" ] && _a=$(kb_profile_fv_value "$_a")
        if ! _pf_member "$_k" "$_a" "$_b"; then
            _pf_fail=$_k
            return 1
        fi
    done <<KBPFEOF
$_tab
KBPFEOF
    return 0
}
# _profile_set <turbo|night> <0|1>：两个总开关的共用实现。
_profile_set() {
    _name=$1; _v=${2:-}
    case "$_v" in
        0|1) ;;
        *) err_json invalid_value "总开关参数须为 0（关闭）或 1（开启）"; exit 1 ;;
    esac
    if [ "$_name" = "turbo" ]; then _label="极速充电"; _other="night"; else _label="夜间模式"; _other="turbo"; fi
    if [ "$_v" = "0" ]; then
        if ! _pf_file "profile_${_name}" 0; then
            err_json internal "无法写入总开关标记，总开关状态未改变"
            exit 1
        fi
        _detail="${_label}已关闭（只关总开关，各项设置保持现状，不还原）"
        kb_log "WebUI set-profile-${_name}：profile_${_name} -> 0（成员不还原）"
        printf '{"schema":"kbwebui/1","result":"ok","code":"ok","profile_%s":0,"applied":true,"detail":%s}\n' \
            "$_name" "$(jstr "$_detail")"
        return 0
    fi
    # 开：先清另一个总开关的标记（成员不单独回滚，随即被本表覆盖）。
    if ! _pf_file "profile_${_other}" 0; then
        err_json internal "无法关闭另一个总开关的标记，已中止：${_label}未开启"
        exit 1
    fi
    if ! _pf_apply "$_name"; then
        err_json internal "开启${_label}失败，卡在「$(_pf_label "$_pf_fail")」一项：该项没有写成功；此前已生效的项不回滚，总开关未开启"
        exit 1
    fi
    if ! _pf_file "profile_${_name}" 1; then
        err_json internal "${_label}的设置已全部生效，但总开关标记写入失败（开机不会自动收敛到${_label}）"
        exit 1
    fi
    if [ "$_name" = "turbo" ]; then
        _cap=$(kb_fast_cap_ma 2>/dev/null || echo 10900)
        _fvtxt="满充电压保持原厂"
        if [ "$(rdf_num "$BK/fv_raise" 2>/dev/null || true)" = "1" ]; then
            _fvtxt="满充电压抬升开启中：4550 mV（原厂 4535 之上 +15 mV，预计多充约 1%，长期使用加速电芯衰减，建议仅临时启用）"
        fi
        _detail="极速充电已开启：电流上限全部拉满（fast ${_cap} / PPS 6500 / UFCS ${_cap} mA），SVOOC 目标 ${_cap}、提速上限 ${_cap} mA，协议优先 SVOOC，恒压电流 9500 mA、恒压接管门限 SOC 70%，去温控 + 放宽内部温度限流已开（UFCS 电流下限已自动关闭），${_fvtxt}；实际电流仍受原厂曲线与适配器协商封顶；充到涓流尾段时会自动切到夜间式充满收尾，拔线后下次充电重新从极速开始；夜间模式已自动关闭"
    else
        _fve=$(kb_profile_fv_value 4530)
        _detail="夜间模式已开启：整夜慢充（fast 5000 / PPS 2000 mA，UFCS 由 fast 上限统管），满充电压 ${_fve} mV（原厂规格 4535 取步进合法值），恒压电流 5000 mA、补电电流 400 mA，官方充满保持已开，温控取保守（舒适墙 42.0°C、放宽限流与去温控已关），醒来真满格；极速充电已自动关闭"
    fi
    kb_log "WebUI set-profile-${_name}：profile_${_name} -> 1（预置表已整组应用，profile_${_other} 已清零）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","profile_%s":1,"applied":true,"detail":%s}\n' \
        "$_name" "$(jstr "$_detail")"
}
cmd_set_profile_turbo() { _profile_set turbo "$1"; }
cmd_set_profile_night() { _profile_set night "$1"; }

# ui3：极速满充抬升独立开关（$BK/fv_raise，默认关=文件缺失/0）。
# 只在极速档案下生效：极速表在 fv_raise=1 时多带成员
# fv_raise_mv 4550（log.sh kb_profile_table 条件输出，两 applier
# 同臂应用）；夜间表永不带此成员。切换时若极速正开且不在恢复
# 原值（skip）状态，立即只重应用 fv 一项：开 -> 过护栏写 4550，
# 关 -> 写 fv 0 撤票；极速未开时只落标记，下次开极速由表带入。
# 护栏（kb_ovp_guard=1）由 _pf_member 的 fv_raise_mv 臂校验，
# 不过时按不抬升处理并记日志，不报错中断。
cmd_fv_raise_state() {
    _on=$(rdf_num "$BK/fv_raise" 2>/dev/null || true); case "$_on" in 0|1) ;; *) _on=0 ;; esac
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","fv_raise":%s}\n' "$(jnum "$_on")"
}
cmd_set_fv_raise() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *) err_json invalid_value "参数须为 0（关闭）或 1（开启）"; exit 1 ;;
    esac
    if ! _pf_file fv_raise "$_v"; then
        err_json internal "无法写入满充抬升开关标记，状态未改变"
        exit 1
    fi
    _turbo=$(rdf_num "$BK/profile_turbo" 2>/dev/null || true); case "$_turbo" in 0|1) ;; *) _turbo=0 ;; esac
    if [ "$_turbo" = "1" ] && [ ! -f "$BK/skip" ]; then
        if [ "$_v" = "1" ]; then
            if ! _pf_member fv_raise_mv 4550; then
                err_json internal "满充抬升开关已保存，但立即应用 4550 mV 失败（下次开极速或重启时会按表重试）"
                exit 1
            fi
            _detail="满充电压抬升已开启并立即生效：极速满充电压 4535→4550（+15 mV），预计多充约 1%，长期使用加速电芯衰减，建议仅临时启用"
        else
            if ! _pf_member fv_mv 0; then
                err_json internal "满充抬升开关已关闭，但立即撤票（fv 写 0）失败（下次开极速或重启时会按表收敛）"
                exit 1
            fi
            _detail="满充电压抬升已关闭：极速满充电压已撤票，恢复不钉（保持原厂）"
        fi
    else
        if [ "$_v" = "1" ]; then
            _detail="满充电压抬升已开启：仅在极速模式下生效（满充电压 4535→4550，+15 mV，预计多充约 1%，长期使用加速电芯衰减，建议仅临时启用）；当前极速未开启，下次开启极速时自动带入"
        else
            _detail="满充电压抬升已关闭（极速满充保持原厂）"
        fi
    fi
    kb_log "WebUI set-fv-raise：fv_raise -> ${_v}（profile_turbo=${_turbo}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","fv_raise":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jstr "$_detail")"
}

# profile-state：只读回报总开关标记 + 极速尾段锁存 + DT 探测
# 到的原厂满充规格（fv_spec_mv / fv_over_spec_mv，无合法探测
# 缓存时为 null；WebUI 快捷模式卡专用；不进 status，原因见
# cmd_status 的 parity 注记）。
cmd_profile_state() {
    _t=$(rdf_num "$BK/profile_turbo" 2>/dev/null || true); case "$_t" in 0|1) ;; *) _t=0 ;; esac
    _n=$(rdf_num "$BK/profile_night" 2>/dev/null || true); case "$_n" in 0|1) ;; *) _n=0 ;; esac
    _tail=0; [ -f "$BK/turbo_tail_state" ] && _tail=1
    _fr=$(rdf_num "$BK/fv_raise" 2>/dev/null || true); case "$_fr" in 0|1) ;; *) _fr=0 ;; esac
    _spec=$(kb_fv_spec_cached 2>/dev/null || true)
    _sfv=${_spec%% *}; _sov=${_spec##* }
    [ -n "$_spec" ] || { _sfv=""; _sov=""; }
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","profile_turbo":%s,"profile_night":%s,"turbo_tail":%s,"fv_raise":%s,"fv_spec_mv":%s,"fv_over_spec_mv":%s}\n' \
        "$(jnum "$_t")" "$(jnum "$_n")" "$(jnum "$_tail")" "$(jnum "$_fr")" "$(jnum "$_sfv")" "$(jnum "$_sov")"
}

# vooc-cap-state：只读回报 SVOOC 改帽的开关值与 ko 应用状态
# （WebUI 改帽卡专用；不进 status，原因同 profile-state 的
# parity 注记）。vooc_cap_raise = 参数当前值（0/1，节点缺失
# 为 null）；vooc_cap_state = ko 应用状态（0 关 / 1 已生效 /
# 2 被拒绝 / 3 应用中，节点缺失为 null）。
cmd_vooc_cap_state() {
    _r=$(rdf_num "$P/kb_vooc_cap_raise" 2>/dev/null || true); case "$_r" in 0|1) ;; *) _r="" ;; esac
    _s=$(rdf_num "$P/kb_vooc_cap_state" 2>/dev/null || true); case "$_s" in 0|1|2|3) ;; *) _s="" ;; esac
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","vooc_cap_raise":%s,"vooc_cap_state":%s}\n' \
        "$(jnum "$_r")" "$(jnum "$_s")"
}

# ffc-state：只读回报 FFC 补电延长的开关值与 ko 应用状态
# （WebUI FFC 卡专用；不进 status，原因同 vooc-cap-state 的
# parity 注记）。ffc_extend = 参数当前值（0/1，节点缺失为
# null）；ffc_state = ko 应用状态（0 关 / 1 已应用 / 2 被拒绝，
# 节点缺失为 null）。
cmd_ffc_state() {
    _r=$(rdf_num "$P/kb_ffc_extend" 2>/dev/null || true); case "$_r" in 0|1) ;; *) _r="" ;; esac
    _s=$(rdf_num "$P/kb_ffc_state" 2>/dev/null || true); case "$_s" in 0|1|2) ;; *) _s="" ;; esac
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","ffc_extend":%s,"ffc_state":%s}\n' \
        "$(jnum "$_r")" "$(jnum "$_s")"
}

# display-state：只读回报页面显示修正所需的三个真值（ui22；WebUI
# 高级遥测面板专用，不进 status——同 vooc-cap-state 先例，免动
# kb_httpd parity）。背景见 UI22-DISPLAY-TRACE.md：bundle 块 0 的
# AdvTelemetry 私有映射只认 8=PD PPS / 15=UFCS，SVOOC(14) 的
# 「充电类型」必然显示「未知」；「功率上限」行绑的是 UFCS 专属
# 公式，非 UFCS 恒为「—」。块 1 override 用本命令的真值做 DOM
# 修正：charge_type = ko 参数 kb_charge_type 原始枚举（缺失/-1
# 为 null）；protocol_tag = 与 derive_protocol 同口径的枚举->tag
# 最小映射（只做枚举直映射，不含插电初期慢充回落）；power_max_w
# = sysfs adapter_power(mW)/1000 的适配器分类功率（与 status 的
# charger.power_max_w 同源同式，缺失/负值为 null）。
cmd_display_state() {
    _ct=$(ko_param_neg1 kb_charge_type)
    case "$_ct" in
        0) _tag="none";;
        1) _tag="sdp";;
        2) _tag="dcp";;
        3) _tag="cdp";;
        4) _tag="aca";;
        5) _tag="c";;
        6) _tag="pd";;
        7) _tag="pd_drp";;
        8) _tag="pd_pps";;
        9) _tag="pd_sdp";;
        10) _tag="apple_bkid";;
        11) _tag="qc2";;
        12) _tag="qc3";;
        13) _tag="vooc";;
        14) _tag="svooc";;
        15) _tag="ufcs";;
        "") _tag="none";;
        *) _tag="unknown";;
    esac
    _ad=$(rd_num "class/oplus_chg/common/adapter_power" 2>/dev/null || true)
    case "$_ad" in ''|-*) _pmax="" ;; *) _pmax=$(( _ad / 1000 )) ;; esac
    # ui3：解容双读数（模块目标 / 系统选举读数）随本命令回报，
    # 供页面电池区双行显示；同为只读，不进 status parity 面。
    _tmv=$(rdf_num "$BK/target_mv" 2>/dev/null || true)
    _emv=$(kb_election_mv 2>/dev/null || true)
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","charge_type":%s,"protocol_tag":%s,"power_max_w":%s,"target_mv":%s,"election_mv":%s}\n' \
        "$(jnum "$_ct")" "$(jstr "$_tag")" "$(jnum "$_pmax")" "$(jnum "$_tmv")" "$(jnum "$_emv")"
}

# ============================================================
# Ace 亮度提升 / 刷新率锁定（Phase-3c 新增；不进 status——
# kb_httpd 的 status 不认识这两个命令，与 ui29 的 parity
# 注记同款：页面卡片走专用命令读状态）。
#   brightness-state：$BK/brightness_off 标记（缺失 = 开，
#     默认开）。亮度提升是 customize.sh 安装期生成文件 +
#     post-fs-data / late-load 开机 bind 的配置型功能，
#     【切换后重启才生效】，页面文案必须明示。
#   set-brightness <0|1>：只写/删标记，不做任何即时动作。
#   refresh-state：$BK/refresh_lock_off 标记（缺失 = 开，
#     默认开 = 开机锁 120 Hz）。
#   set-refresh-lock <0|1>：写/删标记；开时立即尝试切到
#     当前分辨率的 120 Hz 模式（service.sh 开机同款机制，
#     失败只记 detail 不算错误——开机还会再应用）；关时只
#     删标记，本次已锁定的模式重启后恢复自适应。
# ============================================================
cmd_brightness_state() {
    _on=1; [ -f "$BK/brightness_off" ] && _on=0
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","brightness_on":%s}\n' "$(jbool "$_on")"
}
cmd_set_brightness() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *) err_json invalid_value "参数须为 0（关闭）或 1（开启）"; exit 1 ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if [ "$_v" = "1" ]; then
        rm -f "$BK/brightness_off" 2>/dev/null
        _detail="亮度提升已开启，重启后生效（峰值亮度与应用亮度上限在开机时以配置文件绑定生效）"
    else
        : > "$BK/brightness_off" 2>/dev/null || { err_json internal "无法写入亮度开关标记"; exit 1; }
        _detail="亮度提升已关闭，重启后生效（恢复原厂亮度配置）"
    fi
    kb_log "WebUI set-brightness：brightness -> ${_v}（重启生效）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","brightness_on":%s,"detail":%s}\n' \
        "$(jbool "$_v")" "$(jstr "$_detail")"
}
# 当前分辨率下 120 Hz 模式的 SurfaceFlinger 切换（与 service.sh
# 的 kb_ace_refresh_lock_apply 同机制、两处实现：service.sh 无法
# 调 webui.sh 的函数）。成功返回 0。
_kb_sf_lock_120() {
    _size=$(dumpsys SurfaceFlinger 2>/dev/null | grep -m1 'activeMode=' | sed 's/.*resolution=\([0-9x]*\).*/\1/')
    [ -n "$_size" ] || return 1
    _id=$(dumpsys SurfaceFlinger 2>/dev/null | grep "resolution=$_size, vsyncRate=120\." | sort | head -1 | sed 's/.*{id=\([0-9]*\).*/\1/')
    [ -n "$_id" ] || return 1
    service call SurfaceFlinger 1035 i32 "$_id" >/dev/null 2>&1
}
cmd_refresh_state() {
    _on=1; [ -f "$BK/refresh_lock_off" ] && _on=0
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","refresh_lock_on":%s}\n' "$(jbool "$_on")"
}
cmd_set_refresh_lock() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *) err_json invalid_value "参数须为 0（关闭）或 1（开启）"; exit 1 ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if [ "$_v" = "1" ]; then
        rm -f "$BK/refresh_lock_off" 2>/dev/null
        if _kb_sf_lock_120; then
            _detail="刷新率锁定已开启：已切换到 120 Hz（开机也会自动锁定）"
        else
            _detail="刷新率锁定已开启：本次即时切换未成功，开机时会自动锁定 120 Hz"
        fi
    else
        : > "$BK/refresh_lock_off" 2>/dev/null || { err_json internal "无法写入刷新率开关标记"; exit 1; }
        _detail="刷新率锁定已关闭：重启后恢复系统自适应刷新率"
    fi
    kb_log "WebUI set-refresh-lock：refresh_lock -> ${_v}"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","refresh_lock_on":%s,"detail":%s}\n' \
        "$(jbool "$_v")" "$(jstr "$_detail")"
}

# set-tbat-pin <0|1>：壳温锁定（1-40）。
# 1 = 把驱动看到的壳温钉在 32.0°C（写 320 到壳温锁定节点），
# 0 = 清除锁定、恢复真实壳温（写 0）。只接受 0/1。
# 节点缺失时报错（unavailable），不写配置文件（fail-closed）；
# 先写节点、读回校验通过后再原子写 $BK/tbat_pin（供开机重放）。
cmd_set_tbat_pin() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "壳温锁定参数须为 0（关闭）或 1（开启）"
            exit 1
            ;;
    esac
    _node="$SYS/module/oplus_chg_v2/parameters/oplus_dbg_tbat"
    if [ ! -e "$_node" ]; then
        kb_log "WebUI set-tbat-pin：节点缺失（$_node），拒绝"
        err_json unavailable "本机没有壳温锁定节点，无法开启（驱动未提供该接口）"
        exit 1
    fi
    mkdir -p "$BK" 2>/dev/null
    if [ "$_v" = "1" ]; then _val=320; else _val=0; fi
    if ! printf '%s' "$_val" > "$_node" 2>/dev/null; then
        kb_log "WebUI set-tbat-pin：写节点 $_node 失败（期望 $_val）"
        err_json internal "无法写入壳温锁定节点"
        exit 1
    fi
    _rb=$(rdf_num "$_node" 2>/dev/null || true)
    if [ "$_rb" != "$_val" ]; then
        kb_log "WebUI set-tbat-pin：节点读回不一致（期望 $_val，读回 ${_rb:-?}），marker 未写"
        err_json internal "壳温锁定节点读回不一致（期望 ${_val}，读回 ${_rb:-?}）"
        exit 1
    fi
    if ! printf '%s\n' "$_v" > "$BK/tbat_pin.tmp" 2>/dev/null; then
        kb_log "WebUI set-tbat-pin：写 $BK/tbat_pin.tmp 失败（节点已是 $_val，marker 未落盘）"
        err_json internal "无法写入 $BK/tbat_pin.tmp"
        exit 1
    fi
    if ! mv -f "$BK/tbat_pin.tmp" "$BK/tbat_pin" 2>/dev/null; then
        kb_log "WebUI set-tbat-pin：mv $BK/tbat_pin.tmp -> $BK/tbat_pin 失败（节点已是 $_val，marker 未落盘）"
        err_json internal "无法写入 $BK/tbat_pin"
        exit 1
    fi
    if [ "$_v" = "1" ]; then
        _detail="壳温锁定已开启：充电时系统看到的壳温会一直停在 32°C，快充不容易因温度高而降速；电池真的过热时，高温保护照常工作"
    else
        _detail="壳温锁定已关闭：恢复真实壳温"
    fi
    kb_log "WebUI set-tbat-pin：tbat_pin -> ${_v}（壳温锁定节点=${_val}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","tbat_pin":%s,"applied":true,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jstr "$_detail")"
}

# set-batt-spoof <0|1> [fake_decideg]：电池温度伪装（phonecfg14）。
# 1 = 写 gauge_dbg_tbat 伪造电池温度（默认 320 = 32.0°C），0 = 写 0 恢复。
# 先写节点、读回校验，再原子写 $BK/batt_temp_spoof_on + batt_temp_fake，
# 最后置 ko 镜像参数（kb_batt_temp_spoof/fake）——ko 据此把 CV/看门狗
# 温度源切到 IC 直读真温。节点缺失报错（fail-closed，不写文件）。
# fake 范围 -100~600（decidegrees），缺省沿用已存值（无则 320）。
cmd_set_batt_spoof() {
    _v=${1:-}; _fake=${2:-}
    case "$_v" in
        0|1) ;;
        *) err_json invalid_value "电池温度伪装参数须为 0（关闭）或 1（开启）"; exit 1 ;;
    esac
    if [ -z "$_fake" ]; then
        _fake=$(rdf_num "$BK/batt_temp_fake" 2>/dev/null || true)
        case "$_fake" in ''|*[!0-9-]*) _fake=320 ;; esac
    fi
    case "$_fake" in ''|*[!0-9-]*) err_json invalid_value "伪装温度须为整数（decidegrees）"; exit 1 ;; esac
    if [ "$_fake" -lt -100 ] 2>/dev/null || [ "$_fake" -gt 600 ] 2>/dev/null; then
        err_json invalid_value "伪装温度须在 -10.0~60.0°C 之间"; exit 1
    fi
    _node="$SYS/module/oplus_chg_v2/parameters/gauge_dbg_tbat"
    if [ ! -e "$_node" ]; then
        kb_log "WebUI set-batt-spoof：节点缺失（$_node），拒绝"
        err_json unavailable "本机没有电池温度伪装节点，无法开启（驱动未提供该接口）"
        exit 1
    fi
    mkdir -p "$BK" 2>/dev/null
    if [ "$_v" = "1" ]; then _val=$_fake; else _val=0; fi
    if ! printf '%s' "$_val" > "$_node" 2>/dev/null; then
        kb_log "WebUI set-batt-spoof：写节点 $_node 失败（期望 $_val）"
        err_json internal "无法写入电池温度伪装节点"
        exit 1
    fi
    _rb=$(rdf_num "$_node" 2>/dev/null || true)
    if [ "$_rb" != "$_val" ]; then
        kb_log "WebUI set-batt-spoof：节点读回不一致（期望 $_val，读回 ${_rb:-?}）"
        err_json internal "电池温度伪装节点读回不一致（期望 ${_val}，读回 ${_rb:-?}）"
        exit 1
    fi
    printf '%s\n' "$_v" > "$BK/batt_temp_spoof_on.tmp" 2>/dev/null && mv -f "$BK/batt_temp_spoof_on.tmp" "$BK/batt_temp_spoof_on" 2>/dev/null
    printf '%s\n' "$_fake" > "$BK/batt_temp_fake.tmp" 2>/dev/null && mv -f "$BK/batt_temp_fake.tmp" "$BK/batt_temp_fake" 2>/dev/null
    [ -w "$P/kb_batt_temp_fake" ] && printf '%s' "$_fake" > "$P/kb_batt_temp_fake" 2>/dev/null
    [ -w "$P/kb_batt_temp_spoof" ] && printf '%s' "$_v" > "$P/kb_batt_temp_spoof" 2>/dev/null
    if [ "$_v" = "1" ]; then
        _detail="电池温度伪装已开启：系统看到的电池温度会停在伪装值；55°C 真实温度硬截止仍由内核直读电量计执行，照常生效"
    else
        _detail="电池温度伪装已关闭：恢复真实电池温度"
    fi
    kb_log "WebUI set-batt-spoof：batt_temp_spoof_on -> ${_v}（fake=${_fake}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","batt_spoof_on":%s,"batt_fake_c":%s,"applied":true,"detail":%s}\n' \
        "$(jbool "$_v")" "$(jdec "$(fmt1 "$_fake")")" "$(jstr "$_detail")"
}

# set-thermal-remove <0|1>：去温控总开关（phonecfg14）。
# 1 = 壳温锁定强制开 + cool_down 写 0 并 chmod 0400 锁定；
# 0 = 壳温回到 $BK/tbat_pin 的值 + cool_down chmod 0644 还原。
# 原子写 $BK/thermal_remove_on（开机由 service.sh 重放）；节点缺失
# 时该项静默跳过（fail-safe，不报错）。电池伪装是独立子开关，不在此列。
cmd_set_thermal_remove() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *) err_json invalid_value "去温控总开关参数须为 0（关闭）或 1（开启）"; exit 1 ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/thermal_remove_on.tmp" 2>/dev/null || ! mv -f "$BK/thermal_remove_on.tmp" "$BK/thermal_remove_on" 2>/dev/null; then
        err_json internal "无法写入 $BK/thermal_remove_on"
        exit 1
    fi
    _sn="$SYS/module/oplus_chg_v2/parameters/oplus_dbg_tbat"
    if [ -w "$_sn" ]; then
        if [ "$_v" = "1" ]; then
            printf '%s' 320 > "$_sn" 2>/dev/null
        else
            _pin=$(rdf_num "$BK/tbat_pin" 2>/dev/null || true)
            if [ "$_pin" = "1" ]; then printf '%s' 320 > "$_sn" 2>/dev/null; else printf '%s' 0 > "$_sn" 2>/dev/null; fi
        fi
    fi
    for _n in cool_down normal_cool_down; do
        _cn="$SYS/class/oplus_chg/battery/$_n"
        [ -e "$_cn" ] || continue
        if [ "$_v" = "1" ]; then
            chmod 0644 "$_cn" 2>/dev/null; printf '%s' 0 > "$_cn" 2>/dev/null; chmod 0400 "$_cn" 2>/dev/null
        else
            chmod 0644 "$_cn" 2>/dev/null
        fi
    done
    if [ "$_v" = "1" ]; then
        _detail="去温控已开启：壳温锁定 + cool_down 锁定；电池真的过热时 55°C 硬截止照常恢复全部温控"
    else
        _detail="去温控已关闭：壳温与 cool_down 恢复原设置"
    fi
    kb_log "WebUI set-thermal-remove：thermal_remove_on -> ${_v}"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","thermal_remove_on":%s,"applied":true,"detail":%s}\n' \
        "$(jbool "$_v")" "$(jstr "$_detail")"
}

# set-proto-pref <0|1> [cap_mw]：协议偏好（phonecfg14）。
# 1 = 压低 UFCS 协议功率上限（默认 65000 mW）让 VOOC 在协议选择时胜出。
# 写 $BK/proto_pref_vooc + proto_ufcs_cap_mw（原子）+ ko 参数（cap 先行）。
# cap 范围 10000~150000 mW，缺省沿用已存值（无则 65000）。
cmd_set_proto_pref() {
    _v=${1:-}; _cap=${2:-}
    case "$_v" in
        0|1) ;;
        *) err_json invalid_value "快充协议优先级参数须为 0（关闭）或 1（开启）"; exit 1 ;;
    esac
    if [ -z "$_cap" ]; then
        _cap=$(rdf_num "$BK/proto_ufcs_cap_mw" 2>/dev/null || true)
        case "$_cap" in ''|*[!0-9]*) _cap=65000 ;; esac
    fi
    case "$_cap" in ''|*[!0-9]*) err_json invalid_value "UFCS 上限须为整数（mW）"; exit 1 ;; esac
    if [ "$_cap" -lt 10000 ] 2>/dev/null || [ "$_cap" -gt 150000 ] 2>/dev/null; then
        err_json invalid_value "UFCS 上限须在 10000~150000 mW 之间"; exit 1
    fi
    mkdir -p "$BK" 2>/dev/null
    printf '%s\n' "$_cap" > "$BK/proto_ufcs_cap_mw.tmp" 2>/dev/null && mv -f "$BK/proto_ufcs_cap_mw.tmp" "$BK/proto_ufcs_cap_mw" 2>/dev/null
    printf '%s\n' "$_v" > "$BK/proto_pref_vooc.tmp" 2>/dev/null && mv -f "$BK/proto_pref_vooc.tmp" "$BK/proto_pref_vooc" 2>/dev/null
    [ -w "$P/kb_proto_ufcs_cap_mw" ] && printf '%s' "$_cap" > "$P/kb_proto_ufcs_cap_mw" 2>/dev/null
    [ -w "$P/kb_proto_pref_vooc" ] && printf '%s' "$_v" > "$P/kb_proto_pref_vooc" 2>/dev/null
    if [ "$_v" = "1" ]; then
        _detail="快充协议优先级已开启：双协议充电器上会优先选 VOOC（UFCS 上限压到 ${_cap} mW）"
    else
        _detail="快充协议优先级已关闭：恢复驱动默认协议选择"
    fi
    kb_log "WebUI set-proto-pref：proto_pref_vooc -> ${_v}（cap=${_cap}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","proto_pref_vooc":%s,"proto_ufcs_cap_mw":%s,"applied":true,"detail":%s}\n' \
        "$(jbool "$_v")" "$(jnum "$_cap")" "$(jstr "$_detail")"
}

# set-curr-override <0|1> [ma]：充电电流增强（phonecfg14）。
# 1 = 对 UFCS/PPS 电流 votable 强写目标电流（vote_override，绕过
# VOTE_MIN 的 min 选举）；0 = 撤销。ma 范围 0~本机上限（kb_fast_cap_ma：
# X8U 13700 / Ace 10900），缺省沿用已存值。
# Cue 复核定稿语义（v49）：ma=0 = 跟随快充目标 = 不强写——本命令把
# 「开 + ma=0」翻译为关闭（开关存 0、ko 开关写 0），0 绝不作为电流值
# 交给 ko 强写；ko 侧 kb_curr_override_ma 写 0 亦只撤销票（安全网）。
# 开启增强（ma>0）须先开过压保护：ko 的 kb_curr_override_set 同样以
# -EPERM 拒绝未开看门狗的开启，这里先查、先诚实报错，不写任何文件。
# 写 $BK 文件（原子）+ ko 参数（目标先行、开关最后），applied 按
# ko 开关回读计算。真温到硬截止时 ko 自动撤销（kb_thermal_tripped 锁存）。
cmd_set_curr_override() {
    _v=${1:-}; _ma=${2:-}
    case "$_v" in
        0|1) ;;
        *) err_json invalid_value "充电电流增强参数须为 0（关闭）或 1（开启）"; exit 1 ;;
    esac
    if [ -z "$_ma" ]; then
        # ui2：与 _pf_member / service.sh 两臂对齐——文件存在
        # 按文件（非法按 0 = 显式跟随模式）；文件【缺失】（从
        # 未单独设置过）按本机设计高，不得按 0 把开启翻译成
        # 跟随并把 0 落盘（ui1 极速表清零的同源陷阱）。
        if [ -f "$BK/curr_override_ma" ]; then
            _ma=$(rdf_num "$BK/curr_override_ma" 2>/dev/null || true)
            case "$_ma" in ''|*[!0-9]*) _ma=0 ;; esac
        else
            _ma=$(kb_fast_cap_ma 2>/dev/null || echo 10900)
            case "$_ma" in ''|*[!0-9]*) _ma=10900 ;; esac
        fi
    fi
    case "$_ma" in ''|*[!0-9]*) err_json invalid_value "增强目标须为整数（mA）"; exit 1 ;; esac
    _cap=$(kb_fast_cap_ma 2>/dev/null || echo 10900)
    if [ "$_ma" -gt "$_cap" ] 2>/dev/null; then
        err_json invalid_value "增强目标须在 0~${_cap} mA 之间（本机上限，0=跟随快充目标）"; exit 1
    fi
    _eff_v=$_v
    if [ "$_v" = "1" ] && [ "$_ma" = "0" ]; then
        # 跟随模式：翻译为关闭，不强写任何电流，无需过压保护门禁。
        _eff_v=0
        _detail="跟随快充目标：没有强写电流，充电电流按快充目标走（驱动原生投票）"
    elif [ "$_v" = "1" ]; then
        _guard=$(rdf_num "$P/kb_ovp_guard" 2>/dev/null || true)
        case "$_guard" in ''|*[!0-9]*)
            _guard=$(rdf_num "$BK/ovp_guard" 2>/dev/null || true)
            case "$_guard" in ''|*[!0-9]*) _guard=0 ;; esac ;;
        esac
        if [ "$_guard" != "1" ]; then
            err_json ovp_guard_required "先开启过压保护才能开启充电电流增强：它会绕过驱动自己的电流限流，过压保护开着时电压异常会立刻撤销"; exit 1
        fi
        _detail="充电电流增强已开启：UFCS/PPS 电流强写到目标（温控限流被绕过）；真实电池温度到硬截止时自动撤销"
    else
        _detail="充电电流增强已关闭：恢复驱动电流投票"
    fi
    mkdir -p "$BK" 2>/dev/null
    printf '%s\n' "$_ma" > "$BK/curr_override_ma.tmp" 2>/dev/null && mv -f "$BK/curr_override_ma.tmp" "$BK/curr_override_ma" 2>/dev/null
    printf '%s\n' "$_eff_v" > "$BK/curr_override.tmp" 2>/dev/null && mv -f "$BK/curr_override.tmp" "$BK/curr_override" 2>/dev/null
    [ -w "$P/kb_curr_override_ma" ] && printf '%s' "$_ma" > "$P/kb_curr_override_ma" 2>/dev/null
    [ -w "$P/kb_curr_override" ] && printf '%s' "$_eff_v" > "$P/kb_curr_override" 2>/dev/null
    _applied=1
    if [ -e "$P/kb_curr_override" ]; then
        _rb=$(rdf_num "$P/kb_curr_override" 2>/dev/null || true)
        if [ "$_rb" != "$_eff_v" ]; then
            _applied=0
            _detail="${_detail}；配置已保存，但系统这次没有接受开关值，下次开机会再试一次"
        fi
    fi
    kb_log "WebUI set-curr-override：curr_override -> ${_eff_v}（请求 ${_v}，ma=${_ma}，applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","curr_override":%s,"curr_override_ma":%s,"applied":%s,"detail":%s}\n' \
        "$(jbool "$_eff_v")" "$(jnum "$_ma")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-rise-gates <wait_mv> <quick_mv> <con_soc>：升流电压门控。
# 0 = 关该门。范围：wait/quick 0 或
# 3000~4700 mV；con_soc 0 或 50~100。写 $BK 文件（原子），service.sh
# 策略循环每采样读一次，即时生效。
cmd_set_rise_gates() {
    _w=${1:-}; _q=${2:-}; _c=${3:-}
    case "$_w" in ''|*[!0-9]*) err_json invalid_value "提速保持电压须为整数（mV，0=关）"; exit 1 ;; esac
    case "$_q" in ''|*[!0-9]*) err_json invalid_value "快速提速电压须为整数（mV，0=关）"; exit 1 ;; esac
    case "$_c" in ''|*[!0-9]*) err_json invalid_value "提速截止电量须为整数（%，0=关）"; exit 1 ;; esac
    if [ "$_w" != 0 ] && { [ "$_w" -lt 3000 ] 2>/dev/null || [ "$_w" -gt 4700 ] 2>/dev/null; }; then
        err_json invalid_value "提速保持电压须为 0 或 3000~4700 mV"; exit 1
    fi
    if [ "$_q" != 0 ] && { [ "$_q" -lt 3000 ] 2>/dev/null || [ "$_q" -gt 4700 ] 2>/dev/null; }; then
        err_json invalid_value "快速提速电压须为 0 或 3000~4700 mV"; exit 1
    fi
    if [ "$_c" != 0 ] && { [ "$_c" -lt 50 ] 2>/dev/null || [ "$_c" -gt 100 ] 2>/dev/null; }; then
        err_json invalid_value "提速截止电量须为 0 或 50~100"; exit 1
    fi
    mkdir -p "$BK" 2>/dev/null
    printf '%s\n' "$_w" > "$BK/rise_wait_mv.tmp" 2>/dev/null && mv -f "$BK/rise_wait_mv.tmp" "$BK/rise_wait_mv" 2>/dev/null
    printf '%s\n' "$_q" > "$BK/rise_quickstep_mv.tmp" 2>/dev/null && mv -f "$BK/rise_quickstep_mv.tmp" "$BK/rise_quickstep_mv" 2>/dev/null
    printf '%s\n' "$_c" > "$BK/rise_con_soc.tmp" 2>/dev/null && mv -f "$BK/rise_con_soc.tmp" "$BK/rise_con_soc" 2>/dev/null
    kb_log "WebUI set-rise-gates：rise_wait=${_w} rise_quickstep=${_q} rise_con_soc=${_c}"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","rise_wait_mv":%s,"rise_quickstep_mv":%s,"rise_con_soc":%s,"applied":true,"detail":%s}\n' \
        "$(jnum "$_w")" "$(jnum "$_q")" "$(jnum "$_c")" "$(jstr "提速电压阈值已保存：低于保持电压不提速、高于快速提速电压加速提速、电量到截止值直接投目标（0=关该项）")"
}

# set-reserve-soc-zero <0|1>：系统预留电量（1-40）。
# 1 = 不再预留电量（ko 参数 kb_reserve_soc_zero=1），0 = 恢复原来。
# 只接受 0/1。ko 参数节点缺失（ko 未加载/老 ko）时报错
# （module_not_loaded），不写配置文件（fail-closed）。
cmd_set_reserve_soc_zero() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "系统预留电量参数须为 0（关闭）或 1（开启）"
            exit 1
            ;;
    esac
    if [ ! -e "$P/kb_reserve_soc_zero" ]; then
        err_json module_not_loaded "ko 未加载或版本过旧，无法设置（请先确认模块已加载）"
        exit 1
    fi
    if ! ko_param_write kb_reserve_soc_zero "$_v"; then
        err_json internal "写入失败，请重试"
        exit 1
    fi
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/reserve_soc_zero.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/reserve_soc_zero.tmp"
        exit 1
    fi
    if ! mv -f "$BK/reserve_soc_zero.tmp" "$BK/reserve_soc_zero" 2>/dev/null; then
        err_json internal "无法写入 $BK/reserve_soc_zero"
        exit 1
    fi
    if [ "$_v" = "1" ]; then
        _detail="系统预留电量已放出：显示的电量更接近电池真实容量；关掉恢复原来的显示"
    else
        _detail="系统预留电量已恢复（原来的显示）"
    fi
    kb_log "WebUI set-reserve-soc-zero：reserve_soc_zero -> ${_v}"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","reserve_soc_zero":%s,"applied":true,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jstr "$_detail")"
}

# set-ffc-extend <0|1>：FFC 补电延长（ui4，FFC-DIG A 级）。
# 1 = ko 把原厂 FFC 补电段的终止电流（fcc_cutoff step1 三带
# 1350/900/900）降到 700/450/450 mA，判满后多补一会儿电
# （预计多充约 1~2%）；判满判定与满充电压都不动。0 = 恢复
# 原厂。只接受 0/1。ko 参数节点缺失（ko 未加载/老 ko）时报错
# （module_not_loaded），不写配置文件（fail-closed）。
cmd_set_ffc_extend() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "FFC 补电延长参数须为 0（关闭）或 1（开启）"
            exit 1
            ;;
    esac
    if [ ! -e "$P/kb_ffc_extend" ]; then
        err_json module_not_loaded "ko 未加载或版本过旧，无法设置（请先确认模块已加载）"
        exit 1
    fi
    if ! ko_param_write kb_ffc_extend "$_v"; then
        err_json internal "写入失败，请重试"
        exit 1
    fi
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/ffc_extend.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/ffc_extend.tmp"
        exit 1
    fi
    if ! mv -f "$BK/ffc_extend.tmp" "$BK/ffc_extend" 2>/dev/null; then
        err_json internal "无法写入 $BK/ffc_extend"
        exit 1
    fi
    if [ "$_v" = "1" ]; then
        _detail="FFC 补电延长已开启：充满后原厂补电段会多补一会儿（预计多充约 1~2%）；判满与满充电压不变，默认关"
    else
        _detail="FFC 补电延长已关闭（恢复原厂补电段）"
    fi
    kb_log "WebUI set-ffc-extend：ffc_extend -> ${_v}"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","ffc_extend":%s,"applied":true,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jstr "$_detail")"
}

# set-dec-cv-cc <0|1>：满充电压不随老化降低（1-40）。
# 1 = 充满电压不再因电池老化自动往下调（ko 参数 kb_dec_cv_cc=1），
# 0 = 恢复原来。只接受 0/1。ko 参数节点缺失（ko 未加载/老 ko）时报错
# （module_not_loaded），不写配置文件（fail-closed）。
cmd_set_dec_cv_cc() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "满充电压参数须为 0（关闭）或 1（开启）"
            exit 1
            ;;
    esac
    if [ ! -e "$P/kb_dec_cv_cc" ]; then
        err_json module_not_loaded "ko 未加载或版本过旧，无法设置（请先确认模块已加载）"
        exit 1
    fi
    if ! ko_param_write kb_dec_cv_cc "$_v"; then
        err_json internal "写入失败，请重试"
        exit 1
    fi
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/dec_cv_cc.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/dec_cv_cc.tmp"
        exit 1
    fi
    if ! mv -f "$BK/dec_cv_cc.tmp" "$BK/dec_cv_cc" 2>/dev/null; then
        err_json internal "无法写入 $BK/dec_cv_cc"
        exit 1
    fi
    if [ "$_v" = "1" ]; then
        _detail="满充电压不再随老化降低：充满后电压更高、续航更满；电池老化明显时再开，平时不用开"
    else
        _detail="满充电压已恢复随老化降低（原来的行为）"
    fi
    kb_log "WebUI set-dec-cv-cc：dec_cv_cc -> ${_v}"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","dec_cv_cc":%s,"applied":true,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jstr "$_detail")"
}

# set-fake-vooc-check-off <0|1>：关闭伪 VOOC 头检测。
# 1 = 不再检查充电头是不是原厂（ko 参数 kb_fake_vooc_check_off=1），
# 0 = 恢复原厂检测。只接受 0/1。ko 参数节点缺失（ko 未加载/老 ko）时
# 报错（module_not_loaded），不写配置文件（fail-closed）；ko 拒绝写入
# 时报 not_supported，同样不写配置文件——本轮 ko 写 1 会被 setter 以
# EOPNOTSUPP 拒绝（偏移未证实），这是预期行为，状态文件不得落盘。
cmd_set_fake_vooc_check_off() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "伪 VOOC 头检测参数须为 0（关闭）或 1（开启）"
            exit 1
            ;;
    esac
    if [ ! -e "$P/kb_fake_vooc_check_off" ]; then
        err_json module_not_loaded "ko 未加载或版本过旧，无法设置（请先确认模块已加载）"
        exit 1
    fi
    if ! ko_param_write kb_fake_vooc_check_off "$_v"; then
        err_json not_supported "当前版本暂不能在运行时关闭伪 VOOC 头检测（偏移未证实），Ace 请使用 DTBO 增强"
        exit 1
    fi
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/fake_vooc_check_off.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/fake_vooc_check_off.tmp"
        exit 1
    fi
    if ! mv -f "$BK/fake_vooc_check_off.tmp" "$BK/fake_vooc_check_off" 2>/dev/null; then
        err_json internal "无法写入 $BK/fake_vooc_check_off"
        exit 1
    fi
    if [ "$_v" = "1" ]; then
        _detail="已关闭伪 VOOC 头检测：不再检查充电头是不是原厂；原厂头被误判压电流时可用"
    else
        _detail="伪 VOOC 头检测已恢复原厂"
    fi
    kb_log "WebUI set-fake-vooc-check-off：fake_vooc_check_off -> ${_v}"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","fake_vooc_check_off":%s,"applied":true,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jstr "$_detail")"
}

# set-vooc-cap-raise <0|1>：SVOOC 改帽（原厂 125W 档）。
# 1 = ko 把 vooc config 的 max_curr_level 19->23（协议档位，
# 9.5A->11.5A）、max_power_w 100->125，并以 DEF_VOTER 本名义把
# VOOC_CURR 的常驻票重投到 11500 mA；0 = 全部恢复出厂
# （19/100/9500）。只接受 0/1。
# 与其他 set-* 不同，本项不落盘 $BK 配置、service.sh 也不重放：
# 功能默认关、开机不自动使能，模块重载/重启后回到关闭，须重新
# 开启——先独立验证协商，通过后再谈持久化（有意为之）。
# ko 参数节点缺失（ko 未加载/老 ko）报 module_not_loaded
# （fail-closed）；开启前先查过压看门狗（与 set-thermal-table-rw
# 同款预检）：未开报 invalid_value，与 ko 拒绝相区分；ko 侧
# setter 亦有同序硬门（先 guard 后 fail-closed 门），写失败报
# not_supported（Ace：档位表未证实，改帽未启用，ko 恒拒绝）；
# 写后短等状态收敛，读回
# kb_vooc_cap_state=2（周期复检拒绝）时回滚参数到 0 并报错，
# 不假装成功。功率分类（max_power_w）只在下次插拔识别时生效，
# detail 里明示。
cmd_set_vooc_cap_raise() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "SVOOC 改帽参数须为 0（关闭）或 1（开启）"
            exit 1
            ;;
    esac
    if [ ! -e "$P/kb_vooc_cap_raise" ]; then
        err_json module_not_loaded "ko 未加载或版本过旧，无法设置（请先确认模块已加载）"
        exit 1
    fi
    if [ "$_v" = "1" ] && ! _dtbo_guard_on; then
        err_json invalid_value "须先开启过压保护（kb_ovp_guard），才能开启 SVOOC 改帽"
        exit 1
    fi
    if ! ko_param_write kb_vooc_cap_raise "$_v"; then
        err_json not_supported "ko 拒绝了这个设置（Ace 改帽尚未启用：档位表未证实，ko 按 fail-closed 拒绝），未做任何改动"
        exit 1
    fi
    _state=$(rdf_num "$P/kb_vooc_cap_state" 2>/dev/null || true)
    if [ "$_v" = "1" ]; then
        # ko 的应用在周期 work 里（100ms 一拍）：短等状态离开
        # 3（应用中），最多约 2 秒；读到 2 = 复检拒绝 -> 回滚。
        _i=0
        while [ "$_state" = "3" ] && [ "$_i" -lt 2 ]; do
            sleep 1
            _state=$(rdf_num "$P/kb_vooc_cap_state" 2>/dev/null || true)
            _i=$((_i+1))
        done
        if [ "$_state" = "2" ]; then
            ko_param_write kb_vooc_cap_raise 0
            err_json not_supported "ko 复检后拒绝启用改帽（本机 SVOOC 配置与改帽指纹不符），已回滚关闭"
            exit 1
        fi
    fi
    _applied=0
    if [ "$_v" = "1" ] && [ "$_state" = "1" ]; then _applied=1; fi
    if [ "$_v" = "0" ]; then
        if [ "$_state" = "0" ]; then
            _applied=1
        else
            err_json internal "关闭 SVOOC 改帽失败（状态读回 ${_state:-空}，期望 0），请重试"
            exit 1
        fi
    fi
    if [ "$_v" = "1" ]; then
        if [ "$_applied" = 1 ]; then
            _detail="SVOOC 改帽已开启并应用；功率分类要下次插拔充电器才生效，适配器实际能给多少以协商为准"
        else
            _detail="SVOOC 改帽已开启，ko 正在应用（状态 ${_state:-未知}）；功率分类要下次插拔充电器才生效"
        fi
    else
        _detail="SVOOC 改帽已关闭（恢复原厂配置）；功率分类要下次插拔充电器才生效"
    fi
    kb_log "WebUI set-vooc-cap-raise：vooc_cap_raise -> ${_v}（applied=${_applied}，kb_vooc_cap_state=${_state:-?}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","vooc_cap_raise":%s,"cap_state":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jnum "$_state")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-thermal-override <0|1>：系统温控等级固定（无 ko 参数）。
# 1 = cmd thermalservice override-status 0（温控等级固定在 0）；
# 0 = 先试 cmd thermalservice reset，仍固定中再试 override-status -1。
# ui22 改版（2026-12-03 实机探针）：该命令以 KSU root 交互执行
# rc=0、回读 IsStatusOverride: true，命令与本机均可用；旧实现只
# 看退出码、丢弃 stderr，开机重放路径上从未留下失败原因。新实现
# 成败一律以 dumpsys 回读 IsStatusOverride 验证为准（退出码只作
# 参考），开启失败时错误信息带 cmd 的 stderr 原文。回读通过后才
# 原子写 $BK/thermal_override；关闭路径两者都试过回读仍固定中时
# 也算已关（状态文件为准）但 detail 注明。
cmd_set_thermal_override() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "系统温控等级固定参数须为 0（关闭）或 1（开启）"
            exit 1
            ;;
    esac
    if [ "$_v" = "1" ]; then
        _err=$(cmd thermalservice override-status 0 2>&1 >/dev/null | tr '\n' ' ')
        if ! dumpsys thermalservice 2>/dev/null | grep -q "IsStatusOverride: true"; then
            err_json internal "设置系统温控等级失败（回读 IsStatusOverride 未生效，cmd 输出：${_err:-无}），请重试"
            exit 1
        fi
        _detail="系统温控等级已固定在 0：温度高时也不会被系统温控压低充电和性能"
    else
        _detail="温控等级已恢复系统默认"
        cmd thermalservice reset >/dev/null 2>&1
        if dumpsys thermalservice 2>/dev/null | grep -q "IsStatusOverride: true"; then
            cmd thermalservice override-status -1 >/dev/null 2>&1
        fi
        if dumpsys thermalservice 2>/dev/null | grep -q "IsStatusOverride: true"; then
            _detail="温控等级已恢复系统默认（注：thermalservice reset 与 override-status -1 后回读仍显示固定中，已按关闭记录，状态文件为准）"
        fi
    fi
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/thermal_override.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/thermal_override.tmp"
        exit 1
    fi
    if ! mv -f "$BK/thermal_override.tmp" "$BK/thermal_override" 2>/dev/null; then
        err_json internal "无法写入 $BK/thermal_override"
        exit 1
    fi
    kb_log "WebUI set-thermal-override：thermal_override -> ${_v}"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","thermal_override":%s,"applied":true,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jstr "$_detail")"
}

# set-curr <fast_mA> <pps_mA>：充电电流上限（phase A）。
# 与 reset-config 同款写序：原子写 $BK/curr_fast_max_ma 与
# $BK/curr_pps_max_ma；ko 已加载时同步写参数并写 kb_curr_apply=1
# 重放投票。硬校验与 ko 的参数校验一致：fast 0 或 1000~本机
# 设计高（kb_fast_cap_ma，Ace 10900；ui2 前误沿 X8U 的 13700，
# 与 ko setter 同步修正），pps 0 或 1000~5000（步进 100，PPS
# 官方上限 5000）；0 = 不投票（功能关闭）；
# 越界/步进不对/非数字一律拒绝（-EINVAL 风格，绝不钳制）。
# ko 未加载时只改文件（下次开机 service.sh 重放），仍返回 ok
# （applied=false）。
cmd_set_curr() {
    _fast=${1:-}; _pps=${2:-}
    _fcap=$(kb_fast_cap_ma 2>/dev/null || echo 10900)
    case "$_fcap" in ''|*[!0-9]*) _fcap=10900 ;; esac
    case "$_fast" in ''|*[!0-9]*)
        err_json invalid_value "fast_max 须为 0（关闭）或 1000~${_fcap} 的整数（步进 100）"
        exit 1;;
    esac
    case "$_pps" in ''|*[!0-9]*)
        err_json invalid_value "pps_max 须为 0（关闭）或 1000~5000 的整数（步进 100）"
        exit 1;;
    esac
    _fast=$(printf '%s' "$_fast" | sed 's/^0*//'); [ -n "$_fast" ] || _fast=0
    _pps=$(printf '%s' "$_pps" | sed 's/^0*//'); [ -n "$_pps" ] || _pps=0
    if [ "$_fast" -ne 0 ] 2>/dev/null; then
        if [ "$_fast" -lt 1000 ] 2>/dev/null || [ "$_fast" -gt "$_fcap" ] 2>/dev/null || [ $(( _fast % 100 )) -ne 0 ] 2>/dev/null; then
            err_json invalid_value "fast_max ${_fast} 超出范围 1000~${_fcap}（步进 100）"
            exit 1
        fi
    fi
    if [ "$_pps" -ne 0 ] 2>/dev/null; then
        if [ "$_pps" -lt 1000 ] 2>/dev/null || [ "$_pps" -gt 5000 ] 2>/dev/null || [ $(( _pps % 100 )) -ne 0 ] 2>/dev/null; then
            err_json invalid_value "pps_max ${_pps} 超出范围 1000~5000（步进 100）"
            exit 1
        fi
    fi
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_fast" > "$BK/curr_fast_max_ma.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/curr_fast_max_ma.tmp"
        exit 1
    fi
    if ! mv -f "$BK/curr_fast_max_ma.tmp" "$BK/curr_fast_max_ma" 2>/dev/null; then
        err_json internal "无法写入 $BK/curr_fast_max_ma"
        exit 1
    fi
    if ! printf '%s\n' "$_pps" > "$BK/curr_pps_max_ma.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/curr_pps_max_ma.tmp"
        exit 1
    fi
    if ! mv -f "$BK/curr_pps_max_ma.tmp" "$BK/curr_pps_max_ma" 2>/dev/null; then
        err_json internal "无法写入 $BK/curr_pps_max_ma"
        exit 1
    fi
    _applied=0
    # 恒压总开关：cv_enabled=0 时只保存配置文件，不写 ko 参数
    # （参数保持原值不动；总开关关闭本身由 set-cv-enabled 写 0 取消投票）。
    _cv=$(cv_enabled_file)
    if [ "$_cv" = "1" ] && [ -e "$P/kb_curr_apply" ]; then
        [ -e "$P/kb_fast_max_ma" ] && echo "$_fast" > "$P/kb_fast_max_ma" 2>/dev/null
        [ -e "$P/kb_pps_max_ma" ] && echo "$_pps" > "$P/kb_pps_max_ma" 2>/dev/null
        echo 1 > "$P/kb_curr_apply" 2>/dev/null
        _applied=1
    fi
    _capp=$(rdf_num "$P/kb_curr_apply" 2>/dev/null || true)
    if [ "$_fast" = "0" ] && [ "$_pps" = "0" ]; then
        _detail="已取消充电电流上限"
        if [ "$_cv" = "0" ]; then
            _detail="已保存：取消充电电流上限（恒压总开关已关，只保存设置，未应用到充电）"
        elif [ "$_applied" = 0 ]; then
            _detail="已保存：取消充电电流上限（ko 未加载，下次开机生效）"
        fi
    elif [ "$_cv" = "0" ]; then
        _detail="已保存充电电流上限：fast ${_fast} mA，pps ${_pps} mA（恒压总开关已关，只保存设置，未应用到充电）"
    elif [ "$_applied" = 1 ]; then
        _detail="已应用充电电流上限：fast ${_fast} mA，pps ${_pps} mA"
    else
        _detail="已保存充电电流上限：fast ${_fast} mA，pps ${_pps} mA（ko 未加载，下次开机生效）"
    fi
    kb_log "WebUI set-curr：fast=${_fast} pps=${_pps} mA（applied=${_applied}，kb_curr_apply=${_capp:-?}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","fast_max_ma":%s,"pps_max_ma":%s,"curr_apply":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_fast")" "$(jnum "$_pps")" "$(jnum "$_capp")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-fv <mV>：满充电压（phase C）。
# 与 reset-config 同款写序：原子写 $BK/fv_mv；ko 已加载时同步写
# kb_fv_mv 并写 kb_fv_apply=1 重放投票。硬校验与 ko 的参数校验一致：
# 0（关闭）或 4400~4570（步进 10）；越界/步进不对/非数字一律拒绝
# （-EINVAL 风格，绝不钳制）。ko 未加载时只改文件（下次开机
# service.sh 重放），仍返回 ok（applied=false）。
# 参考值（batt_full_thr_mv）：v1.7 起双机同为 4570——X8U 取
# opbatt 7.8.63 batt_control 实文件值（全机型统一 4570，旧
# 「纯碳 4470」口径源自 opbatt 8.2 分档默认、与实文件不符，
# 作废）；Ace 不在 opbatt patch 机型内，按原厂 FV 4570 推导
# （kb_fv_ref_mv 按内核返回，依据分列见 log.sh）。
cmd_set_fv() {
    _fv=${1:-}
    case "$_fv" in ''|*[!0-9]*)
        err_json invalid_value "满充电压须为 0（关闭）或 4400~4570 的整数（步进 10）"
        exit 1;;
    esac
    _fv=$(printf '%s' "$_fv" | sed 's/^0*//'); [ -n "$_fv" ] || _fv=0
    if [ "$_fv" -ne 0 ] 2>/dev/null; then
        if [ "$_fv" -lt 4400 ] 2>/dev/null || [ "$_fv" -gt 4570 ] 2>/dev/null || [ $(( _fv % 10 )) -ne 0 ] 2>/dev/null; then
            err_json invalid_value "满充电压 ${_fv} 超出范围 4400~4570（步进 10）"
            exit 1
        fi
    fi
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_fv" > "$BK/fv_mv.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/fv_mv.tmp"
        exit 1
    fi
    if ! mv -f "$BK/fv_mv.tmp" "$BK/fv_mv" 2>/dev/null; then
        err_json internal "无法写入 $BK/fv_mv"
        exit 1
    fi
    _applied=0
    # 恒压总开关：cv_enabled=0 时只保存配置文件，不写 ko 参数。
    _cv=$(cv_enabled_file)
    if [ "$_cv" = "1" ] && [ -e "$P/kb_fv_apply" ]; then
        [ -e "$P/kb_fv_mv" ] && echo "$_fv" > "$P/kb_fv_mv" 2>/dev/null
        echo 1 > "$P/kb_fv_apply" 2>/dev/null
        _applied=1
    fi
    _fvapp=$(rdf_num "$P/kb_fv_apply" 2>/dev/null || true)
    if [ "$_fv" = "0" ]; then
        _detail="已取消满充电压（恢复出厂终止电压）"
        if [ "$_cv" = "0" ]; then
            _detail="已保存：取消满充电压（恒压总开关已关，只保存设置，未应用到充电）"
        elif [ "$_applied" = 0 ]; then
            _detail="已保存：取消满充电压（ko 未加载，下次开机生效）"
        fi
    elif [ "$_cv" = "0" ]; then
        _detail="已保存满充电压：${_fv} mV（恒压总开关已关，只保存设置，未应用到充电）"
    elif [ "$_applied" = 1 ]; then
        _detail="已应用满充电压：${_fv} mV"
    else
        _detail="已保存满充电压：${_fv} mV（ko 未加载，下次开机生效）"
    fi
    kb_log "WebUI set-fv：fv=${_fv} mV（applied=${_applied}，kb_fv_apply=${_fvapp:-?}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","fv_mv":%s,"fv_apply":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_fv")" "$(jnum "$_fvapp")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-fv-limits-mv <0|4500-4600 step 10>：提高满充上限。
# 0 = 关闭（充满判断恢复原厂上限）；其余须在 [4500, 4600] 步进 10。
# 硬件上限 = 软件上限 + 10 mV，由 ko 内部推导（不另设参数）。
# 非 0 值须先开启过压保护（同款门禁：抬高上限的安全防线，ko 侧
# -EPERM 同款），且过压保护上限须 ≥4600 mV（ko 侧 kb_fv_limits_mv_set
# 同款：上限 <4600 时跳闸点 limit+30 会与新满充点重合，直接 -EINVAL）。
# 与 set-pps-limits-ma 同款写序：原子写
# $BK/fv_limits_mv；ko 已加载时同步写 kb_fv_limits_mv。ko 未加载时
# 只改文件（下次开机 service.sh 重放），仍返回 ok（applied=false）。
# 越界/非步进拒绝（-EINVAL 风格，绝不钳制）。
cmd_set_fv_limits_mv() {
    _v=${1:-}
    case "$_v" in ''|*[!0-9]*)
        err_json invalid_value "满充上限须为 0 或 4500~4600 的整数（mV，步进 10）"
        exit 1;;
    esac
    _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
    if [ "$_v" != "0" ]; then
        if [ "$_v" -lt 4500 ] 2>/dev/null || [ "$_v" -gt 4600 ] 2>/dev/null || [ $(( _v % 10 )) -ne 0 ] 2>/dev/null; then
            err_json invalid_value "满充上限 ${_v} 超出范围 4500~4600 mV（步进 10，0 = 关闭）"
            exit 1
        fi
        if ! _dtbo_guard_on; then
            err_json invalid_value "须先开启过压保护，才能提高满充上限（过压保护是抬高上限的安全防线）"
            exit 1
        fi
        # ko 侧同款门禁：kb_ovp_limit_mv < 4600 时 kb_fv_limits_mv_set
        # 直接 -EINVAL（跳闸点 = 上限+30，会与新满充点重合）。只查
        # guard 时写入被 ko 拒掉、applied=0，旧文案却报「ko 未加载」，
        # 误导排查（真机实测：上限 4570 时开关点了没反应）。这里先
        # 查清并给真实原因。读不到上限值（ko 未加载且无配置）时不拦，
        # 走下面只存配置的路。
        _ol=$(rdf_num "$P/kb_ovp_limit_mv" 2>/dev/null || true)
        [ -z "$_ol" ] && _ol=$(rdf_num "$BK/ovp_limit_mv" 2>/dev/null || true)
        if [ -n "$_ol" ] && [ "$_ol" -lt 4600 ] 2>/dev/null; then
            err_json invalid_value "过压保护上限现在是 ${_ol} mV，低于 4600 时系统不让改满充上限（保护点会和满充点撞在一起）；先把过压保护上限调到 4600，再开这个开关"
            exit 1
        fi
    fi
    _applied=0
    if _dtbo_write fv_limits_mv kb_fv_limits_mv "$_v"; then _applied=1; fi
    if [ "$_v" = "0" ]; then
        _detail="满充上限已恢复原厂值"
    else
        _detail="满充上限已提高到 ${_v} mV（充满判断按 ${_v} mV）"
    fi
    if [ "$_applied" = 0 ]; then
        if [ -e "$P/kb_fv_limits_mv" ]; then
            _detail="$_detail；配置已保存，但系统这次没有接受这个值，下次开机会再试一次"
        else
            _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
        fi
    fi
    kb_log "WebUI set-fv-limits-mv：fv_limits_mv -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","fv_limits_mv":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-cv-enabled <0|1>：恒压总开关（新语义——旧语义已废弃）。
# 这是恒压（满充电压）的总开关，不是单独的 FV 开关：
#   1 = 开：写 $BK/cv_enabled=1，然后把三项电流上限自动顶到额定最大
#       值（上限是隐藏的安全顶，不再由用户直接调，见
#       _kb_limit_max_apply），再按配置文件重放满充电压；未配的
#       满充电压 = 0 = 不投票，绝不发明参考值（旧行为里 1 会把机型
#       参考值 4470 写进 FV，已废弃——参考值只是建议值，不是用户配
#       过的值，不能替用户投票）；
#   0 = 关：写 $BK/cv_enabled=0，然后向 kb_fast_max_ma /
#       kb_pps_max_ma / kb_fv_mv 写 0 并 apply=1（写 0 即取消该项投票，
#       与 set-curr/set-fv 写 0 同款），service.sh 下次重放时也会跳过
#       这两项投票。
# 注意：关总开关只取消恒压投票，不释放 DDRC 引脚（关机电压设置不受
# 影响，仍按原有逻辑工作）。ko 未加载时只写配置文件，仍返回 ok
# （applied=false）。
cmd_set_cv_enabled() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "cv_enabled 参数须为 0（关闭恒压）或 1（启用恒压）"
            exit 1
            ;;
    esac
    mkdir -p "$BK" 2>/dev/null
    if ! printf '%s\n' "$_v" > "$BK/cv_enabled.tmp" 2>/dev/null; then
        err_json internal "无法写入 $BK/cv_enabled.tmp"
        exit 1
    fi
    mv -f "$BK/cv_enabled.tmp" "$BK/cv_enabled" 2>/dev/null || {
        err_json internal "无法写入 $BK/cv_enabled"
        exit 1
    }
    _applied=0
    if [ "$_v" = "1" ]; then
        _kb_limit_max_apply
        _fv=$(rdf_num "$BK/fv_mv" 2>/dev/null || true); [ -n "$_fv" ] || _fv=0
        if [ -e "$P/kb_fv_apply" ]; then
            [ -e "$P/kb_fv_mv" ] && echo "$_fv" > "$P/kb_fv_mv" 2>/dev/null
            echo 1 > "$P/kb_fv_apply" 2>/dev/null
            _applied=1
        fi
        _detail="已启用恒压（电流上限已自动顶到最大，满充电压按已保存值重放；未配满充电压不投票）"
        [ "$_applied" = 0 ] && _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
    else
        if [ -e "$P/kb_curr_apply" ]; then
            [ -e "$P/kb_fast_max_ma" ] && echo 0 > "$P/kb_fast_max_ma" 2>/dev/null
            [ -e "$P/kb_pps_max_ma" ] && echo 0 > "$P/kb_pps_max_ma" 2>/dev/null
            echo 1 > "$P/kb_curr_apply" 2>/dev/null
            _applied=1
        fi
        if [ -e "$P/kb_fv_apply" ]; then
            [ -e "$P/kb_fv_mv" ] && echo 0 > "$P/kb_fv_mv" 2>/dev/null
            echo 1 > "$P/kb_fv_apply" 2>/dev/null
            _applied=1
        fi
        _detail="已关闭恒压（满充电压不再生效，回到原厂充电曲线；关机电压设置不受影响）"
        [ "$_applied" = 0 ] && _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
    fi
    kb_log "WebUI set-cv-enabled：cv_enabled -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","cv_enabled":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-cv-ctrl <0|1>：涓流补电总开关。
# 1 = 开启（电量快满时稳住电压、慢慢补满）；0 = 关闭。与
# set-vooc-resend 同款写序：原子写 $BK/cv_ctrl；ko 已加载
# （kb_cv_ctrl 存在）时同步写参数。ko 未加载时只改文件（下次开机
# service.sh 重放），仍返回 ok（applied=false）。只接受 0/1。
# 注意：先调好下面三个数值再开总开关（service.sh 开机重放同款顺序：
# 先写数值、最后写总开关，避免默认值先跑起来）。
cmd_set_cv_ctrl() {
    _v=${1:-}
    case "$_v" in
        0|1) ;;
        *)
            err_json invalid_value "涓流补电参数须为 0（关）或 1（开）"
            exit 1
            ;;
    esac
    _applied=0
    if _dtbo_write cv_ctrl kb_cv_ctrl "$_v"; then _applied=1; fi
    if [ "$_v" = "1" ]; then
        _detail="涓流补电已开启（接近充满后降低电流，慢慢补足）"
    else
        _detail="涓流补电已关闭"
    fi
    if [ "$_applied" = 0 ]; then
        _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
    fi
    kb_log "WebUI set-cv-ctrl：cv_ctrl -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","cv_ctrl":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-cv-thr <50-300>：涓流补电开始补流的电压差阈值 mV。
# 与 set-cv-ctrl 同款写序：原子写 $BK/cv_batt_vol_thr_mv；ko 已加载时
# 同步写 kb_cv_batt_vol_thr_mv。越界/非整数拒绝（绝不钳制）。
cmd_set_cv_thr() {
    _v=${1:-}
    case "$_v" in ''|*[!0-9]*)
        err_json invalid_value "补流电压差须为 50~300 的整数（mV）"
        exit 1;;
    esac
    _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
    if [ "$_v" -lt 50 ] 2>/dev/null || [ "$_v" -gt 300 ] 2>/dev/null; then
        err_json invalid_value "补流电压差 ${_v} 超出范围 50~300 mV"
        exit 1
    fi
    _applied=0
    if _dtbo_write cv_batt_vol_thr_mv kb_cv_batt_vol_thr_mv "$_v"; then _applied=1; fi
    _detail="开始补流的电压差已设为 ${_v} mV"
    if [ "$_applied" = 0 ]; then
        _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
    fi
    kb_log "WebUI set-cv-thr：cv_batt_vol_thr_mv -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","cv_batt_vol_thr_mv":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-cv-max-ma <500-9500>：涓流补电恒压段电流上限 mA。
# 与 set-cv-thr 同款写序：原子写 $BK/cv_max_ma；ko 已加载时同步写
# kb_cv_max_ma。越界/非整数拒绝（绝不钳制）。
cmd_set_cv_max_ma() {
    _v=${1:-}
    case "$_v" in ''|*[!0-9]*)
        err_json invalid_value "恒压段电流上限须为 500~9500 的整数（mA）"
        exit 1;;
    esac
    _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
    if [ "$_v" -lt 500 ] 2>/dev/null || [ "$_v" -gt 9500 ] 2>/dev/null; then
        err_json invalid_value "恒压段电流上限 ${_v} 超出范围 500~9500 mA"
        exit 1
    fi
    _applied=0
    if _dtbo_write cv_max_ma kb_cv_max_ma "$_v"; then _applied=1; fi
    _detail="恒压段电流上限已设为 ${_v} mA"
    if [ "$_applied" = 0 ]; then
        _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
    fi
    kb_log "WebUI set-cv-max-ma：cv_max_ma -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","cv_max_ma":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-cv-trickle-ma <100-400>：涓流补电补电电流 mA。
# 与 set-cv-thr 同款写序：原子写 $BK/cv_tc_full_ma；ko 已加载时同步写
# kb_cv_tc_full_ma。越界/非整数拒绝（绝不钳制）。
cmd_set_cv_trickle_ma() {
    _v=${1:-}
    case "$_v" in ''|*[!0-9]*)
        err_json invalid_value "补电电流须为 100~400 的整数（mA）"
        exit 1;;
    esac
    _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
    if [ "$_v" -lt 100 ] 2>/dev/null || [ "$_v" -gt 400 ] 2>/dev/null; then
        err_json invalid_value "补电电流 ${_v} 超出范围 100~400 mA"
        exit 1
    fi
    _applied=0
    if _dtbo_write cv_tc_full_ma kb_cv_tc_full_ma "$_v"; then _applied=1; fi
    _detail="补电电流已设为 ${_v} mA"
    if [ "$_applied" = 0 ]; then
        _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
    fi
    kb_log "WebUI set-cv-trickle-ma：cv_tc_full_ma -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","cv_tc_full_ma":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-cv-abs-mode <0|1>：恒压律选择（1=绝对电压律（默认），
# 0=旧相对差值锥形表）。与 set-cv-thr 同款写序：原子写
# $BK/cv_abs_mode；ko 已加载时同步写 kb_cv_abs_mode。
cmd_set_cv_abs_mode() {
    _v=${1:-}
    case "$_v" in ''|*[!0-9]*)
        err_json invalid_value "恒压律须为 0（旧锥形表）或 1（绝对电压）"
        exit 1;;
    esac
    _v=$(printf '%s' "$_v" | sed 's/^0*//'); [ -n "$_v" ] || _v=0
    case "$_v" in 0|1) ;; *)
        err_json invalid_value "恒压律 ${_v} 超出范围 0~1"
        exit 1;;
    esac
    _applied=0
    if _dtbo_write cv_abs_mode kb_cv_abs_mode "$_v"; then _applied=1; fi
    if [ "$_v" = "1" ]; then
        _detail="恒压律已设为绝对电压"
    else
        _detail="恒压律已设为旧相对差值锥形表"
    fi
    if [ "$_applied" = 0 ]; then
        _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
    fi
    kb_log "WebUI set-cv-abs-mode：cv_abs_mode -> ${_v}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","cv_abs_mode":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_v")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# set-cv-abs-off <entry 0-300> <cv 0-100> <tc 0-300> <tc_full 0-300> <soc 0-95>：
# 绝对电压律阈值偏移（均相对满充电压 FV 的 mV 差；phonecfg13）。
# 与 set-cv-thr 同款写序：逐个原子写 $BK 文件；ko 已加载时同步写参数。
# 任一越界/非整数整体拒绝（绝不钳制、绝不部分写入）。
cmd_set_cv_abs_off() {
    _e=${1:-}; _c=${2:-}; _t=${3:-}; _f=${4:-}; _s=${5:-}
    for _x in "$_e" "$_c" "$_t" "$_f" "$_s"; do
        case "$_x" in ''|*[!0-9]*)
            err_json invalid_value "绝对电压偏移须为非负整数（entry/cv/tc/tc_full/soc 五项）"
            exit 1;;
        esac
    done
    _e=$(printf '%s' "$_e" | sed 's/^0*//'); [ -n "$_e" ] || _e=0
    _c=$(printf '%s' "$_c" | sed 's/^0*//'); [ -n "$_c" ] || _c=0
    _t=$(printf '%s' "$_t" | sed 's/^0*//'); [ -n "$_t" ] || _t=0
    _f=$(printf '%s' "$_f" | sed 's/^0*//'); [ -n "$_f" ] || _f=0
    _s=$(printf '%s' "$_s" | sed 's/^0*//'); [ -n "$_s" ] || _s=0
    if [ "$_e" -gt 300 ] 2>/dev/null || [ "$_c" -gt 100 ] 2>/dev/null || \
       [ "$_t" -gt 300 ] 2>/dev/null || [ "$_f" -gt 300 ] 2>/dev/null || \
       [ "$_s" -gt 95 ] 2>/dev/null; then
        err_json invalid_value "绝对电压偏移超出范围（entry 0~300 / cv 0~100 / tc 0~300 / tc_full 0~300 / soc 0~95）"
        exit 1
    fi
    _applied=0
    if _dtbo_write cv_abs_entry_off kb_cv_abs_entry_off "$_e"; then _applied=1; fi
    _dtbo_write cv_abs_cv_off kb_cv_abs_cv_off "$_c" >/dev/null 2>&1
    _dtbo_write cv_abs_tc_off kb_cv_abs_tc_off "$_t" >/dev/null 2>&1
    _dtbo_write cv_abs_tc_full_off kb_cv_abs_tc_full_off "$_f" >/dev/null 2>&1
    _dtbo_write cv_abs_soc kb_cv_abs_soc "$_s" >/dev/null 2>&1
    _detail="绝对电压偏移已设为 entry=${_e} cv=${_c} tc=${_t} tc_full=${_f} soc=${_s}"
    if [ "$_applied" = 0 ]; then
        _detail="$_detail；ko 未加载，配置已保存，下次开机生效"
    fi
    kb_log "WebUI set-cv-abs-off：entry=${_e} cv=${_c} tc=${_t} tc_full=${_f} soc=${_s}（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","cv_abs_entry_off":%s,"cv_abs_cv_off":%s,"cv_abs_tc_off":%s,"cv_abs_tc_full_off":%s,"cv_abs_soc":%s,"applied":%s,"detail":%s}\n' \
        "$(jnum "$_e")" "$(jnum "$_c")" "$(jnum "$_t")" "$(jnum "$_f")" "$(jnum "$_s")" "$(jbool "$_applied")" "$(jstr "$_detail")"
}

# restart-client：重新应用全部已配值（相当于重启客户端；
# 本模块无持久后端进程可重启（kb_httpd 只读状态，不持有投票），
# 故重放一遍电压 override + 电流 + FV + UFCS 的投票 + 温控伪装，
# 等价于 service.sh 的重放顺序）。
# 配置文件缺失视为 0（不投票）；ko 未加载时只返回 applied=false。
# 温控：看门狗已触发过时不重开伪装（需用户在 WebUI 重新开启）。
cmd_restart_client() {
    # fail-closed：原厂模式（$BK/skip 存在）下拒绝重放。
    # restore 之后 skip=true 表示用户要原厂状态；此时若重放全部已配值
    # 并重开温控伪装，会把原厂模式悄悄取消。拒绝时不写任何 ko 参数、
    # 不碰温控、不改任何文件（只记一行日志）。前端 run() 会把 detail
    # 以 err 样式显示在 restartMsg。
    if [ -f "$BK/skip" ]; then
        kb_log "WebUI restart-client：已拒绝（原厂模式 skip=true，未重放任何已配值）"
        err_json skipped "原厂模式下不重放已配值；如需重新应用，请先关闭原厂模式"
        exit 1
    fi
    _applied=0
    if [ -e "$P/uv_apply" ]; then
        echo 1 > "$P/uv_apply" 2>/dev/null
        _applied=1
    fi
    # 恒压总开关：cv_enabled=0 时电流上限与满充电压重放为 0
    # （取消投票），与 service.sh 的重放门控一致。cv=1 时三项电流上限
    # 由 _kb_limit_max_apply 自动顶到额定最大值（隐藏安全顶）。
    _cv=$(cv_enabled_file)
    if [ "$_cv" = "0" ]; then
        if [ -e "$P/kb_curr_apply" ]; then
            [ -e "$P/kb_fast_max_ma" ] && echo 0 > "$P/kb_fast_max_ma" 2>/dev/null
            [ -e "$P/kb_pps_max_ma" ] && echo 0 > "$P/kb_pps_max_ma" 2>/dev/null
            echo 1 > "$P/kb_curr_apply" 2>/dev/null
            _applied=1
        fi
    else
        _kb_limit_max_apply
        [ -e "$P/kb_curr_apply" ] && _applied=1
    fi
    _fv=$(rdf_num "$BK/fv_mv" 2>/dev/null || true); [ -n "$_fv" ] || _fv=0
    if [ "$_cv" = "0" ]; then _fv=0; fi
    if [ -e "$P/kb_fv_apply" ]; then
        [ -e "$P/kb_fv_mv" ] && echo "$_fv" > "$P/kb_fv_mv" 2>/dev/null
        echo 1 > "$P/kb_fv_apply" 2>/dev/null
        _applied=1
    fi
    _ufcs=$(rdf_num "$BK/ufcs_off" 2>/dev/null || true); [ -n "$_ufcs" ] || _ufcs=0
    if [ -e "$P/kb_ufcs_off" ]; then
        echo "$_ufcs" > "$P/kb_ufcs_off" 2>/dev/null
        _applied=1
    fi
    _svooc=$(rdf_num "$BK/svooc_off" 2>/dev/null || true); [ -n "$_svooc" ] || _svooc=0
    if [ -e "$P/kb_svooc_off" ]; then
        echo "$_svooc" > "$P/kb_svooc_off" 2>/dev/null
        _applied=1
    fi
    _ufcsstep=$(rdf_num "$BK/ufcs_step_ma" 2>/dev/null || true); [ -n "$_ufcsstep" ] || _ufcsstep=0
    if [ -e "$P/kb_ufcs_step_ma" ]; then
        echo "$_ufcsstep" > "$P/kb_ufcs_step_ma" 2>/dev/null
        _applied=1
    fi
    # SVOOC 满血重发也随 restart-client 重放：文件缺失=0（关）。
    _voocresend=$(rdf_num "$BK/vooc_resend" 2>/dev/null || true); [ -n "$_voocresend" ] || _voocresend=0
    if [ -e "$P/kb_vooc_resend" ]; then
        echo "$_voocresend" > "$P/kb_vooc_resend" 2>/dev/null
        _applied=1
    fi
    # SVOOC 曲线提速（phonecfg22）也随 restart-client 重放：先上限
    # （文件是 mA，参数是 100mA 档位）后开关；文件缺失=上限 10000、
    # 开关 0（关）。参数不存在（Ace）时 [ -e ] 守卫静默跳过。
    _vcurvemax=$(rdf_num "$BK/vooc_curve_max_ma" 2>/dev/null || true); [ -n "$_vcurvemax" ] || _vcurvemax=10000
    if [ -e "$P/kb_vooc_curve_max" ]; then
        echo $((_vcurvemax / 100)) > "$P/kb_vooc_curve_max" 2>/dev/null
        _applied=1
    fi
    _vcurveboost=$(rdf_num "$BK/vooc_curve_boost" 2>/dev/null || true); [ -n "$_vcurveboost" ] || _vcurveboost=0
    if [ -e "$P/kb_vooc_curve_boost" ]; then
        echo "$_vcurveboost" > "$P/kb_vooc_curve_boost" 2>/dev/null
        _applied=1
    fi
    # PPS 关闭与充电器复位策略也随 restart-client 重放。
    _ppsoff=$(rdf_num "$BK/pps_off" 2>/dev/null || true); [ -n "$_ppsoff" ] || _ppsoff=0
    if [ -e "$P/kb_pps_off" ]; then
        echo "$_ppsoff" > "$P/kb_pps_off" 2>/dev/null
        _applied=1
    fi
    _chgmax=$(rdf_num "$BK/chg_reset_max" 2>/dev/null || true); [ -n "$_chgmax" ] || _chgmax=2
    _chgdelay=$(rdf_num "$BK/chg_reset_delay" 2>/dev/null || true); [ -n "$_chgdelay" ] || _chgdelay=180
    if [ -e "$P/kb_chg_reset_max" ]; then
        echo "$_chgmax" > "$P/kb_chg_reset_max" 2>/dev/null
        _applied=1
    fi
    if [ -e "$P/kb_chg_reset_delay" ]; then
        echo "$_chgdelay" > "$P/kb_chg_reset_delay" 2>/dev/null
        _applied=1
    fi
    _tspoof=$(rdf_num "$BK/thermal_spoof_on" 2>/dev/null || true); [ -n "$_tspoof" ] || _tspoof=0
    if [ "$_tspoof" = "1" ] && [ ! -f "$BK/thermal_watchdog_tripped" ]; then
        if [ -f "$MODDIR/service.sh" ]; then
            sh "$MODDIR/service.sh" thermal-start >/dev/null 2>&1
            sh "$MODDIR/service.sh" thermal-bind-once >/dev/null 2>&1
        fi
    fi
    kb_log "WebUI restart-client：已重放全部已配值（applied=${_applied}）"
    printf '{"schema":"kbwebui/1","result":"ok","code":"ok","applied":%s,"detail":%s}\n' \
        "$(jbool "$_applied")" "$(jstr "已重新应用全部已配值（电压 override、电流上限、满充电压、UFCS、SVOOC、PPS、UFCS 上限、UFCS 电流下限、SVOOC 满血重发、充电器复位策略、温控）")"
}

# history <sub>：充电历史。
# 存储：$BK/history.jsonl，每行一个采样点（service.sh 的采样循环每 5s
# 写一行，由 status-fast 的 live 字段投影而来）：
#   {"ts":<ms>,"v":<mV>,"i":<mA>,"p":<mW>,"t":<decidegrees|null>,
#    "s":<ui_soc>,"c":<chip_soc>,"u":<0|1|null>,"r":"<protocol_tag>"}
# 本命令只读不写（set-enabled 除外）。文件上限 2MB（采样循环负责轮转，
# 保留最新 12000 行，丢弃数记在 $BK/history_dropped）；文件缺失或
# 为空时 cycles/range 返回空数组 + samples=0，不报错（前端显示
# “暂无历史数据”）。
# cycles：按 usb_online 翻转分段——0→1 开一段充电，1→0 开一段放电；
#   段在反向翻转或文件末尾闭合；首段（文件开头即处于某状态，开始
#   时间未知）与末尾未闭合的段都标 truncated=true。
# range：返回 [start_ms,end_ms) 内降采样后的行 + 区间统计（充电/
#   放电的 mAh 与 Wh 按相邻采样 dt 积分，充电 = ibat<0，即电流流入
#   电池的方向；dt>30s 的间隔不积分——那是采样中断留下的空洞，不
#   是连续充电）。
# set-enabled <0|1>：写 $BK/history_enabled（缺失 = 1，默认开）；
#   关后采样循环在下一轮退出，已存数据保留。
cmd_history() {
    _sub=${1:-status}
    case "$_sub" in
    status)
        _en=1
        [ -f "$BK/history_enabled" ] && _en=$(rdf_num "$BK/history_enabled" 2>/dev/null || echo 1)
        case "$_en" in 0|1) ;; *) _en=1;; esac
        _rec=0
        _pid=$(cat "$BK/.history_loop.pid" 2>/dev/null | tr -d '[:space:]' || true)
        if [ -n "$_pid" ]; then
            kill -0 "$_pid" 2>/dev/null && _rec=1
        fi
        _samples=0; _bytes=0; _oldest=""; _newest=""; _dropped=0
        if [ -f "$BK/history.jsonl" ]; then
            _bytes=$(wc -c < "$BK/history.jsonl" 2>/dev/null | tr -d '[:space:]' || echo 0)
            _samples=$(wc -l < "$BK/history.jsonl" 2>/dev/null | tr -d '[:space:]' || echo 0)
            _oldest=$(head -n 1 "$BK/history.jsonl" 2>/dev/null | awk '{ s=index($0,"\"ts\":"); if (s) { r=substr($0,s+5); sub(/[^0-9].*/,"",r); print r; exit } }')
            _newest=$(tail -n 1 "$BK/history.jsonl" 2>/dev/null | awk '{ s=index($0,"\"ts\":"); if (s) { r=substr($0,s+5); sub(/[^0-9].*/,"",r); print r; exit } }')
        fi
        [ -f "$BK/history_dropped" ] && _dropped=$(rdf_num "$BK/history_dropped" 2>/dev/null || echo 0)
        printf '{"schema":"kbwebui/1","result":"ok","enabled":%s,"recording":%s,"samples":%s,"bytes":%s,"oldest_ms":%s,"newest_ms":%s,"interval_s":5,"cap_bytes":2097152,"dropped":%s}\n' \
            "$(jnum "$_en")" "$(jbool "$_rec")" "$(jnum "$_samples")" "$(jnum "$_bytes")" "$(jnum "$_oldest")" "$(jnum "$_newest")" "$(jnum "$_dropped")"
        ;;
    cycles)
        _limit=${2:-20}
        case "$_limit" in ''|*[!0-9]*)
            err_json invalid_value "cycles limit 须为数字"
            exit 1;;
        esac
        [ "$_limit" -gt 100 ] 2>/dev/null && _limit=100
        _samples=0; _dropped=0
        [ -f "$BK/history.jsonl" ] && _samples=$(wc -l < "$BK/history.jsonl" 2>/dev/null | tr -d '[:space:]' || echo 0)
        [ -f "$BK/history_dropped" ] && _dropped=$(rdf_num "$BK/history_dropped" 2>/dev/null || echo 0)
        if [ -f "$BK/history.jsonl" ]; then
            _arr=$(awk -v limit="$_limit" '
  function fld(l, k,    s, r) {
  s = index(l, "\"" k "\":")
  if (s == 0) return ""
  r = substr(l, s + length(k) + 3)
  sub(/[^0-9-].*/, "", r)
  return r
  }
  function emit(   o) {
  o = "{\"start_ms\":" c_start ",\"end_ms\":" (c_end == "" ? "null" : c_end) ",\"kind\":\"" c_kind "\",\"truncated\":" (c_trunc ? "true" : "false") ",\"start_soc\":" (c_ssoc == "" ? "null" : c_ssoc) ",\"end_soc\":" (c_esoc == "" ? "null" : c_esoc) ",\"max_power_mw\":" (c_maxp == "" ? "null" : c_maxp) ",\"max_temp_decic\":" (c_maxt == "" ? "null" : c_maxt) ",\"samples\":" c_n "}"
  n++
  cyc[n] = o
  }
  {
  ts = fld($0, "ts"); u = fld($0, "u"); s = fld($0, "s"); p = fld($0, "p"); t = fld($0, "t")
  if (ts == "") next
  if (c_start == "") {
    c_start = ts; c_kind = (u == "1" ? "charge" : "discharge"); c_trunc = 1
    c_ssoc = s; c_esoc = s; c_maxp = ""; c_maxt = ""; c_n = 0; prev_u = u
  } else if (u != "" && prev_u != "" && u != prev_u) {
    c_end = prev_ts; emit()
    c_start = ts; c_kind = (u == "1" ? "charge" : "discharge"); c_trunc = 0
    c_ssoc = s; c_esoc = s; c_maxp = ""; c_maxt = ""; c_n = 0; prev_u = u
  }
  c_esoc = s
  if (p != "") { ap = (p < 0 ? -p : p); if (c_maxp == "" || ap > c_maxp) c_maxp = ap }
  if (t != "") { tt = t + 0; if (c_maxt == "" || tt > c_maxt) c_maxt = tt }
  c_n++
  prev_ts = ts
  if (u != "") prev_u = u
  }
  END {
  if (c_start != "") { c_end = prev_ts; c_trunc = 1; emit() }
  first = n - limit + 1; if (first < 1) first = 1
  for (i = first; i <= n; i++) { if (i > first) printf ","; printf "%s", cyc[i] }
}' "$BK/history.jsonl")
        else
            _arr=""
        fi
        printf '{"schema":"kbwebui/1","result":"ok","cycles":[%s],"samples":%s,"dropped":%s}\n' "$_arr" "$_samples" "$_dropped"
        ;;
    range)
        _start=${2:-}; _end=${3:-}; _maxp=${4:-200}
        case "$_start" in ''|*[!0-9]*)
            err_json invalid_value "range start_ms 须为毫秒时间戳"
            exit 1;;
        esac
        case "$_end" in ''|*[!0-9]*)
            err_json invalid_value "range end_ms 须为毫秒时间戳"
            exit 1;;
        esac
        case "$_maxp" in ''|*[!0-9]*) _maxp=200;; esac
        [ "$_maxp" -gt 1000 ] 2>/dev/null && _maxp=1000
        [ "$_maxp" -lt 1 ] 2>/dev/null && _maxp=1
        if [ "$_end" -le "$_start" ] 2>/dev/null; then
            err_json invalid_value "range end_ms 须大于 start_ms"
            exit 1
        fi
        if [ -f "$BK/history.jsonl" ]; then
            _out=$(awk -v start="$_start" -v end="$_end" -v maxp="$_maxp" '
  function fld(l, k,    s, r) {
  s = index(l, "\"" k "\":")
  if (s == 0) return ""
  r = substr(l, s + length(k) + 3)
  sub(/[^0-9-].*/, "", r)
  return r
  }
  function num(x) { return (x == "" ? "null" : x) }
  {
  ts = fld($0, "ts")
  if (ts == "" || ts < start || ts >= end) next
  v = fld($0, "v"); i = fld($0, "i"); p = fld($0, "p"); t = fld($0, "t"); s = fld($0, "s")
  if (prev_ts != "") {
    dt = (ts - prev_ts) / 1000
    if (dt > 0 && dt <= 30 && prev_i != "") {
      if (prev_i < 0) { chg_mah += -prev_i * dt / 3600; if (prev_p != "" && prev_p < 0) chg_wh += -prev_p * dt / 3600000 }
      else if (prev_i > 0) { dis_mah += prev_i * dt / 3600; if (prev_p != "" && prev_p > 0) dis_wh += prev_p * dt / 3600000 }
    }
  }
  n++
  rows[n] = $0
  if (n == 1) soc_first = s
  soc_last = s
  if (v != "") { vv = v + 0; if (vmin == "" || vv < vmin) vmin = vv; if (vmax == "" || vv > vmax) vmax = vv }
  if (i != "") { ii = i + 0; if (imin == "" || ii < imin) imin = ii; if (imax == "" || ii > imax) imax = ii }
  if (t != "") { tt = t + 0; if (tmin == "" || tt < tmin) tmin = tt; if (tmax == "" || tt > tmax) tmax = tt }
  prev_ts = ts; prev_i = i; prev_p = p
  }
  END {
  stride = int((n + maxp - 1) / maxp); if (stride < 1) stride = 1
  printf "{\"rows\":["
  shown = 0
  for (k = 1; k <= n; k += stride) { if (shown) printf ","; printf "%s", rows[k]; shown++ }
  if (n > 0 && (n - 1) % stride != 0) { printf ",%s", rows[n] }
  printf "],\"stats\":{\"samples\":%d,\"charge_mah\":%.2f,\"discharge_mah\":%.2f,\"charge_wh\":%.2f,\"discharge_wh\":%.2f,\"soc_start\":%s,\"soc_end\":%s,\"soc_delta\":%s,\"v_min_mv\":%s,\"v_max_mv\":%s,\"i_min_ma\":%s,\"i_max_ma\":%s,\"t_min_c\":%s,\"t_max_c\":%s}}",
    n, chg_mah, dis_mah, chg_wh, dis_wh,
    num(soc_first), num(soc_last), (soc_first == "" || soc_last == "" ? "null" : soc_last - soc_first),
    num(vmin), num(vmax), num(imin), num(imax),
    (tmin == "" ? "null" : sprintf("%.1f", tmin / 10)), (tmax == "" ? "null" : sprintf("%.1f", tmax / 10))
}' "$BK/history.jsonl")
        else
            _out='{"rows":[],"stats":{"samples":0,"charge_mah":0.00,"discharge_mah":0.00,"charge_wh":0.00,"discharge_wh":0.00,"soc_start":null,"soc_end":null,"soc_delta":null,"v_min_mv":null,"v_max_mv":null,"i_min_ma":null,"i_max_ma":null,"t_min_c":null,"t_max_c":null}}'
        fi
        printf '{"schema":"kbwebui/1","result":"ok","range":%s}\n' "$_out"
        ;;
    set-enabled)
        _v=${2:-}
        case "$_v" in
            0|1) ;;
            *)
                err_json invalid_value "history set-enabled 参数须为 0（关闭历史记录）或 1（开启历史记录）"
                exit 1
                ;;
        esac
        mkdir -p "$BK" 2>/dev/null
        if ! printf '%s\n' "$_v" > "$BK/history_enabled.tmp" 2>/dev/null; then
            err_json internal "无法写入 $BK/history_enabled.tmp"
            exit 1
        fi
        mv -f "$BK/history_enabled.tmp" "$BK/history_enabled" 2>/dev/null || {
            err_json internal "无法写入 $BK/history_enabled"
            exit 1
        }
        if [ "$_v" = "0" ]; then
            _detail="已关闭历史记录（采样循环将在下一轮退出，已存数据保留）"
        else
            _detail="已开启历史记录（采样循环将在下次开机 service.sh 运行时启动）"
        fi
        kb_log "WebUI history set-enabled：history_enabled -> ${_v}"
        printf '{"schema":"kbwebui/1","result":"ok","code":"ok","history_enabled":%s,"detail":%s}\n' \
            "$(jnum "$_v")" "$(jstr "$_detail")"
        ;;
    *)
        err_json usage "用法：history [status | cycles [limit] | range <start_ms> <end_ms> [max_points] | set-enabled <0|1>]"
        exit 1
        ;;
    esac
}


# _do_restore：运行 restore.sh 一次（restore 与 uninstall 的共享代码
# 路径，不是复制）。置 _restore_rc（0=成功）与 _restore_tail（最后
# 20 行的 JSON 数组）。ko 未加载或 restore.sh 缺失时不运行脚本，
# _restore_rc=1、_restore_tail=[]，由调用方按 module_not_loaded /
# internal 处理。restore.sh 的 stdout（含低电压警告与各步输出）进
# $BK/.webui_restore.out；返回 0 当且仅当 restore.sh 退出码为 0。
_do_restore() {
_restore_rc=1; _restore_tail="[]"
[ -e "$P/adsp_write" ] || return 1
[ -f "$MODDIR/restore.sh" ] || { kb_log "WebUI restore：restore.sh 缺失，无法恢复"; return 1; }
_out="$BK/.webui_restore.out"
mkdir -p "$BK" 2>/dev/null
rm -f "$_out"
kb_log "WebUI restore：开始执行 restore.sh 恢复原值"
sh "$MODDIR/restore.sh" > "$_out" 2>&1
_restore_rc=$?
_restore_tail=$(tail_file_json "$_out" 20)
kb_log "WebUI restore：restore.sh 结束 rc=$_restore_rc"
[ "$_restore_rc" = 0 ]
}

# restore：跑 restore.sh 恢复流程（V12：action.sh 已移除，逻辑在
# restore.sh，行为不变）。本命令只输出一行 JSON（含最后 20 行输出
# 尾 + rc）。长操作经 run-bg restore + op-result 轮询。
cmd_restore() {
if [ ! -e "$P/adsp_write" ]; then
err_json module_not_loaded "ko 未加载（无 $P/adsp_write），拒绝恢复"
exit 1
fi
if [ ! -f "$MODDIR/restore.sh" ]; then
err_json internal "restore.sh 缺失，无法恢复"
exit 1
fi
_do_restore
if [ "$_restore_rc" = 0 ]; then
printf '{"schema":"kbwebui/1","result":"ok","code":"ok","rc":0,"output_tail":%s}\n' "$_restore_tail"
exit 0
else
printf '{"schema":"kbwebui/1","result":"error","code":"restore_failed","rc":%s,"output_tail":%s}\n' "$(jnum "$_restore_rc")" "$_restore_tail"
exit 1
fi
}

# uninstall：先跑完整 restore，成功才安排卸载；restore 失败/拒绝时
# 一个标记都不碰（fail-closed：ADSP 仍是非原厂值时绝不能卸载，
# 否则 uninstall.sh 无法回写 ADSP）。成功后 touch $MODDIR/remove
# （KernelSU/Magisk 下次开机删除模块）+ $MODDIR/disable（若重启先
# 于删除，ko 也不再加载），再写 $BK/.webui_uninstalled 标记让持久
# 后端 kb_httpd 停服（它每轮都检查该标记；这里不直接杀它——正在
# 处理的这次 uninstall 回复必须先送达）。
# 成功回复：{result:"ok",code:"ok",restore:{...},uninstall:
# {scheduled:true,needs_reboot:true,remove_flag:true}}；restore 失
# 败：{result:"error",code:"restore_failed",restore:{...},
# uninstall:{scheduled:false}}。长操作经 run-bg uninstall +
# op-result 轮询（与 restore 同款）。
cmd_uninstall() {
if [ ! -e "$P/adsp_write" ]; then
kb_log "WebUI uninstall：ko 未加载，拒绝卸载（未触碰 remove/disable 标记）"
printf '{"schema":"kbwebui/1","result":"error","code":"module_not_loaded","restore":{"result":"error","code":"module_not_loaded","rc":1,"output_tail":[]},"uninstall":{"scheduled":false}}\n'
exit 1
fi
if [ ! -f "$MODDIR/restore.sh" ]; then
kb_log "WebUI uninstall：restore.sh 缺失，拒绝卸载（未触碰 remove/disable 标记）"
printf '{"schema":"kbwebui/1","result":"error","code":"internal","restore":{"result":"error","code":"internal","rc":1,"output_tail":[]},"uninstall":{"scheduled":false}}\n'
exit 1
fi
_do_restore
if [ "$_restore_rc" != 0 ]; then
kb_log "WebUI uninstall：restore 失败 rc=$_restore_rc，卸载已中止（未触碰 remove/disable 标记）"
printf '{"schema":"kbwebui/1","result":"error","code":"restore_failed","restore":{"result":"error","code":"restore_failed","rc":%s,"output_tail":%s},"uninstall":{"scheduled":false}}\n' "$(jnum "$_restore_rc")" "$_restore_tail"
exit 1
fi
mkdir -p "$BK" 2>/dev/null
touch "$MODDIR/remove" 2>/dev/null
_rm=0; [ -f "$MODDIR/remove" ] && _rm=1
touch "$MODDIR/disable" 2>/dev/null
_dis=0; [ -f "$MODDIR/disable" ] && _dis=1
if [ "$_rm" != 1 ] || [ "$_dis" != 1 ]; then
kb_log "WebUI uninstall：restore 成功，但 remove/disable 标记创建失败（remove=$_rm disable=$_dis），卸载未安排"
printf '{"schema":"kbwebui/1","result":"error","code":"uninstall_failed","restore":{"result":"ok","code":"ok","rc":0,"output_tail":%s},"uninstall":{"scheduled":false}}\n' "$_restore_tail"
exit 1
fi
printf 'uninstalled\n' > "$BK/.webui_uninstalled" 2>/dev/null
kb_log "WebUI uninstall：restore 成功，已安排卸载（remove+disable 标记已创建，需重启）"
printf '{"schema":"kbwebui/1","result":"ok","code":"ok","restore":{"result":"ok","code":"ok","rc":0,"output_tail":%s},"uninstall":{"scheduled":true,"needs_reboot":true,"remove_flag":true}}\n' "$_restore_tail"
exit 0
}

# run-bg / op-result：长操作（set-target / restore）走后台，避免
# ksu.exec 同步桥阻塞 WebView 主线程；JS 用 op-result 轮询结果。
# 模型取自上游 webui.sh 的同名命令（双 fork + setsid + 关继承 fd）。
cmd_run_bg() {
if [ "$#" -lt 2 ]; then
err_json usage "run-bg 需要 <tag> <子命令...>"
exit 2
fi
_tag=$1
shift
case "$_tag" in
*[!A-Za-z0-9_-]*|"")
err_json usage "run-bg 的 tag 只允许字母数字 _ -"
exit 2;;
esac
_out="$BK/.webui_op.$_tag.out"
_rcf="$BK/.webui_op.$_tag.rc"
mkdir -p "$BK" 2>/dev/null
rm -f "$_out" "$_rcf"
if command -v setsid >/dev/null 2>&1; then _bg="setsid"; else _bg=""; fi
# shellcheck disable=SC2086
( ( exec $_bg sh -c 'o=$1; r=$2; shift 2; sh "$0" "$@" >"$o" 2>&1; echo $? >"$r.tmp" && mv -f "$r.tmp" "$r"' \
"$MODDIR/webui.sh" "$_out" "$_rcf" "$@") \
</dev/null >/dev/null 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- &) &
printf '{"schema":"kbwebui/1","result":"ok","code":"started"}\n'
}

cmd_op_result() {
_tag=${1:-op}
case "$_tag" in
*[!A-Za-z0-9_-]*|"")
err_json usage "op-result 的 tag 只允许字母数字 _ -"
exit 2;;
esac
_out="$BK/.webui_op.$_tag.out"
_rcf="$BK/.webui_op.$_tag.rc"
if [ -f "$_rcf" ]; then
if [ -s "$_out" ]; then
cat "$_out" 2>/dev/null
else
err_json internal "后台操作无输出"
fi
printf 'RC=%s\n' "$(cat "$_rcf" 2>/dev/null)"
rm -f "$_out" "$_rcf"
else
printf '{"schema":"kbwebui/1","result":"busy","code":"running"}\n'
fi
}

# ---------- 入口 ----------
# kb_dispatch：子命令分发（V12：抽成函数；直接调用时行为与旧的顶层
# case 逐字相同）。读状态走 kb_httpd（C 持久后端），写操作走本脚本。
kb_dispatch() {
case "${1:-}" in
status)
cmd_status
;;
status-fast)
cmd_status_fast
;;
log)
shift
cmd_log "$@"
;;
clear-log)
cmd_clear_log
;;
clean-crash)
cmd_clean_crash
;;
clean-backup)
cmd_clean_backup
;;
clean-history)
cmd_clean_history
;;
set-target)
shift
cmd_set_target "$@"
;;
set-ufcs-off)
shift
cmd_set_ufcs_off "$@"
;;
set-svooc-off)
shift
cmd_set_svooc_off "$@"
;;
set-pps-off)
shift
cmd_set_pps_off "$@"
;;
set-chg-reset-config)
shift
cmd_set_chg_reset_config "$@"
;;
set-chg-reset)
cmd_set_chg_reset
;;
set-chg-auto-reset)
shift
cmd_set_chg_auto_reset "$@"
;;
set-plc-ignore)
shift
cmd_set_plc_ignore "$@"
;;
set-liquid-mitigation)
shift
cmd_set_liquid_mitigation "$@"
;;
set-curr-convergence)
shift
cmd_set_curr_convergence "$@"
;;
set-curr-inc-wait-cycles)
shift
cmd_set_curr_inc_wait_cycles "$@"
;;
set-cable-override)
shift
cmd_set_cable_override "$@"
;;
set-curve-vote)
shift
cmd_set_curve_vote "$@"
;;
set-curve-interp)
shift
cmd_set_curve_interp "$@"
;;
set-real-soc)
shift
cmd_set_real_soc "$@"
;;
set-official-full-mode)
shift
cmd_set_official_full_mode "$@"
;;
set-ovp-guard)
shift
cmd_set_ovp_guard "$@"
;;
set-ovp-limit)
shift
cmd_set_ovp_limit "$@"
;;
set-vooc-target)
shift
cmd_set_vooc_target "$@"
;;
set-vooc-resend)
shift
cmd_set_vooc_resend "$@"
;;
set-vooc-curve-boost)
shift
cmd_set_vooc_curve_boost "$@"
;;
set-vooc-curve-max)
shift
cmd_set_vooc_curve_max "$@"
;;
set-mmi-charging-enable)
shift
cmd_set_mmi_charging_enable "$@"
;;
set-led-suppress)
shift
cmd_set_led_suppress "$@"
;;
set-ufcs-ibus-over)
shift
cmd_set_ufcs_ibus_over "$@"
;;
set-ufcs-ibat-over)
shift
cmd_set_ufcs_ibat_over "$@"
;;
set-lcf-remove)
shift
cmd_set_lcf_remove "$@"
;;
set-pps-step)
shift
cmd_set_pps_step "$@"
;;
set-pps-limits-ma)
shift
cmd_set_pps_limits_ma "$@"
;;
history)
shift
cmd_history "$@"
;;
set-ufcs-step)
shift
cmd_set_ufcs_step "$@"
;;
set-curr)
shift
cmd_set_curr "$@"
;;
set-fv)
shift
cmd_set_fv "$@"
;;
set-fv-limits-mv)
shift
cmd_set_fv_limits_mv "$@"
;;
set-cv-enabled)
shift
cmd_set_cv_enabled "$@"
;;
set-cv-ctrl)
shift
cmd_set_cv_ctrl "$@"
;;
set-cv-thr)
shift
cmd_set_cv_thr "$@"
;;
set-cv-max-ma)
shift
cmd_set_cv_max_ma "$@"
;;
set-cv-trickle-ma)
shift
cmd_set_cv_trickle_ma "$@"
;;
set-cv-abs-mode)
shift
cmd_set_cv_abs_mode "$@"
;;
set-cv-abs-off)
shift
cmd_set_cv_abs_off "$@"
;;
set-thermal)
shift
cmd_set_thermal "$@"
;;
set-thermal-table-rw)
shift
cmd_set_thermal_table_rw "$@"
;;
set-profile-turbo)
shift
cmd_set_profile_turbo "$@"
;;
set-profile-night)
shift
cmd_set_profile_night "$@"
;;
profile-state)
cmd_profile_state
;;
fv-raise-state)
cmd_fv_raise_state
;;
set-fv-raise)
shift
cmd_set_fv_raise "$@"
;;
brightness-state)
cmd_brightness_state
;;
set-brightness)
shift
cmd_set_brightness "$@"
;;
refresh-state)
cmd_refresh_state
;;
set-refresh-lock)
shift
cmd_set_refresh_lock "$@"
;;
vooc-cap-state)
cmd_vooc_cap_state
;;
ffc-state)
cmd_ffc_state
;;
display-state)
cmd_display_state
;;
set-tbat-pin)
shift
cmd_set_tbat_pin "$@"
;;
set-batt-spoof)
shift
cmd_set_batt_spoof "$@"
;;
set-thermal-remove)
shift
cmd_set_thermal_remove "$@"
;;
set-proto-pref)
shift
cmd_set_proto_pref "$@"
;;
set-curr-override)
shift
cmd_set_curr_override "$@"
;;
set-rise-gates)
shift
cmd_set_rise_gates "$@"
;;
set-reserve-soc-zero)
shift
cmd_set_reserve_soc_zero "$@"
;;
set-ffc-extend)
shift
cmd_set_ffc_extend "$@"
;;
set-dec-cv-cc)
shift
cmd_set_dec_cv_cc "$@"
;;
set-fake-vooc-check-off)
shift
cmd_set_fake_vooc_check_off "$@"
;;
set-vooc-cap-raise)
shift
cmd_set_vooc_cap_raise "$@"
;;
set-thermal-override)
shift
cmd_set_thermal_override "$@"
;;
restart-client)
cmd_restart_client
;;
reset-config)
cmd_reset_config
;;
restore)
cmd_restore
;;
uninstall)
cmd_uninstall
;;
run-bg)
shift
cmd_run_bg "$@"
;;
op-result)
shift
cmd_op_result "$@"
;;
*)
err_json usage "用法：status | status-fast | log [n] | clear-log | clean-crash | clean-backup | clean-history（含系统电池数据） | set-target <mV> | set-ufcs-off <0|1> | set-svooc-off <0|1> | set-pps-off <0|1> | set-chg-reset-config <max 0-10> <delay_s 0-300> | set-chg-reset | set-chg-auto-reset <0|1> | set-plc-ignore <0|1> | set-liquid-mitigation <0|1> | set-curr-convergence <0|1> | set-curr-inc-wait-cycles <0-10> | set-cable-override <0|1> | set-curve-vote <0|1> | set-curve-interp <0|1> | set-real-soc <0|1> | set-official-full-mode <0|1> | set-ovp-guard <0|1> | set-ovp-limit <4200-4604> | set-vooc-target <0|100-12500> | set-vooc-resend <0|1> | set-mmi-charging-enable <0|1> | set-led-suppress <0|1> | set-ufcs-ibus-over <0|1000-15000> | set-ufcs-ibat-over <0|1000-15000> | set-lcf-remove <0|1> | set-pps-step <0|1000-5000> | set-pps-limits-ma <0|5000-6500> | history [status | cycles [limit] | range <start_ms> <end_ms> [max_points] | set-enabled <0|1>] | set-ufcs-step <mA> | set-curr <fast_mA> <pps_mA> | set-fv <mV> | set-fv-limits-mv <0|4500-4600> | set-cv-enabled <0|1> | set-cv-ctrl <0|1> | set-cv-thr <50-300> | set-cv-max-ma <500-9500> | set-cv-trickle-ma <100-400> | set-cv-abs-mode <0|1> | set-cv-abs-off <entry> <cv> <tc> <tc_full> <soc> | set-thermal <field> <value> | set-thermal-table-rw <0|1> | set-profile-turbo <0|1> | set-profile-night <0|1> | profile-state | fv-raise-state | set-fv-raise <0|1> | set-tbat-pin <0|1> | set-reserve-soc-zero <0|1> | set-dec-cv-cc <0|1> | ffc-state | set-ffc-extend <0|1> | set-fake-vooc-check-off <0|1> | set-vooc-cap-raise <0|1> | vooc-cap-state | set-thermal-override <0|1> | restart-client | reset-config | restore | uninstall | run-bg <tag> <子命令...> | op-result <tag>"
exit 2
;;
esac
}

kb_dispatch "$@"
