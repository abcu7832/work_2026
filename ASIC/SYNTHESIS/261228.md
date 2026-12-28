# SYNTHESIS — 저전력 최적화 (Clock Gating / Multi-Vt)

## 1. 개념
- Clock gating → **dynamic** power 감소 / LVT 최소화 → **leakage** power 감소
- 셀을 빠르게 하는 두 방법

| | Sizing (X1→X3) | Vt swap (RVT→LVT) |
|---|---|---|
| 원리 | TR 폭↑ → 전류↑ | 문턱전압↓ → 같은 폭에서 전류↑ |
| 면적 | 증가 | **동일** (footprint 같음) |
| 속도 | 빨라짐 | 빨라짐 (~12%) |
| Leakage | 폭에 비례 증가 | **지수적 증가** |

- Leakage 순서: LVT > LVT_C34 > RVT > RVT_C34 (C34 = 긴 채널, 느리고 누설 적음). 고온일수록 격차 확대
- 28nm는 temperature inversion → setup은 −40°C, leakage는 125°C가 worst
- 셀 분류: **조합** = NAND / MUX / XOR / ADDF 등 논리 셀, **FF** = 값을 저장하는 레지스터 셀

| NAND2_X1B (area 0.468 동일) | RVT_C34 | RVT | LVT_C34 | LVT |
|---|---|---|---|---|
| delay ss −40°C (ns) | 0.126 | 0.122 | 0.114 | 0.111 |
| leak ss −40°C (pW) | 8.9 | 9.6 | 16.2 | 35.0 |
| leak ss 125°C (pW) | 3003 | 5966 | 17961 | 32531 |

## 2. 합성 환경 (csi2_rx_top)

| 클럭 | 실제 | SDC period (사내 정책 60%, 변경 불가) |
|---|---|---|
| APB_PCLK | 333 MHz | 1.8018 ns |
| PCLK | 297 MHz | 2.0202 ns |
| BCLK | 312.5 MHz | 1.92 ns |

- input delay도 60% 기준 (PADDR 1.081 ns → 남는 시간 0.72 ns) → **RTL 구조로 해결**
- 2-pass: 1st RVT only → 2nd LVT 허용 `-inc` (`-lvth_percentage 5.0 -type hard -include_blackboxes`). **LVT 비교는 반드시 2-pass**
- 실행: DC 2018은 RHEL9에서 실행 불가(glibc) → podman `Crazy210`(centos7) 안에서
  - `podman exec -w <SYN/csi2_rx_top> Crazy210 bash -lc "make COMP_2ND=1"`
  - `make`는 clean → compile → backup (report / tcl만 tar.gz, **RTL은 보관 안 함**)
- 실험용 비교: 별도 디렉터리에서 filelist만 바꿔 `dc_shell -f tcl/start.tcl` (약 20분). 컨테이너에는 `/home/ycseo`만 마운트
- leakage: 넷리스트를 ss 125°C lib로 다시 링크 → `report_power -hierarchy` / `-cell`

## 3. 분석 / 비교 방법
1. **Vt 리포트** (`report_syn_threshold_vt_group.rpt`): 위 표 = 셀 수, 아래 표 = 면적. `Low vth groups` = LVT + LVT_C34
   - **All = Non-blackbox + Blackbox(ICG 376, 항상 LVT_C34)**. 예: 2차 All 1426 = 1050 + 376
   - **RTL 대상 = Non-blackbox**. 합성 제약 5%는 All 기준 (현재 약 2.8% → 한도에 안 걸림)
2. **1st / 2nd pass QoR 비교**: RVT only로 met이면 LVT는 timing 필수가 아님
3. **timing report path 추출** (`report_syn_timing.rpt`, 상위 1000 path)
   - `A9TL` = 저전압. 조합 셀은 RTL과 매칭 불가 → Start / Endpoint + 모듈 포트 + 셀 종류(ADDF=덧셈, MX/AOI=mux)로 추적
   - 최악 path를 **구간별 시간**으로 나누면 우선순위가 보임
4. **RTL 확인**: 준정적 값의 매 클럭 연산, 디코딩 → 산술 → mux 직렬 구조
5. **효과는 수정한 모듈 기준으로 비교** (넷리스트에서 모듈별 `A9TL` 셀 수, 모듈별 leakage)
   - DC는 결정론적: **같은 입력 = 같은 결과** (12/24, 12/28 baseline 셀 하나까지 동일)
   - 대신 입력이 조금만 바뀌어도 (동작이 같은 RTL 정리 포함) 설계 전체 최적화 경로가 바뀜 → **수정 안 한 모듈이 ±수십 개 / 수 uW 흔들림**
   - 예: csi2_rx_reg 259 / 197 / 246, 2차에서 monitor leakage +10 uW (둘 다 RTL 그대로)
   - 비교 시 스크립트 / filelist / lib / 코어 수 고정, RTL만 변경

## 4. Baseline 결과 (2026-12-24, 12-28 재합성 동일)

| 항목 | 값 |
|---|---|
| Clock gating | 10558 / 11605 (**90.98%**), ICG 376 |
| 저전압 셀 (All) | 1681 (3.22%) |
| **저전압 셀 (Non-blackbox)** | **196 + 1109 = 1305** (2.52%) |

- **ICG 376개 전부 LVT_C34**: `dont_use.tcl`에서 `lvt_c34` PREICG만 허용
- **1st pass(RVT only)에서 이미 setup met** → 2nd pass LVT는 −40°C corner에서 누설 차이가 작게 보여 큰 RVT를 작은 LVT로 교체한 것
- 고온 기준 LVT는 셀 수 3.2%지만 **leakage 16%** (ss 125°C, 추정). RVT(non-C34)가 최대 누설원 (50%)
- Hold violation 1610개(LINE_MEM, CDC_MEM)는 P&R 항목

| 모듈 | 저전압 | 관련 path | 단수 / LVT |
|---|---|---|---|
| pix_stream | 365 | DT 디코딩, `% 3`, 곱셈 | `r_pix_dt` → SRAM 41 / 19, `r_pxn` → SRAM CEN 38 / 9 |
| csi2_rx_reg | 259 | INREG `PADDR` → `r_prdata` 11단 (input delay) | |
| crc16 | 130 | LANE_CDC `r_rd` → `r_crc` 64b 병렬 | 45 / 27 |
| monitor | 96 | pkt_dec → `r_cap_sp` (`SDFFSQ_X3M_A9TL` 55개) | 35 / 11 |
| pkt_ctrl / pkt_dec / lane_* | 60~89 | `r_ph_dt` 디코딩, lane_align 23단 | 38 / 17, 39 / 20 |

## 5. pix_stream 최적화

### 원인: 라인 동안 바뀌지 않는 값을 매 클럭 연산
| 그룹 | 경로 | baseline | 대응 |
|---|---|---|---|
| A | `r_pix_dt`, `r_pxn` → 디코딩 → `% 3` → `rd_ptr` 비교 → `rd_addr` → **SRAM A / CEN** (read 주소/제어) | 96 path, LVT 40% | 1차 ✔ |
| C | `PIX_DT` → 디코딩 → `w_bw * cnt` → 192b shift → **SRAM D / `r_acc`** (write 데이터) | 950 path, LVT 15% | 2차 ✔, 4차 |
| B | `r_pix_dt` → bw 디코딩 (fanout) → `r_rd_ptr * bw` → 192b shift → `r_pix_data_o` (read 데이터) | 86 path, LVT 11% | 3차 |

### 결과 요약 (공식 합성, 2-pass, WNS / TNS 모두 0)

| 항목 | baseline | 1차 | 2차 | 3차 |
|---|---|---|---|---|
| **pix_stream 저전압 셀** (조합 / FF) | 365 (337 / 28) | 223 (189 / 34) | 174 (143 / 31) | **112 (98 / 14)** |
| **pix_stream leakage 125°C** | 99.4 uW | 94.9 uW | 95.5 uW | 95.1 uW |
| └ 저전압 / RVT | 12.4 / 87.0 | 8.2 / 86.7 | 6.9 / 88.6 | 4.2 / 90.9 |
| pix_stream 조합 / FF 면적 | 10130 / 3452 | 9152 / 3546 | 9186 / 3568 | 9676 / 3723 |
| A: → SRAM A / CEN | 96 (LVT 40%) | **0** | 0 | 0 |
| C: → SRAM D | 870 (LVT 15%) | 848 (LVT 32%) | **250 (LVT 0%)** | 8 (LVT 0%) |
| C: → `r_acc` | 80 (LVT 12%) | 87 (LVT 31%) | **0** | 0 |
| B: → `r_pix_data_o` | 86 (LVT 11%) | 73 (LVT 10%) | 95 (LVT 12%) | **0** |
| slack 0 path (LINE_MEM / PCLK) | 257 / 96 | 7 / 131 | 5 / 69 | 14 / 29 |
| PCLK 최악 path | pix_stream | pix_stream | `pkt_dec r_ph_dt` → `pkt_ctrl r_step` | 같음 (pix_stream 밖) |
| 칩 저전압 셀 (Non-blackbox / All) | 1305 / 1681 | 1025 / 1401 | 1050 / 1426 | 1066 / 1442 |
| 칩 leakage 125°C | 435.8 uW | 402.0 uW | 414.7 uW | 421.4 uW |
| regression (203 케이스) | 123/123 (구 케이스) | PASS | PASS | PASS |

- pix_stream 누적: 저전압 셀 **−69%**, leakage −4.3%, 면적 −0.9% (1차 −7.4% 후 3차 +4.8%)
- 2·3차는 LVT / timing 여유에 효과, leakage는 동일 (저전압 감소분을 추가 로직 / RVT 증가가 상쇄)
- 칩 수치 증가는 **RTL을 안 바꾼 모듈** (2차 monitor +10.2 uW, 3차 csi2_rx_reg +54개 / pkt_ctrl +31개 등) → **보고는 pix_stream 기준**

### RTL 수정 내역 (`csi2_rx_pix_stream.v`)

| 차수 | 추가 레지스터 | 삭제 / 대체 | 바뀐 식 | 기법 |
|---|---|---|---|---|
| 1차 | `r_ev_npw`, `r_pix_npw[VC]`, `r_last_px[VC]` | read 쪽 npw 디코딩, `w_last_pixel` | `w_rd_ptr`: `r_rd_ptr < r_pix_npw − 1`<br>끝 판정: `w_rd_ptr == r_last_px` | 사전 계산 (EOP 때) |
| 2차 | `r_sh` (10b) | `w_sh = w_bw * w_base_cnt` | `w_sh = r_pend ? 0 : r_sh`<br>`r_sh <= w_full ? (w_sh + w_bwn − w_wb) : (w_sh + w_bwn)` | 증분 계산 (곱셈 제거) |
| 3차 | `r_ev_bw`, `r_pix_bw[VC]`, `r_bit_pos[VC]` (8b) | `w_pixel_bit_width`, `f_pixel_bit_width`, `w_bit_pos = r_rd_ptr * bw` | `w_bit_pos = w_rd_ptr * r_pix_bw` → `r_bit_pos`<br>`w_shift = w_rd_data_s >> r_bit_pos`, mask에 `r_pix_bw` | 사전 계산 (bw) + retiming (곱셈을 1클럭 앞으로) |

- 공통: latency / 사이클 동작 변화 없음, 리셋값 0, `f_last_pixel`은 사용 위치 앞으로 이동
- 체커: `w_sh == w_bw * w_base_cnt` (2차), `r_bit_pos == r_rd_ptr * r_pix_bw` (3차) → regression Error 0
  - 두 체커 모두 현재 `translate_off` 밖 → 감싸기 권장

### 수정 1차: SRAM read 주소/제어 path
- **BEFORE**: EOP 때만 바뀌는 `r_pix_dt`, `r_pxn`으로 디코딩 + `% 3`을 매 클럭 → 비교 → 주소 → SRAM A / CEN (최대 41단)
- **AFTER**: EOP 시점에 미리 계산해 레지스터 저장
  - `r_ev_npw <= w_npw` (PIX_EOP, write 쪽 디코딩 재사용) → `r_pix_npw[li] <= r_ev_npw` (`w_eop_vc[li]`)
  - `r_last_px[li] <= f_last_pixel(img_width[r_ev_vc], r_ev_npw)`
- 효과: 저전압 조합 셀 337 → 189, leakage −4.5%, 추가 FF 29개 (0.58 uW)
- 기여 분리 (스크래치): `% 3`만 → 365 → 295, npw까지 → 203 → 둘 다 의미 있음

### 수정 2차: write 데이터 path (곱셈 → 누적)
- 최악 path (1차 후): `PIX_DT` → SRAM D, 1.84 / 1.85 ns

| 구간 | 시간 | RTL |
|---|---|---|
| ① DT 디코딩 | 0.31 ns | `case (PIX_DT)` → `w_bw / w_npw / w_wb` (4차 대상) |
| ② 곱셈 | 0.33 ns | `w_sh = w_bw * w_base_cnt` → **2차에서 제거** |
| ③ 192b shift | 0.75 ns | `w_sft = w_pk << w_sh` (`w_sh` 비트 fanout) |
| ④ mask / mux | 0.29 ns | `w_word`, `w_wr_data` |

- **BEFORE**: 디코딩 → 곱셈 → 192b shift → SRAM D / `r_acc`
- **AFTER**: shift 양을 `r_sh` (= `bw × r_cnt`)에 누적 → `r_sh` → 192b shift
  - `w_sh = r_pend ? 0 : r_sh` (기존 `w_base_cnt`와 같은 규칙), `w_line_end` 때 `r_sh <= 0`
  - `w_bwn` = `bw × n` (n ≤ 8 = IN_PX): `w_n` 비트별 shift 4항 덧셈 (곱셈기 없음)
  - `w_sh_add = w_sh + w_bwn`, `w_sh_sub = w_sh_add − w_wb` 병렬 계산 후 `w_full`로 선택 (`w_wb = npw × bw`는 모든 DT에서 성립)
- 효과: C path LVT 32% → 0%, `r_acc` path 사라짐, 저전압 셀 −49
- 새 path: `PIX_DT` → `r_sh` (1.87 ns, slack +0.05): 디코딩 0.39 → 부분곱 0.35 → 덧셈 압축 / ripple 0.85 → 뺄셈 / 선택 0.15

### 수정 3차: read 데이터 path (bw 저장 + 곱셈 retiming)
- **BEFORE**: `r_pix_dt` → bw 디코딩 (fanout) → `r_rd_ptr * bw` → 192b shift → mask → `r_pix_data_o` (한 클럭)
- **AFTER**:
  - ① `r_ev_bw <= w_bw` (PIX_EOP) → `r_pix_bw[li] <= r_ev_bw` (`w_eop_vc[li]`), mask도 `r_pix_bw`
  - ② `w_bit_pos = w_rd_ptr * r_pix_bw` (다음 값으로 1클럭 먼저) → `r_bit_pos <= w_bit_pos` (`w_rd_on`, `r_rd_ptr`와 같은 조건)
  - ③ `w_shift = w_rd_data_s >> r_bit_pos` → `r_bit_pos(t) = r_rd_ptr(t) × bw`라 출력 타이밍 동일
- 주의: 처음엔 `r_rd_ptr * bw`를 저장해 1클럭 늦은 위치를 쓰는 버그 → `w_rd_ptr`로 수정 (체커로 확인)
- 효과: B path 사라짐, 저전압 셀 −62, PCLK 최악이 pix_stream 밖으로
- 비용: 면적 조합 +490 / FF +154 (FF 48개 추가). 곱셈기는 남음 → 면적이 문제면 누적 방식(ptr 증가 시 `+ r_pix_bw`, wrap / rd_set 때 0)으로 교체 검토

### 수정 4차 (계획): CSR → CDC → PCLK에서 파생값 계산 (C의 ① 디코딩 제거)
- 전제: `PIX_DT` = `FORCE_DT ? FORCE_DT : IMG_DT` (pkt_ctrl, VC별 CSR). IMG_WIDTH / DT는 프레임 사이에서만 변경
- ⓐ 전제 체커 (proto_top `translate_off`) → ⓑ csi2_rx_reg에 `csi2_rx_cdc_bus #(.DW(112), .ACC(0))` → top / proto_top → pix_stream → ⓒ pix_stream에서 `r_cfg_*` 2단 계산
- 비용: FF 약 300개, 모듈 4개 수정 → 목표 지표 결정 후 진행 여부 판단

## 6. 기타 사례: `r_vcnt` → `r_vcnt` (35단)
- `r_vcnt < vtotal` 16b 비교 → ADDF ripple → `w_algn` 선택 → ADDF ripple
- 원인: `vbp - 1`과 `r_vcnt + 1`이 배타 분기 → DC resource sharing으로 덧셈기 직렬화 (추정)
- 개선안: 두 덧셈을 분기 밖에서 계산 후 mux만, `r_vend` 플래그를 카운터 갱신 시점에 미리 계산

## 7. 교훈
- **값이 가끔 바뀌어도 조합 회로는 매 클럭 path** → 고정값은 갱신 시점에 미리 계산 (1차)
- **매 클럭 바뀌는 값의 곱셈**은 이전 값에 더하는 증분 계산으로 (2차). 조건 분기는 두 후보를 병렬 계산 후 mux로
- **다음 값을 미리 알 수 있으면** 한 클럭 먼저 계산해 저장 (3차 retiming). 현재 값(`r_`)으로 저장하면 1클럭 밀림 → 체커로 확인
- 디코딩 결과의 fanout이 크면 (bw → 192b shift) 레지스터 출력으로 끊기
- 배타 분기의 산술은 분기 밖에서 (resource sharing 직렬화 방지)
- 효과는 수정 모듈 기준. 칩 전체 수치와 FF Vt 구성은 합성 편차가 섞임
- LVT 감소 ≠ leakage 감소: 로직 추가 / 셀 선택에 따라 RVT 쪽이 늘 수 있음 → 125°C lib로 확인

## 할 일
- [x] 1차 (A) 원본 반영 + regression 203/203 + 공식 합성 비교
- [x] 2차 원본 반영 (`r_sh`) + 체커 + 공식 합성 비교
- [x] 2차 regression 203/203 (seed 26354, 체커 Error 0)
- [ ] **목표 지표 결정: LVT 비율 vs leakage / 면적** → 4차, 다음 모듈 진행 여부
  - LVT 비율이면 → 다음 대상 `pkt_dec r_ph_dt` → `pkt_ctrl r_step` (PCLK 최악, DT 디코딩 패턴)
  - leakage면 → RVT → RVT_C34 전환 검토 (pix_stream leakage의 70%가 RVT 조합)
- [x] 3차: bw 저장 + 곱셈 retiming (`r_pix_bw`, `r_bit_pos`) + regression 203/203 + 공식 합성 비교
- [ ] 체커 2개 `translate_off`로 감싸기
- [ ] (면적이 목표면) 3차를 누적 방식으로 바꿔 면적 재확인
- [ ] 4차: CSR → CDC → PCLK 파생값
- [ ] ICG LVT 사용이 팀 정책인지 확인 (RVT 허용 시 −376)
- [ ] 스크립트 변경 허용 여부 / P&R 담당과 margin 협의 (`-lvth_percentage` 하향 등)
- [ ] 남는 path: csi2_rx_reg INREG SDC / crc16 / monitor `r_cap_sp` fanout / pkt_ctrl `r_ph_dt`
