# SYNTHESIS — 저전력 최적화 (Clock Gating / Multi-Vt)

## 개념
- Clock gating → **dynamic** power 감소 / LVT 최소화 → **leakage** power 감소
- 셀을 빠르게 하는 두 방법

| | Sizing (X1→X3) | Vt swap (RVT→LVT) |
|---|---|---|
| 원리 | TR 폭↑ → 전류↑ | 문턱전압↓ → 같은 폭에서 전류↑ |
| 면적 | 증가 | **동일** (footprint 같음) |
| 속도 | 빨라짐 | 빨라짐 (~12%) |
| Leakage | 폭에 비례 증가 | **지수적 증가** |

- 동일 크기면 LVT = 빠름 + 누설 큼 (온도 무관). 온도가 높을수록 누설 격차 확대
- Leakage 순서: LVT > LVT_C34 > RVT > RVT_C34 (C34 = 긴 채널, 느리고 누설 적음)
- 28nm는 temperature inversion → setup은 −40°C, leakage는 125°C가 worst

### Lib 수치 (NAND2_X1B, area 0.468 동일)

| corner | RVT_C34 | RVT | LVT_C34 | LVT |
|---|---|---|---|---|
| delay ss −40°C (ns) | 0.126 | 0.122 | 0.114 | 0.111 |
| leak ss −40°C (pW) | 8.9 | 9.6 | 16.2 | 35.0 |
| leak ss 125°C (pW) | 3003 | 5966 | 17961 | 32531 |

## csi2_rx_top 합성 결과 (2026-12-24)

### Vt 리포트 읽는 법 (`report_syn_threshold_vt_group.rpt`)
- 위 표 = 셀 수, 아래 표 = 면적. `%`는 해당 열 내 비율. `Low vth groups` 행 = LVT+LVT_C34 합
- **Blackbox** = ICG 376 (LVT_C34) + 메모리 매크로 17 (`undefined`, rf1×16 line_mem / rf2×1 lane_cdc FIFO)
  - 메모리는 lib에 Vt group 속성 미지정 → undefined. 면적 63% 차지 → All 면적 %는 희석됨
- **RTL 최적화 대상 = Non-blackbox의 LVT(196) + LVT_C34(1109) = 1305**

| 항목 | 값 |
|---|---|
| Clock gating | 10558 / 11605 (**90.98%**), ICG 376 |
| LVT (All, 셀 수) | 1681 (**3.22%**) — `-lvth_percentage 5.0 -include_blackboxes` 이내 |
| LVT (Non-blackbox) | 1305 (2.52%) / 면적 2.00% |

### 발견
1. **ICG 376개 전부 LVT** — `dont_use.tcl`에서 RVT PREICG는 dont_use, `lvt_c34` PREICG만 허용
2. **1st pass(RVT only)에서 이미 setup met** → 2nd pass LVT 1305개는 timing 필수 아님
   - 2nd pass: 조합 면적 −1.9%, path 길이 증가 (BCLK 1.80→1.85, LINE_MEM 1.74→1.85)
   - 원인: 합성 corner가 **−40°C** → 툴 눈에 LVT 누설 차이 1.8배·절대값 미미 → 큰 RVT를 작은 LVT로 교체
3. **고온 기준 LVT는 셀 수 3.2%지만 leakage 16%** (추정, 메모리 제외)

| corner | 전체 | LVT 계열 | LVT→RVT_C34 시 |
|---|---|---|---|
| ss −40°C | 1.36 uW | 0.08 (5.6%) | −2.4% |
| ss 125°C | 464 uW | 73 (15.8%) | **−13.5%** |

4. **RVT(non-C34)가 최대 누설원** — ss 125°C에서 234 uW (50%), RVT_C34의 ~2배/셀
5. Hold violation 1610개(LINE_MEM, CDC_MEM)는 P&R 항목, LVT와 무관

### 일반 LVT 분포 (slack≈0 path가 많은 곳)

| 모듈 | LVT | 관련 critical path |
|---|---|---|
| pix_stream | 365 | LINE_MEM: data_unpack → pix_stream (870 path), PCLK 30단 |
| csi2_rx_reg | 259 | INREG: `PADDR` → `r_prdata` 11단, 0.63/1.8ns → input delay 큼 |
| crc16 | 130 | |
| monitor | 96 | pkt_dec → `r_cap_sp` (`SDFFSQ_X3M_A9TL` 55개) |
| pkt_ctrl / lane_scramble / lane_align | 60~89 | BCLK lane_align 23단 |

## 분석 → 최적화 시퀀스

1. **Vt 리포트**로 LVT 규모 확인 → Non-blackbox LVT가 RTL 대상
2. **1st/2nd pass QoR 비교** → RVT only로 timing met이면 LVT는 면적 회수용 (스크립트로 제거 가능)
3. **스크립트로 LVT 제한** 후 재합성 → RVT로 깨지는 path만 RTL 대상으로 남김
4. **timing report에서 path 추출** (`report_syn_timing.rpt`, 상위 1000 path → LVT 70% 커버)
   - 셀 이름 `A9TL` = LVT. 조합 셀 `U1234`는 RTL과 매칭 불가 → **Start/Endpoint 레지스터 + 모듈 경로 + 모듈 포트 + 셀 종류(ADDF=덧셈, MX/AOI=mux 등)** 로 RTL 위치 추적
   - slack이 대부분 0.00 → **logic 단수 순**으로 정렬해 우선순위 결정
   - 전체 LVT 필요 시 재합성 없이 PT/DC에서 넷리스트+SDC 로드 후 `report_timing -through [get_cells -hier -filter "ref_name =~ *_A9TL*"]`
5. **RTL에서 해당 로직 확인** → 준정적 값의 매 클럭 연산, 디코딩→산술→mux 직렬 구조 등 찾기
6. 수정 후 재합성 → LVT/leakage(125°C lib) 재확인

### Path 우선순위 (logic 단수 순, 상위)

| 단수 | LVT | Start → End |
|---|---|---|
| 45 | 27 | LANE_CDC/`r_rd` → CRC16/`r_crc` |
| 41 | 19 | PIX_STREAM/`r_pix_dt` → line_mem SRAM |
| 39 | 20 | LANE_CDC/`r_rd` → PKT_DEC/`r_rem` |
| 38 | 9 | PIX_STREAM/`r_pxn` → line_mem SRAM CEN |
| 38 | 17 | PKT_DEC/`r_ph_dt` → PKT_CTRL/`r_step` |
| 35 | 11 | PKT_DEC/`r_ph_dt` → MONITOR/`r_cap_sp` |

- 패턴: ① 입력 포트 시작(INREG: `PADDR`, `RXVALIDHS`) → SDC input delay 먼저 확인 ② data type(`r_ph_dt`, `r_pix_dt`) 디코딩 fanout → one-hot 사전 디코딩 후보 ③ CRC16 64b 병렬 구조

### 사례: `r_pxn` → SRAM CEN (38단)
- `r_pxn`은 EOP 때만 갱신되는 CSR 버퍼지만, 뒤의 `f_last_pixel()`이 `always @(*)`에서 **`% 3`** 을 매 클럭 계산
- 경로: `r_pxn` → `% 3` (~1.27ns) → `w_rd_ptr == w_last_pixel` 비교 → `w_rd_en` → SRAM CEN (1.75ns)
- 개선안: `r_last_pixel`을 `r_pxn`과 같은 EOP 시점에 레지스터로 미리 계산 (ppw는 `r_ev_dt` 기준) → read path에서 mod 연산 제거, 사이클 동작 동일
### 사례: `r_pix_dt` → SRAM A (41단, LVT 19)
- EOP 때만 갱신되는 DT 버퍼지만 `case (r_pix_dt)` (320줄)가 `always @(*)` → `w_pixel_bit_width`, `w_pixel_num_per_word`가 매 클럭 path 앞단
- 경로: case 디코딩 → `ppw - 1` 비교 → `w_rd_ptr == 0` → `r_rd_addr + 1` → SRAM A
- 732줄 `r_rd_ptr * w_pixel_bit_width` **곱셈** → `r_pix_data_o` path (LVT 41)
- 개선안: ① `r_pix_bw`, `r_ppw_m1`, `r_last_pixel`을 EOP 시점에 `r_ev_dt`로 미리 계산 ② `r_bit_pos += r_pix_bw` 누적 방식으로 곱셈 제거

### 사례: `r_vcnt` → `r_vcnt` (35단)
- 라인당 1회 갱신되는 free-run 카운터
- 경로: `r_vcnt < vtotal` 16b 비교 (~1.41) → ADDF ripple (~1.86) → D / `r_eop_vc` → `w_algn` 선택 → ADDF ripple
- 원인: ① `vbp - 1`과 `r_vcnt + 1`이 배타 분기 → DC **resource sharing**으로 덧셈기 1개 공유 → 선택 후 덧셈 직렬화 (추정) ② 드물게 바뀌는 값과 매 클럭 비교
- 개선안: ① `w_vcnt_inc`, `w_vbp_m1`을 분기 밖에서 계산 후 mux만 (sharing 리포트로 확인) ② `r_vend` 플래그를 카운터 갱신 시점에 미리 계산 (`r_hcnt`는 매 클럭 변하므로 종료 카운트 방식)

### 정리

| 신호 | 성격 | 원인 |
|---|---|---|
| `r_pxn` | CSR 버퍼 (EOP 갱신) | 매 클럭 `% 3` |
| `r_pix_dt` | DT 버퍼 (EOP 갱신) | 매 클럭 디코딩 + 곱셈 |
| `r_vcnt` | 라인 카운터 | 매 클럭 비교 + 덧셈기 공유 직렬화 |

- 교훈: **값이 가끔 바뀌어도 조합 회로는 매 클럭 path** — 드물게 바뀌는 값의 산술/비교는 갱신 시점에 미리 레지스터로, 배타 분기의 산술은 분기 밖에서

## 할 일
- [ ] 목표 지표 확인: LVT 비율(셀/면적, ICG 포함?) vs leakage 절대값
- [ ] ICG LVT 사용이 팀 정책인지 확인 (RVT 허용 시 −376)
- [ ] 스크립트 변경 허용 여부 / P&R 담당과 margin 협의
- [ ] 2nd pass `-lvth_percentage` 하향 또는 `COMP_2ND=0` 비교, `report_power`는 125°C lib로
- [ ] RVT → RVT_C34 전환 여지 검토 (누설 영향 가장 큼)
- [ ] 남는 path: pix_stream / csi2_rx_reg INREG SDC / monitor `r_cap_sp` fanout 순
