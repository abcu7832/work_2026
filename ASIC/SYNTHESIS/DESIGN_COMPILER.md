# Design Compiler 스크립트 작성 가이드

- 대상: DC (dc_shell, Tcl) 로 RTL → gate 넷리스트 합성 스크립트를 새로 만들거나 고칠 때
- 기준: DC O-2018.06, 28nm (sec28lpp) std cell, 사내 SYN 템플릿 (`SYN/csi2_rx_top`)
- 표기: ✔ = 사내 템플릿에 있음, ➕ = 템플릿에 없음 (필요 시 추가)
- 사내 템플릿의 실제 구성과 결과 분석은 `SYNTHESIS.md` 참고

---

## 1. 전체 흐름

```
setup (lib / search path)
  → read (analyze / elaborate / link)
  → 설계 제약 (dont_use, DRC, uniquify)
  → timing 제약 (clock, I/O delay, exception)
  → compile (compile_ultra, 필요 시 2-pass)
  → 이름 정리 (change_names)
  → report
  → write (netlist / sdc / svf / ddc)
```

| 단계 | 핵심 질문 | 잘못되면 |
|---|---|---|
| setup | 어떤 lib / corner로 합성하나 | 잘못된 corner로 timing 판단 |
| read | RTL이 의도대로 해석됐나 (latch, 미연결, 파라미터) | 넷리스트가 RTL과 다름 |
| 제약 | 클럭 / I/O / 예외가 실제 동작과 맞나 | 과제약(면적·LVT 증가) 또는 미제약(실칩 실패) |
| compile | 어떤 옵션으로 얼마나 최적화하나 | 계층 소실, 분석 불가, QoR 저하 |
| report / write | 결과를 검증 가능한 형태로 남겼나 | 재현 / 등가성 검증 불가 |

---

## 2. 실행 환경

### 2.1 실행 방법
```bash
dc_shell -64bit -f tcl/start.tcl | tee output/syn.log     # ✔ batch
dc_shell -64bit -topographical_mode -f ...                # ➕ topographical (2.6절)
design_vision                                             # GUI (schematic / path 보기)
```
- 사내: DC 2018은 RHEL9에서 실행 불가 → podman `Crazy210` (centos7)에서 실행 ✔
- 스크립트는 환경변수로 경로를 받게 만들면 재사용이 쉬움 ✔ (`getenv TOP_DESIGN` 등)

### 2.2 setup 파일 (`.synopsys_dc.setup`)
DC가 시작할 때 `$SYNOPSYS/admin/setup` → `~/` → 현재 디렉터리 순서로 자동으로 읽음.
```tcl
set search_path   ". <std cell LIB 경로> <memory LIB 경로> <RTL include 경로> $search_path"
set target_library "std_rvt_ss.db std_rvt_c34_ss.db std_lvt_ss.db std_lvt_c34_ss.db"   ;# 매핑에 쓸 셀
set link_library   "* $target_library <memory>.db <IP>.db dw_foundation.sldb"        ;# 참조 해석용 (* = 메모리 내 설계)
set synthetic_library dw_foundation.sldb                                              ;# DesignWare (+, *, 비교기 등)
set_host_options -max_cores 2                                                         ;# 멀티코어 (라이선스 수 확인)
```
| 변수 | 의미 | 주의 |
|---|---|---|
| `target_library` | DC가 **새로 만들 셀**을 고르는 lib | 쓰지 않을 Vt는 빼거나 `dont_use` |
| `link_library` | 넷리스트의 **모든 참조**를 찾는 lib | 메모리 / IP / DesignWare 빠지면 `link` 에러 또는 black box |
| `synthetic_library` | 산술 연산 구현 (DesignWare) | 없으면 `*`, `+`가 느린 기본 구조로 |
| corner | timing 판단 기준 | setup은 ss / 저온(28nm temperature inversion), leakage는 ss / 고온으로 따로 확인 |

### 2.3 자주 쓰는 app 변수 ➕
```tcl
set_app_var hdlin_check_no_latch true              ;# latch 추론 시 경고
set_app_var hdlin_infer_multibit default_all       ;# multibit FF (면적·전력, 사내 정책 확인)
set_app_var compile_seqmap_propagate_constants true
set_app_var verilogout_no_tri true                 ;# ✔ tri 대신 wire
set_app_var collection_result_display_limit -1
set_app_var report_default_significant_digits 3
```

---

## 3. 설계 읽기

### 3.1 analyze / elaborate (권장) ✔
```tcl
define_design_lib WORK_LIB -path ./lib
analyze   -format sverilog -define {SYNTHESIS ASIC} $FILE_LIST -work WORK_LIB
elaborate $TOP -work WORK_LIB -parameter "DW=>32,DEPTH=>256"
current_design $TOP
link
```
- `read_verilog`는 간단하지만 파라미터 지정 / define 관리가 약함 → 큰 설계는 analyze / elaborate
- `-define`으로 `` `ifdef SYNTHESIS ``와 sim 전용 코드 분리
- elaborate 로그에서 반드시 볼 것: **Inferred memory devices** 표 (FF / latch 종류, 비트 수), `Warning: ... latch`, `... will be ignored`

### 3.2 읽은 직후 점검
```tcl
link                                     > rpt/link.rpt          ;# ✔ 미해결 참조
check_design                             > rpt/check_design.rpt  ;# ✔ 미연결 / 다중 구동 / 상수 출력
report_hierarchy -nosplit                                         ;# ➕ 계층 확인
```
- latch 검출 시 중단 ✔ (사내 `read_design.tcl`): `always @(*)`의 기본값 누락이 흔한 원인
```tcl
set latch [get_cells -hier * -filter "is_a_generic_seq==true && undefined(ff_edge_sense)"]
if {[sizeof_collection $latch] > 0} { puts "Fatal: latch"; exit 1 }
```

### 3.3 uniquify ✔
- 같은 모듈의 여러 인스턴스를 각자 최적화하려면 `uniquify -force` (2018은 compile 시 자동이지만 명시하면 안전)

---

## 4. 설계 제약 (DRC / 셀 선택)

### 4.1 DRC ✔
```tcl
set_max_fanout    128 [all_designs]
set_max_transition 1.0 [all_designs]      ;# lib 단위 (ns)
set_max_capacitance <값> [all_designs]     ;# ➕ lib 기본값보다 엄하게 할 때
set_max_area 0                             ;# 면적을 최소화 목표로
```
- DRC는 timing보다 우선순위가 높음 → 너무 엄하면 버퍼가 늘어 면적·전력 증가

### 4.2 dont_use / dont_touch ✔
```tcl
set_dont_use [get_lib_cells */DLY*]            ;# 지연 셀 (hold용은 P&R에서)
set_dont_use [get_lib_cells */TIE*]            ;# tie 셀 (P&R에서 삽입)
set_dont_use [get_lib_cells */*X0P*]           ;# 너무 약한 셀
set_dont_use [get_lib_cells <lib>/PREICG*]     ;# ICG 종류 / Vt 제한
set_dont_touch [get_cells <hard macro / 수동 셀>]  ;# ➕ 건드리면 안 되는 인스턴스
set_dont_touch_network [get_ports CLK]         ;# ➕ 클럭 넷 (보통은 ideal network로)
```
- 사내: ICG는 `lvt_c34` PREICG만 허용 → ICG 전부 LVT_C34

### 4.3 계층 / 경계 옵션 (compile 옵션과 함께 결정)
| 설정 | 효과 | 장단점 |
|---|---|---|
| `-no_autoungroup` ✔ | 작은 모듈 자동 해체 금지 | 모듈별 분석 가능 / QoR 약간 손해 |
| `-no_boundary_optimization` ✔ | 상수 전파·인버터 흡수 등 경계 최적화 금지 | 등가성 검증·ECO 쉬움 / 경계 넘는 로직 이동 불가 |
| `ungroup -flatten` ➕ | 지정 계층 해체 | QoR↑ / 분석·디버그 어려움 |
| `set_boundary_optimization <design> false` ➕ | 특정 모듈만 경계 보존 | |

---

## 5. Timing 제약 (SDC)

### 5.1 클럭 ✔
```tcl
create_clock -name PCLK -period 2.0202 [get_ports PCLK]
create_generated_clock -name PCLK_DIV2 -source [get_ports PCLK] -divide_by 2 [get_pins u_div/q_reg/Q]   ;# ➕ 분주 클럭
set_clock_uncertainty -setup 0.10 [all_clocks]      ;# ➕ jitter + skew 예측 (CTS 전)
set_clock_uncertainty -hold  0.05 [all_clocks]      ;# ➕
set_clock_transition 0.10 [all_clocks]              ;# ➕ ideal clock의 slew
set_clock_latency    0.50 [get_clocks PCLK]         ;# ➕ (보통 P&R 전엔 생략)
set_ideal_network [get_ports {PCLK RSTN}]           ;# ✔ 클럭 / 리셋은 CTS에서
```
- 사내: 실제 주기 × 0.6 (`Perd_Margin`)로 uncertainty 대신 마진을 확보 → 정책상 완화 불가 ✔
- 내부 분주 / mux 클럭은 반드시 `create_generated_clock`, 없으면 그 뒤 FF가 미제약

### 5.2 클럭 간 관계
```tcl
set_false_path -from [get_clocks A] -to [get_clocks B]               ;# ✔ 사내 방식
set_clock_groups -asynchronous -group {A} -group {B} -group {C}      ;# ➕ 같은 의미, 더 명확
set_clock_groups -logically_exclusive -group {CLK_X} -group {CLK_Y}  ;# ➕ mux로 하나만 쓰이는 클럭
```
- 비동기로 끊었다면 RTL에 CDC (2-FF sync, handshake, async FIFO)가 반드시 있어야 함
- multi-bit CDC 버스의 skew 제한이 필요하면 `set_max_delay -datapath_only` ➕

### 5.3 I/O ✔
```tcl
set_input_delay  [expr $PERIOD*0.6] -clock PCLK [get_ports {DATA_IN*}]
set_output_delay [expr $PERIOD*0.6] -clock PCLK [get_ports {DATA_OUT*}]
set_drive 0 [get_ports {CLK RSTN}]                                  ;# ✔ 이상적 구동
set_driving_cell -lib_cell BUF_X2M_A9TR [remove_from_collection [all_inputs] $clk_rst]   ;# ➕ 현실적 구동
set_load 0.05 [all_outputs]                                         ;# ✔
```
- input delay = 외부에서 이미 쓴 시간 → 남는 시간 = 주기 − input delay. 너무 크면 INREG path가 LVT를 먹음
- 블록 단위 합성이면 상위 통합 시 budget과 맞춰야 함

### 5.4 예외
```tcl
set_false_path -from [get_ports TEST_MODE]                          ;# ✔ 정적 신호
set_multicycle_path 2 -setup -from [get_cells a_reg*] -to [get_cells b_reg*]   ;# ➕ 2클럭에 한 번 갱신
set_multicycle_path 1 -hold  -from [get_cells a_reg*] -to [get_cells b_reg*]   ;# ➕ setup MCP와 짝
set_case_analysis 0 [get_ports SCAN_MODE]                           ;# ➕ 기능 모드 고정
set_disable_timing -from CLKA -to CLKB [get_cells .../SRAM_BUF]     ;# ✔ 매크로 내부 arc 끊기
```
- **multicycle은 setup / hold 짝으로**: setup N만 주면 hold가 N−1 사이클로 바뀌어 hold 위반이 대량 발생
- 예외는 RTL 동작으로 증명 가능한 것만. 잘못된 false path는 sim / STA 어디서도 안 잡힘

### 5.5 path group ✔
```tcl
group_path -name INREG  -from [all_inputs]
group_path -name REGOUT -to   [all_outputs]
group_path -name LINE_MEM -through [get_pins -of [get_cells -hier SRAM_BUF -filter "ref_name=~rf1*"]]
group_path -name CRIT -weight 5 -critical_range 0.2 -to [get_cells u_core/*]   ;# ➕ 가중치
```
- group별로 따로 최적화 / 리포트 → 한 group의 나쁜 path가 다른 group 최적화를 막지 않음

### 5.6 제약 점검
```tcl
check_timing -include {clock_crossing}    ;# ✔ 미제약 끝점, 클럭 없는 FF, loop
report_clock -nosplit -group               ;# ✔
report_timing_requirements                 ;# ✔ 예외 목록
report_port -verbose                       ;# ✔ I/O delay
```
- compile 전에 `check_timing` 경고 0 목표 (특히 `unconstrained endpoints`, `no clock`)

---

## 6. Compile

### 6.1 기본 ✔
```tcl
compile_ultra -scan -gate_clock -no_autoungroup -no_boundary_optimization -no_seq_output_inversion
```
| 옵션 | 의미 |
|---|---|
| `-scan` | FF를 scan FF로 매핑 (DFT 대비) |
| `-gate_clock` | clock gating 삽입 (`set_clock_gating_style` 필요) |
| `-no_seq_output_inversion` | FF 출력 반전 최적화 금지 (등가성 / 디버그 용이) |
| `-retime` ➕ | 레지스터를 조합 로직 사이로 이동 (파이프라인 균형). 등가성 검증 설정 필요 |
| `-timing_high_effort_script` / `-area_high_effort_script` ➕ | 목표별 추가 effort |
| `-spg` ➕ | topographical + 배치 정보 전달 (topo 모드) |
| `-inc` ✔ | 기존 넷리스트를 유지하며 추가 최적화 |

### 6.2 clock gating ✔
```tcl
set_clock_gating_style -sequential_cell latch -positive_edge_logic {integrated} \
    -max_fanout 128 -minimum_bitwidth 3 -control_point before -control_signal scan_enable
report_clock_gating -nosplit -ungated     ;# 게이팅 안 된 레지스터와 이유
```
- `-minimum_bitwidth`: 이보다 작은 enable 그룹은 게이팅 안 함 (ICG 비용 > 이득)
- RTL에서 `if (en) r <= d;` 형태여야 게이팅됨

### 6.3 Multi-Vt / 저전력 ✔
```tcl
set_leakage_optimization true
set_dynamic_optimization true
# 2-pass: 1st RVT only → 2nd LVT 허용
set_dont_use [get_lib_cells *lvt*/*]
compile_ultra ...
remove_attribute [get_lib_cells *lvt*/*] dont_use
set_attribute [get_libs <lvt lib>] default_threshold_voltage_group LVT -type string
set_multi_vth_constraint -lvth_groups {LVT LVT_C34} -lvth_percentage 5.0 -type hard -include_blackboxes
compile_ultra ... -inc
```
- 1st pass에서 timing met이면 2nd pass의 LVT는 timing이 아니라 면적 회수용일 수 있음 → `SYNTHESIS.md` 4절
- `read_saif` ➕: 실제 toggle rate로 dynamic power 최적화 (sim에서 SAIF 생성)

### 6.4 DFT ➕ (사내 템플릿은 scan 스타일 설정만)
```tcl
set_scan_configuration -style multiplexed_flip_flop -chain_count 4
set_dft_signal -view existing_dft -type ScanClock  -port CLK -timing {45 55}
set_dft_signal -view existing_dft -type Reset      -port RSTN -active_state 0
set_dft_signal -view spec        -type ScanEnable -port SE
create_test_protocol
dft_drc                      ;# scan 불가 FF / 클럭 / 리셋 문제
insert_dft
dft_drc -coverage_estimate
```

### 6.5 topographical 모드 ➕
- wire load 모델 대신 물리 lib (Milkyway / NDM, tech file, TLU+)로 배선 지연 추정 → P&R과 timing 상관성↑
```tcl
set_app_var mw_reference_library <ref lib>
create_mw_lib -technology <tf> -mw_reference_library ... <work_lib>
set_tlu_plus_files -max_tluplus <max> -tech2itf_map <map>
```
- 사내 템플릿은 wire load `top` 모드 (리포트의 `Wire Load Model Mode: top`) → 배선 지연은 P&R 후 확인

---

## 7. 결과 저장

### 7.1 이름 정리 ✔
```tcl
set_app_var verilogout_higher_designs_first true
change_names -rules verilog -hierarchy
```
- P&R / sim 툴이 읽지 못하는 이름 (`\`, `[` 등) 정리. **write 전에**

### 7.2 출력 ✔
```tcl
set_svf output/$TOP.svf                                  ;# ✔ read 전에 지정 (Formality guidance)
write -format verilog -hierarchy -output output/$TOP.v   ;# ✔ 넷리스트
write_sdc -nosplit output/$TOP.sdc                       ;# ✔ P&R / STA용 제약
write -format ddc -hierarchy -output output/$TOP.ddc     ;# ➕ DC 세션 복원 (분석 재사용)
```
- ddc를 남기면 재합성 없이 `read_ddc`로 리포트 / 탐색 가능 (현재 템플릿은 넷리스트 재링크 방식)
- 재현을 위해 **RTL / filelist도 백업** (사내 backup은 report / tcl만 보관)

---

## 8. 리포트

| 리포트 | 명령 | 보는 것 |
|---|---|---|
| QoR 요약 | `report_qor` ✔ | group별 최악 slack / TNS / 단수, 셀 수, 면적 |
| timing 상세 | `report_timing -nosplit -max_paths 1000` ✔ | path별 셀 단위 지연 |
| 위반 | `report_constraint -all_violators` ✔ | setup / hold / DRC 위반 |
| 면적 | `report_area -hierarchy` ✔ | 모듈별 조합 / FF / macro |
| Vt | `report_threshold_voltage_group` ✔ | Vt별 셀 수 / 면적 |
| clock gating | `report_clock_gating -ungated` ✔ | 게이팅 비율, 안 된 이유 |
| fanout | `report_net_fanout -high_fanout` ✔ | 큰 fanout 넷 |
| power | `report_power -hierarchy` ➕ | leakage / dynamic (corner 주의) |
| 자원 | `report_resources -hierarchy` ➕ | 덧셈기 / 곱셈기 구현, resource sharing |
| 셀 | `report_reference -hierarchy` ➕ | 셀 종류별 개수 |

timing 탐색 예 ➕
```tcl
report_timing -from [get_pins */r_x_reg*/CK] -max_paths 10
report_timing -to   [get_pins */r_y_reg*/D] -nworst 5
report_timing -through [get_cells -hier -filter "ref_name =~ *_A9TL*"]
report_timing -group LINE_MEM -max_paths 50 -input_pins -nets -transition_time
```

---

## 9. 템플릿 (최소 구성)

```tcl
#----- env
set TOP      [getenv TOP_DESIGN]
set RPT      [getenv RPT_DIR]
set OUT      [getenv OUT_DIR]
source tcl/util.tcl
set_svf $OUT/$TOP.svf

#----- read
define_design_lib WORK -path ./lib
analyze -format sverilog -define {SYNTHESIS ASIC} [read_filelist filelist.f] -work WORK
elaborate $TOP -work WORK
current_design $TOP
link                > $RPT/link.rpt
check_design        > $RPT/check_design.rpt

#----- design constraint
set_dont_use [get_lib_cells {*/DLY* */TIE* */*X0P*}]
set_max_fanout 128 [all_designs]
set_max_transition 1.0 [all_designs]
uniquify -force

#----- timing constraint
source tcl/const/constraints.tcl      ;# clock / io / exception
source tcl/const/group_path.tcl
check_timing -include {clock_crossing} > $RPT/check_timing.rpt

#----- compile
set_leakage_optimization true
set_clock_gating_style -sequential_cell latch -positive_edge_logic {integrated} -minimum_bitwidth 3
compile_ultra -scan -gate_clock -no_autoungroup -no_boundary_optimization

#----- write
change_names -rules verilog -hierarchy
report_qor                                  > $RPT/qor.rpt
report_timing -nosplit -max_paths 1000      > $RPT/timing.rpt
report_area -nosplit -hierarchy             > $RPT/area.rpt
report_threshold_voltage_group              > $RPT/vt.rpt
report_constraint -nosplit -all_violators   > $RPT/violators.rpt
write -format verilog -hierarchy -output $OUT/$TOP.v
write -format ddc     -hierarchy -output $OUT/$TOP.ddc
write_sdc -nosplit $OUT/$TOP.sdc
exit
```

---

## 10. 체크리스트

**read 후**
- [ ] `link` 미해결 참조 0, 메모리 / IP가 black box로 남지 않았나
- [ ] elaborate의 Inferred memory 표에 의도하지 않은 latch / FF 없음
- [ ] `check_design` 경고 검토 (미연결 입력, 상수 출력, 다중 구동)

**compile 전**
- [ ] 모든 클럭 정의 (분주 / mux 클럭은 generated clock)
- [ ] `check_timing` unconstrained endpoint 0
- [ ] 비동기 클럭 간 예외 ↔ RTL CDC 구조 일치
- [ ] multicycle은 setup / hold 짝
- [ ] I/O delay가 상위 budget과 일치

**compile 후**
- [ ] WNS / TNS, DRC 위반 0 (`report_constraint -all_violators`)
- [ ] 1st / 2nd pass QoR 비교 (LVT가 timing용인지)
- [ ] clock gating 비율, ungated 이유
- [ ] leakage는 고온 lib로 따로 확인
- [ ] svf / sdc / 넷리스트 (/ ddc) 저장, RTL·스크립트 백업
- [ ] Formality로 RTL ↔ 넷리스트 등가성 (svf 사용)

---

## 11. 자주 하는 실수

| 실수 | 증상 | 대처 |
|---|---|---|
| `always @(*)` 기본값 누락 | latch 추론 → 사내 스크립트 Fatal 종료 | 블록 처음에 기본값 대입 |
| 내부 생성 클럭 미정의 | 그 뒤 FF가 unconstrained, timing 통과처럼 보임 | `create_generated_clock`, `check_timing` |
| 잘못된 false path | 리포트는 깨끗, 실칩 실패 | 예외는 RTL 구조로 증명된 것만 |
| setup MCP만 지정 | hold 위반 대량 | hold MCP N−1 짝 |
| link lib에 메모리 누락 | black box, 면적 / timing 누락 | `link` 리포트 확인 |
| 과도한 input delay | INREG path에 LVT 집중 | 상위와 budget 합의 |
| 결과 비교 시 조건 변경 | 수정 효과와 편차 구분 불가 | RTL만 바꾸고 나머지 고정, 모듈 기준 비교 |
| corner 혼동 | −40°C 기준 leakage로 판단 | leakage는 125°C lib |
| 반복 합성 시 report 덮어쓰기 | 이전 결과 소실 | backup 또는 별도 디렉터리 |
