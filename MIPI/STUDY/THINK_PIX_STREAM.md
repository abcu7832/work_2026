################################################################################
# PIX_STREAM 설계 정리 (2026.11.10, v4: 기존 mipi_rx_ctl 방식 + spmem 216x192)
################################################################################

## 변경 이력
- v1 8px/clk → v2 공유 버퍼 + 4px/clk → v3 1px/clk + VC 별 24b slot 버퍼 → **v4 (현재) 기존 mipi_rx_ctl 방식**
- v3 → v4 계기
  - VC0 = 주 채널, VC1~3 = 보조 → 모든 VC 에 RAW24 4K 용량 (384 Kb) 은 낭비
  - 기존 mipi_rx_ctl: 비트 패킹 + 채널당 216x192 + 큰 DT 는 다른 채널 메모리 빌림 (merge)
  - 216 = 4K RAW10 한 라인이 딱 들어가는 깊이 (4096 / 19 px = 215.6)
- 기존과 다른 점
  | 항목        | 기존 mipi_rx_ctl                     | v4                                        |
  | ----------- | ------------------------------------ | ----------------------------------------- |
  | 메모리      | mipi_216x192 = dpmem_216x64 x3 (2-port, 2 clock) | **spmem 216x192 (single-port, 1 clock)** |
  | 입력        | Inno IP 48b, beat 당 3px (RAW20/24 2px) | unpack 출력, 그룹 당 최대 4px          |
  | 패킹        | DT 별 case (RAW10 은 3 워드 주기)     | K = floor(192 / bpp), 그룹이 워드 경계 넘으면 carry |
  | bit 자르기  | RAW12→10b, YUV10→8b 기본             | 안 자름 (PIX_W 24b)                       |
  | 출력        | 채널별 16b, MPCK_CHn                 | VC 별 24b, 1px/clk (클럭 TODO)            |

## 0. 확정 사항
| 항목        | 결정                                                                 |
| ----------- | -------------------------------------------------------------------- |
| 클럭        | pix_stream 입출력 같은 클럭 (CDC 는 proto_top 앞단)                     |
| 출력        | VC 0~3 출력 포트 각각, 1px/clk, 24b, 라인 안 DE 연속 필수                |
| VC 용도     | ISP 1 개 → 주 채널 VC0, VC1~3 보조                                      |
| WDR         | **DOL3 지원** → VC0~2 를 동시에 full 폭으로 받아야 함 (merge 못 씀)       |
| Clear HDR   | 노출 (게인) 별 VC 라인을 **같은 clock 에 동시 출력** (동기 출력 모드, 6-5) |
| 메모리      | **VC 당 spmem 216x192 1 개 (총 4 개)**. 신규 생성 필요                   |
| 저장        | **비트 패킹 (확정)**. 워드 당 K = floor(192 / bpp) px                    |
| merge       | 큰 DT / 4K 는 VC0 가 VC1 (, VC2) 메모리를 빌림 (CSR SRAM_MERGE). 빌려준 VC 는 ch_en = 0 으로 끔 |
| 주소        | 라인마다 0 부터 (기존과 같음, 원형 버퍼 아님)                            |
| 포트        | single-port 시분할: write 우선, read 는 빈 clock                         |
| read 시작   | 라인 워드가 THR_WORDS 개 쌓이면                                         |
| 오류        | pix_stream 은 오류 처리 안 함 (pkt_ctrl 담당). 구조 안전장치만 (8 장)     |

### 왜 VC 별 버퍼인가 (1px/clk)
```
입력 :  [VC0 L0 ███]  [VC1 L0 ███]  [VC0 L1 ███]  [VC1 L1 ███]     (빠름, 최대 4px/clk)
DE0  :   [════════ VC0 L0 ════════][═══════ VC0 L1 ════════]      (느림, 1px/clk)
DE1  :                 [════════ VC1 L0 ════════][═══════ VC1 L1 ═══
```
- 출력이 입력보다 느려 VC 출력들이 시간상 겹침 → 라인을 VC 별로 따로 들고 있어야 함

## 1. 블록 구조
```
data_unpack
   │  IN_DATA(4px x 24b), IN_PXN, IN_VALID, IN_SOP, IN_EOP, IN_VC, IN_WC_PX
   │  EV_FS[3:0], EV_FE[3:0]
   ▼
┌───────────────────────────── csi2_rx_pix_stream ─────────────────────────────┐
│ [공유]  ① pack      : 4px 그룹 → bpp 로 압축 → 192b 워드 (K px, carry)         │
│         ② wr_ctrl   : 라인 VC 의 waddr (SOP 에서 0), merge 시 메모리 넘김       │
│         ③ ev_demux  : SOP / EOP / FS / FE → 해당 VC                             │
│         ④ mem_map   : SRAM_MERGE → ch_en, 메모리 포트 mux, VC0 read 데이터 mux  │
│                                                                              │
│ [VC 별 x4]  ⑤ ev_q      : {LINE / FS / FE / FE_FS} (depth 4)                    │
│             ⑥ rd_ctrl   : 시작 조건, raddr, prefetch, 워드 → 1px 꺼내기         │
│             ⑦ line_fsm  : HSYNC / HBP / DE / HFP                               │
│             ⑧ frame_fsm : VSYNC / VBP / VFP                                    │
│                                                                              │
│ [메모리]    mem0 ~ mem3 : spmem 216x192 (+ 포트 시분할)                          │
└──────────────────────────────────────┬───────────────────────────────────────┘
                                       ▼
                    PIX_VSYNCn / PIX_HSYNCn / PIX_DEn / PIX_DATAn(24b)
```
- 공유: 입력은 한 번에 패킷 1 개 (VC 1 개) → pack / write 경로 하나
- VC 별: 출력이 동시에 진행 → 읽기 / 타이밍
- pack 공유 가능 이유: long packet 안에서 VC 안 바뀜 + EOP 에서 flush

## 2. 메모리

### 2-1. 구성
- VC 당 spmem 216x192 1 개, 총 4 개 (216 x 192 = 41,472 b, 합계 약 166 Kb)
- mem_gen 에 216 깊이 spmem 없음 → **신규 생성 필요** (spmem_216x192e1 1 개 또는 spmem_216x64e1 x3)
  - FPGA 모델 (xpm) 도 mem_gen 기존 파일 형식으로 같이
- 포트: CEN = 0 일 때 동작 (Chip Enable, active low), WEN = 0 write / 1 read, A[7:0] (0 ~ 215)

### 2-2. DT 별 패킹 / 4096px 에 필요한 메모리 수
| DT            | bpp | K (px/워드) | 워드 사용 bit | 4096px 워드 수 | 메모리 수 |
| ------------- | --- | ----------- | ------------- | -------------- | --------- |
| RAW8 / UD     | 8   | 24          | 192           | 171            | 1         |
| RAW10         | 10  | 19          | 190           | 216            | 1         |
| RAW12         | 12  | 16          | 192           | 256            | 2         |
| RAW14         | 14  | 13          | 182           | 316            | 2         |
| RAW16 / YUV8  | 16  | 12          | 192           | 342            | 2         |
| RAW20 / YUV10 | 20  | 9           | 180           | 456            | 3         |
| RAW24         | 24  | 8           | 192           | 512            | 3         |
- YUV422 은 px 당 Y + C (8b: 16b, 10b: 20b) 로 봄

### 2-2b. WDR DOL3 (VC0~2 동시 사용, merge 불가) 최대 폭
| DT     | K  | 216 깊이 (현재) | 참고: 256 깊이 |
| ------ | -- | --------------- | -------------- |
| RAW10  | 19 | **4104 (4K OK)** | 4864           |
| RAW12  | 16 | 3456             | **4096**       |
| RAW14  | 13 | 2808             | 3328           |
| RAW16  | 12 | 2592             | 3072           |
- DOL3 는 노출 3 개를 VC0 / VC1 / VC2 로 받음 → 셋 다 출력 중이라 메모리를 빌릴 수 없음
- 216 깊이: 4K DOL3 는 RAW10 까지. 4K RAW12 DOL3 가 필요하면 256 깊이 필요
- 노출 간 라인 정렬은 RX 범위 밖
  - DOL 은 라인 단위로 번갈아 옴: 1H 안에 [L 라인 n] [S 라인 n-a] [VS 라인 n-b] (a, b = 노출 간 오프셋, 수~수십 라인)
  - 같은 라인 번호를 동시에 ISP 에 주려면 L 을 b 라인, S 를 b-a 라인 늦춰야 함 → 라인 버퍼로는 불가
  - 기존 설계: 노출별 채널을 각각 DDR 에 쓰고 (DOL_CHn_WVCNT), 노출별 시작 위치 (DDR_RDOL_LE_VPOS / S0_VPOS) 로
    맞춰 다시 읽음 (Dcp/sync_top.v "DOL ... DDR Fast Read") → WDR 합성
  - 그래서 pix_stream 은 노출 = VC 별 스트림을 들어온 대로 각 VC 출력으로 내보내면 됨
- 기존 DOL_VSYNC_ONE_MOD: VC1 / VC2 가 VC0 의 VSYNC 를 같이 씀 (mipi_rx_ch RX_DOL_VSYNC_ONE) → 같은 옵션 필요한지 TODO
- 센서가 DOL 을 VC 가 아니라 한 VC + 라인 정보 (LI) 로 구분해 보내는 모드면 VC 기반 분리로는 안 됨 → 센서 설정 확인
- VC 별 frame_fsm / ev_q 라 VC 마다 FS / FE / 라인 오프셋이 달라도 그대로 처리

### 2-3. merge (CSR SRAM_MERGE, 기존 MIPI_RAW_SRAM_MERGE 와 같은 방식)
| SRAM_MERGE | VC0 메모리         | 못 쓰는 VC | 최대 폭 (RAW8 / 10 / 12 / 14 / 16 / 20 / 24)       |
| ---------- | ------------------ | ---------- | -------------------------------------------------- |
| 0          | mem0               | -          | 5184 / 4104 / 3456 / 2808 / 2592 / 1944 / 1728     |
| 1          | mem0 + mem1        | VC1        |   -  /  -   / 6912 / 5616 / 5184 / 3888 / 3456     |
| 2          | mem0 + mem1 + mem2 | VC1, VC2   |   -  /  -   /  -   /  -   /  -   / 5832 / 5184     |
- 4K 기준: RAW8 / 10 → 0, RAW12 / 14 / 16 / YUV8 → 1, RAW20 / 24 / YUV10 → 2
- VC1~3 은 merge 안 함 (보조 채널, 자기 메모리 1 개 용량 안에서)
- 주소: VC0 waddr / raddr 10b = {sel[1:0], a[7:0]}
  - a == 215 다음 → {sel + 1, 0} (기존 MEM_WADR 0x0D7 → 0x100 → 0x1D7 → 0x200 과 같음)
  - CEN[m] = ~(접근 & sel == m), A = a
- mem_map (기존 mipi_rx_ctl 1166~1238 줄과 같은 구조)
  - ch_en: 빌려준 VC 를 끔
    ```
    ch_en[0] = 1
    ch_en[1] = (SRAM_MERGE == 0)
    ch_en[2] = (SRAM_MERGE <  2)
    ch_en[3] = 1
    ```
  - 메모리 포트 mux (입력 쪽, 핵심): 빌려준 메모리는 VC0 컨트롤러만 구동 → single-port 충돌 방지
    ```
    mem1.{A, CEN, WEN, D} = (SRAM_MERGE >= 1) ? VC0 쪽 : VC1 쪽
    mem2.{A, CEN, WEN, D} = (SRAM_MERGE == 2) ? VC0 쪽 : VC2 쪽
    ```
  - VC0 read 데이터 mux: VC0 PREFETCH 입력 = mem[raddr sel] 의 Q (mem0 / mem1 / mem2)
  - VC1 / VC2 출력 쪽 데이터 mux 는 불필요: ch_en = 0 이면 그 VC 는 메모리 접근도, 출력도 안 함
  | ch_en[n] = 0 일 때 | 동작                                          |
  | ------------------ | --------------------------------------------- |
  | write 라우터       | VCn 라인 무시 (메모리에 안 씀, VC0 데이터 보호) |
  | VCn rd_ctrl        | rd_req 없음 → 메모리 포트 안 건드림            |
  | VCn ev_q / FSM     | idle 고정                                      |
  | VCn 출력           | VSYNC / HSYNC / DE / DATA = 0                  |
  - pkt_ctrl 에서도 CFG_VC_EN[1/2] = 0 으로 맞추는 게 정상 사용법. pix_stream 쪽은 그래도 막아 두는 안전장치

## 3. WRITE 경로 (공유)

### 3-1. pack (acc)
- bpp / K 는 라인 VC 의 CFG_IMG_DT 로 정함 (SOP 때 잡음)
- 입력 그룹 압축: IN_DATA 의 4 px (24b slot) 에서 각 px 하위 bpp bit 만 이어 붙임 → n x bpp bit
- 누적: acc 에 cnt (현재 px 수) 위치부터 붙임 (acc[cnt x bpp +: n x bpp])
  - cnt + n <  K → cnt += n
  - cnt + n ≥ K → 앞 K px 로 워드 완성 (wr_req), 남은 (cnt + n - K) px 는 acc 앞으로 carry (최대 3 px)
  - IN_EOP & cnt != 0 → 부분 워드 flush (wr_req), cnt = 0
  - IN_SOP → cnt = 0
- carry 가 필요한 DT: K 가 4 의 배수가 아닌 RAW10 (19), RAW14 (13), RAW20 / YUV10 (9)
  - K 를 4 배수로 내리면 carry 는 없어지지만 RAW10 이 16 px/워드 → 4K 에 메모리 2 개 (주 사용 사례 깨짐)
- 한 clock 에 워드 최대 1 개 (K ≥ 8, n ≤ 4)
- acc 폭: 192 + 3 x 24 bit 정도. 시프트량이 cnt x bpp 라 mux 가 큼 → 타이밍 확인 (필요하면 1 단 파이프라인)
- 워드 0 번 px = 라인에서 먼저 온 px, 워드 안 LSB 부터

### 3-2. wr_ctrl
- 라인 VC (SOP 의 IN_VC) 의 waddr: SOP 에서 0, 워드 쓸 때마다 +1 (VC0 merge 면 2-3 주소 규칙)
- write 메모리 선택 = VC + SRAM_MERGE + (VC0 이면 waddr[9:8]). ch_en[VC] = 0 이면 그 라인 전체 버림
- waddr 가 용량 끝 (merge 반영) 을 넘으면 그 워드 버림 (안전장치)

## 4. 포트 시분할 (메모리마다)
```
wr_go = wr_req & (이 메모리가 라인 VC 의 현재 waddr 메모리)          ← 우선
rd_go = rd_req & ~wr_go                                            ← 빈 clock 에
CEN = ~(wr_go | rd_go), WEN = ~wr_go, A = wr_go ? waddr : raddr
```
- write: K px 마다 1 번 → 입력 연속일 때 약 6 clock 에 1 번 (RAW8 24/4, RAW10 19/3.2, RAW24 8/1.33 ...)
  - 패턴상 가장 가까워도 2 clock 간격
- read : K px 마다 1 번 → 최소 8 clock 에 1 번 (1px/clk 출력)
- rd_req 는 들어줄 때까지 유지 → 늦어도 1 clock → prefetch 1 워드로 충분
- 처음 아이디어 ("px 모으는 동안 빈 clock 에 read") 그대로

## 5. 이벤트 큐 ev_q (VC 별, depth 4)
- VC 안에서 FS → LINE ... → FE 순서 보존
- 엔트리
  | 필드      | 폭  | 설명                                              |
  | --------- | --- | ------------------------------------------------- |
  | type      | 2   | LINE / FS / FE / FE_FS (pkt_ctrl 강제 FE + FS 같은 clock) |
  | w_px      | 13  | LINE: IN_WC_PX                                    |
  | wr_words  | 10  | LINE: 지금까지 쓴 워드 수 (시작 조건용)            |
  | done      | 1   | LINE: 라인 닫힘                                   |
  - 시작 주소는 항상 0 (라인마다 0 부터)
- push: IN_SOP → LINE, EV_FS / EV_FE → FS / FE / FE_FS
- 갱신: 워드 write 마다 wr_words += 1, IN_EOP flush 뒤 done (EOP 없는 라인은 8 장 강제 닫기)

## 6. READ / 출력 제어 (VC 별)

### 6-5. 동기 출력 모드 (Clear HDR, CSR HDR_SYNC / HDR_NUM)
- Clear HDR: 같은 노출을 게인 2~3 개로 읽어 VC 별로 보냄. 라인 오프셋 없이 같은 라인 n 이 연달아 옴
  ```
  1H:  [VC0 라인 n] [VC1 라인 n] ([VC2 라인 n])  →  ISP 에는 VC0 n / VC1 n (/ VC2 n) 을 같은 clock 에
  ```
  → 마지막 VC 라인이 올 때까지 앞 VC 라인을 들고 있으면 됨 (약 1 라인 지연). DDR 불필요
- 기존 설계 (확인함)
  - mipi_rx_ctl: CLEAR_HDR 면 모든 채널의 read 시작 (HRPOS) 기준을 마지막 채널 write 카운터로
    (MHCNT_CLHDR = MIPI_PAGE 2 ? CH1_MHCNT : CH2_MHCNT)
  - Dcp: CLEAR_HDR 면 DDR WDR 경로 끔 (WDR_DDR_RWEN = ~MIPI_CLEAR_HDR), SDES_DI / SDES_DI_S0 를 바로 합성
- 우리 설계
  - HDR_SYNC = 1, HDR_NUM = 2 / 3 → VC0 ~ VC(HDR_NUM-1) 를 한 묶음으로
  - 시작 조건: 묶음 안 모든 VC 의 head 가 LINE + 모든 frame_fsm F_LINE + **마지막 VC** 의 wr_words ≥ THR_WORDS
  - 묶음 안 line_fsm 을 같은 clock 에 시작 (VC0 타이밍을 나머지가 따라감) → HSYNC / DE 완전히 같음
  - VSYNC 도 VC0 기준 공유 (기존 DOL_VSYNC_ONE_MOD 와 같은 생각)
  - merge 못 씀 (묶음 VC 가 모두 자기 메모리 사용) → 최대 폭은 2-2b 표와 같음 (216: 4K 는 RAW10 까지)
- 덮어쓰기 조건 (VC0 기준, 가장 오래 들고 있음)
  - read 시작 ≈ VC0 SOP + (HDR_NUM - 1) x (라인 입력 시간 + 패킷 간격)
  - 다음 VC0 SOP (= 1H 뒤) - read 시작 ≥ w_px x (1 - 1 / R_in)  (7-2 와 같은 식)
  - 즉 1H ≥ (HDR_NUM - 1) x 라인 입력 시간 + w_px x (1 - 1 / R_in), 그리고 1H ≥ HTOTAL_OUT

## 7. 속도 / 덮어쓰기 조건 (VC 별)

### 7-1. 라인 주기 (필수)
- 출력 라인 1 개 = HTOTAL_OUT = HSA + HBP + w_px + HFP (clock)
- **같은 VC 의 라인 간격 (SOP → 다음 SOP) ≥ HTOTAL_OUT** (평균)
- 안 맞으면 라인마다 출력이 밀려 누적 → 덮어쓰기

### 7-2. 덮어쓰기 (라인마다 0 부터 쓰므로)
- 다음 라인이 0 번지부터 쓰기 시작해도 앞 라인의 안 읽은 워드를 앞지르면 안 됨
- 조건: **다음 SOP - 앞 라인 read 시작 ≥ w_px x (1 - 1 / R_in)** (clock)
  - R_in = 라인 안 입력 속도 (px/clk): RAW8 4, RAW10 3.2, RAW12 2.67, RAW14 2.29, RAW16 2, RAW20 1.6, RAW24 1.33
  - 예) RAW10 4096px → 2816 clock. 7-1 이 성립하면 (라인 간격 ≥ 4096 + blanking) 자동으로 만족
- 첫 라인 read 시작이 늦어지는 만큼 (VS_DLY + VSA + VBP_MIN 이 FS → 첫 SOP 보다 김) 여유가 줄어듦
  - 허용 지연 ≈ 라인 간격 - w_px x (1 - 1 / R_in)

## 8. 오류 처리: 범위 밖, 구조 안전장치만
- 오류 검출 / 기록 / 정책은 pkt_ctrl 담당. pix_stream 은 오류 입력을 받지 않음
- 비정상 입력에서 멈추거나 다음 라인과 섞이지 않도록 최소한만
  | 상황                         | 동작                                                     |
  | ---------------------------- | -------------------------------------------------------- |
  | EOP 없이 끝난 라인 (잘림)     | 같은 VC 의 다음 SOP / FE 가 오면 그 라인을 강제 닫음       |
  | DE 중 데이터 모자람          | DE 길이 w_px 유지, 메모리 값 그대로 출력                  |
  | waddr 가 용량 끝을 넘음       | 그 워드 버림                                             |

## 9. 인터페이스 초안

### 출력 (VC 별 n = 0~3)
| 신호                  | 폭 | 비고       |
| --------------------- | -- | ---------- |
| PIX_VSYNCn            | 1  | frame_fsm  |
| PIX_HSYNCn / PIX_DEn  | 1  | line_fsm   |
| PIX_DATAn             | 24 | 1px        |
- TODO: 기존 DCP 입력 형식 (MIPI_VLOCK / HLOCK 펄스, ACT_MIPI, MIPI_DO) 에 맞출지

### CSR
- 공통: SRAM_MERGE[1:0], HDR_SYNC, HDR_NUM[1:0]
- VC 별: THR_WORDS, HSA, HBP, HFP, VS_DLY, VSA, VBP_MIN, VFP_MIN
- DT: CFG_IMG_DT0~3 재사용 (bpp / K 결정)

## 10. 구현 순서
1. 메모리 생성: spmem 216x192 (또는 216x64 x3) + FPGA 모델
2. 인터페이스 합의
   - ISP 담당: 출력 형식 (기존 MIPI_DO?), 출력 클럭, 24b 정렬 (LSB / MSB), VC1~3 용도
   - Donghak Oh: data_unpack 출력 포맷, pkt_ctrl OUT_WC 추가, top 출력 VC 4 세트로 변경
3. pack: DT 별 패턴으로 워드 조립 확인 (carry: RAW10 / 14 / 20, EOP flush)
4. VC 채널 1 개: 시분할 + rd_ctrl + line_fsm (RAW8 연속 write 중 1px 출력 안 끊기는지)
5. merge (SRAM_MERGE 1 / 2): VC0 4K RAW12 / RAW24 주소 넘김
6. ev_q + frame_fsm, FE / FS / FE_FS 순서
7. 7 장 조건: 라인 간격 / 첫 라인 지연 바꿔가며 덮어쓰기 없는지
8. generate x4, VC 섞인 입력, /vlint, TB

## 11. TODO / 미정
- [ ] spmem 216x192 생성 (메모리 컴파일러, 216x192 1 개 vs 216x64 x3)
- [ ] 출력 형식: 기존 DCP 입력 (VLOCK / HLOCK / ACT / DO) 호환 여부, 24b 정렬
- [ ] 출력 클럭: 기존은 채널별 MPCK_CHn + 2-port 메모리로 CDC. single-port 면 입출력 같은 클럭 필수 → 맞는지
- [ ] VC1~3 (보조) 용도 / 최대 해상도 → merge 모드에서 못 쓰게 되는 것 괜찮은지
- [ ] (선택) 기존 MIPI_CH23_4K 처럼 VC2 가 mem3 을 빌리는 모드 필요 여부
- [ ] **DOL3 목표 해상도 / bit (4K RAW12 DOL3 필요하면 216 → 256 깊이)**
- [ ] DOL: VSYNC_ONE 모드 (VC1/2 가 VC0 VSYNC 공유) 필요 여부, 센서 DOL 이 VC 구분 방식인지
- [ ] Clear HDR: 게인 이미지가 VC 로 구분되어 오는지 (센서 설정), HDR_NUM 2 / 3 둘 다 필요한지
- [ ] 같은 VC 라인 간격 ≥ HTOTAL_OUT 이 센서 모드별로 성립하는지 (7-1)
- [ ] 입력 valid 가 라인 안에서 끊기는지 → THR_WORDS 기본값
- [ ] pack 시프트 mux 타이밍 (cnt x bpp 가변 시프트)

# NEXT
```md
// write

(현재) 192b 쌓고 VC에 맞게 write
(NEXT) write address는 유지 but 메모리 공유 모드에 따라 어떤 메모리에 write를 진행할지 결정
(DETAIL) VC0 LINE MEMORY -> Write Complete => (아직 남음) VC1 LINE MEMORY -> Write Complete => (아직 남음) VC2 LINE MEMORY -> Write Complete
(유지) 메모리 핑퐁 구조

// read

(현재) EOP 다음 다음 클럭부터 read
(NEXT) VC0 LINE MEMORY -> Read Complete => (아직 남음) VC1 LINE MEMORY -> Read Complete => (아직 남음) VC2 LINE MEMORY -> Read Complete

라인 메모리 

(현재) 512x192 => 4096x24 (4K & RAW24)
(NEXT) 4096x24 (4K & RAW24)

# ============================================================================== #
DT_RAW10:     4 4 4 4 10b*16px
DT_RAW12:     2 2 4 2 2 4 12b*16px
DT_RAW14:     4 4 4 14b*12px
DT_RAW16:     2 2 2 2 2 2 16b*12px
DT_RAW20:     2 2 2 2 20b*8px
DT_RAW24:     1 1 2 1 1 2 24b*8px
DT_YUV422_8:  2 2 2 2 2 2 16b*12px
DT_YUV422_10: trunc: 2 2 2 2 2 2 16b*12px / no trunc: 2 2 2 2 20b*8px
default: // 4 4 4 4 4 4 8b*24px -> DT_RAW8, UserDefined

| bpp | K (px/워드) | 워드 사용 bit | 4096px 워드 수 | 메모리 수 |
| --- | ---------- | ------------ | ------------- | -------- |
| 8   | 24         | 192          | 171           | 1        |
| 10  | 16         | 160          | **256**       | 1        |
| 12  | 16         | 192          | **256**       | 1        |
| 14  | 12         | 168          | 341           | 2        |
| 16  | 12         | 192          | 342           | 2        |
| 20  | 8          | 160          | 512           | 2        |
| 24  | 8          | 192          | 512           | 2        |

```
################################################################################
# FREE-RUN SYNC (CFG_SYNC_BYS = 0) 설계 정리 (2026.12.08)
################################################################################

## F-0. 배경
- 기존 Sdes (mipi_rx_ch): `MIPI_CHn_SYNC_BYS` 리셋값 0 = free-run 이 기본
  - HTWO / VTWO 카운터로 HLOCK / VLOCK 생성, 라인 메모리 read 는 `MHCNT == RX_HRPOS` 에서 시작
  - `MIPI_CHn_SYNC_UP` (0x74~0x77 [31]) 에 1 쓰기 = one-shot 트리거 → 다음 센서 VSYNC 에서 MHCNT / MVCNT 리셋
  - 라인 메모리 1 개 (2-port), write 시작 직후부터 read 가능 (cut-through)
- 현재 pix_stream: EOP 에서 read 시작 (이벤트 방식) → 누적 오차 없음, 대신 출력 타이밍이 센서를 따라감
- free-run 으로 얻는 것
  - 프레임 안 HLOCK 간격 통일 (모든 라인 HWTO clock)
  - 라인 잘림 / 손실 → 빈 라인으로 자리 유지 (아래 라인이 밀리지 않음)
  - 센서 정지 → HLOCK / VLOCK 유지 (ACT = 0)
- 출력 타이밍 규칙성은 출력단 (yc_rsync, RYC_OSYNC_MOD 리셋 1, DDR 뒤 free-run) 이 이미 담당 → MIPI 단 free-run 의 실익은 위 3 가지

## F-1. 동작 요약
```
SYNC_BYS=1 : 기존 그대로 (EOP → read, HSYNC / VSYNC 는 read 시작 기준)
SYNC_BYS=0 : free-run
  hcnt  : clock 마다 +1, HWTO-1 에서 wrap → tick (라인 시작)
  vcnt  : tick 마다 +1,  VWTO-1 에서 wrap → VSYNC
  EOP   : r_ready = 1 (read 시작 안 함)
  tick & ready  → read 시작 (기존 HSYNC → H_DLY → DE 경로)
  tick & ~ready → HSYNC 만 (빈 라인)
  SYNC_UP → r_arm → 다음 프레임 첫 EOP 에서 hcnt / vcnt 재로드 (정렬, one-shot)
```
- 카운터 = 언제 읽을지 (타이밍), EOP = 읽을 게 있는지 (ready) + 프레임마다 위상 기준
- SYNC_UP 자체는 카운터를 안 건드림. 카운터를 바꾸는 건 첫 EOP 의 재로드, SYNC_UP 은 그 재로드를 한 번 허용

## F-2. CFG / 포트
| 포트            | 폭        | 의미                                                 |
| --------------- | --------- | ---------------------------------------------------- |
| CFG_SYNC_BYS    | [VC_N-1:0] | 1: free-run 끔 / 0: free-run (quasi-static)         |
| CFG_VCn_HWTO    | ALGN_HW   | 라인당 clock 수 (HLOCK 간격)                          |
| CFG_VCn_VWTO    | ALGN_VW   | 프레임당 라인 수 (VLOCK 간격, vblank 포함)             |
| CFG_VCn_RPOS    | ALGN_HW   | 첫 EOP → 첫 HLOCK 지연                                |
| CFG_SYNC_UP     | 1 (or VC_N) | **PCLK 1clk 펄스** (reg SC 비트 → CSI2_RX_CDC_CLR)  |
- wrap 기준 `== HWTO-1` / `== VWTO-1` → 주기 = HWTO / VWTO (기존 Sdes 는 `== HTWO` → 주기 HTWO+1). CSR 설명에 명시
- RPOS 이름: 기존 Sdes HRPOS (라인 시작 기준) 와 다름. **EOP 기준**
- (선택) RPOS 자동: `RPOS = (HWTO - NPX - H_DLY - 2) / 2` (창 가운데), 수동 선택 비트

## F-3. 신호 정의 (VC n)
| 신호         | 식                                                         | 의미                     |
| ------------ | ---------------------------------------------------------- | ------------------------ |
| w_eop_m      | w_eop_vc_m[CFG_VC_SYNC_MODE]                               | read 대상 EOP (묶음 반영) |
| w_first_eop  | w_eop_m & ((r_fs & ~w_fs) \| r_first)                      | 프레임 첫 라인 EOP (기존 VSYNC 조건) |
| w_algn       | ~SYNC_BYS & w_first_eop & r_arm                            | 정렬 순간                 |
| w_tick       | ~SYNC_BYS & (hcnt == HWTO-1) & ~w_algn                     | 라인 시작                 |
| w_vwrap      | w_tick & (vcnt == VWTO-1)                                  | 프레임 시작               |
| w_tick_s     | 묶음 매핑한 w_tick (마지막 VC → 앞 VC)                      |                          |
| w_rd_start   | SYNC_BYS ? w_eop_m : w_tick_s & (r_ready \| w_eop_m)       | read 시작                 |

## F-4. 레지스터 갱신 (우선순위 순)
| 레지스터          | ① 1순위                    | ②                | ③               | 그 외 |
| ----------------- | -------------------------- | ---------------- | ---------------- | ----- |
| hcnt              | w_algn → HWTO-1-RPOS       | w_tick → 0       | +1               | -     |
| vcnt              | w_algn → VWTO-1            | w_vwrap → 0      | w_tick → +1      | 유지  |
| r_arm (리셋 1)    | w_algn → 0                 | SYNC_UP → 1      |                  | 유지  |
| r_ready           | w_tick_s → 0               | w_eop_m → 1      |                  | 유지  |
| r_fr_empty        | w_tick_s & ~(r_ready \| w_eop_m) (매 clock) |  |                 |       |
- 정렬은 카운터 현재 값과 상관없이 덮어씀 → 정렬 순간 HLOCK / VLOCK 간격이 한 번 불규칙 (프레임당 1 회, vblank)
- vcnt 를 VWTO-1 로 로드 → 첫 tick 에서 wrap 하며 VSYNC (pending 플래그 불필요)

## F-5. 타이밍
```
                첫 EOP (w_algn)
                   │
hcnt : ... x  x    │ HWTO-1-RPOS ... HWTO-1  0 ... HWTO-1  0 ...
vcnt : ... y  y    │ VWTO-1      ... VWTO-1  0 ... 0       1 ...
tick :             │                    ▲             ▲             ▲
VSYNC:             │                    ▲
HSYNC:             │                     ▲             ▲             ▲   (tick +1clk)
DE   :             │                     └H_DLY┘[line0] └H_DLY┘[line1]
                   └────── RPOS ────────┘└──── HWTO ───┘
```
- 프레임 안 HLOCK 열은 하나. 라인 k 는 k 번째 HLOCK 에서 read. 둘째 라인부터의 EOP 는 HLOCK 을 만들지 않고 ready 만 세움
- VLOCK = 첫 라인 HLOCK 과 같은 tick
- 마지막 라인 이후: HWTO 마다 빈 라인 HLOCK, VWTO 마다 VLOCK (SYNC_UP 다시 오면 다음 첫 EOP 에서 재정렬)
- RPOS 는 위상 (HLOCK 열 전체 위치) 만 바꿈, 간격은 항상 HWTO

## F-6. 코드 초안

### F-6-1. 추가
```verilog
//=================================================================================================
// Free-run sync (CFG_SYNC_BYS = 0)
//=================================================================================================
    wire [ALGN_HW*VC_N-1:0]  w_cfg_hwto = {CFG_VC3_HWTO, CFG_VC2_HWTO, CFG_VC1_HWTO, CFG_VC0_HWTO};
    wire [ALGN_VW*VC_N-1:0]  w_cfg_vwto = {CFG_VC3_VWTO, CFG_VC2_VWTO, CFG_VC1_VWTO, CFG_VC0_VWTO};
    wire [ALGN_HW*VC_N-1:0]  w_cfg_rpos = {CFG_VC3_RPOS, CFG_VC2_RPOS, CFG_VC1_RPOS, CFG_VC0_RPOS};
    reg  [ALGN_HW*VC_N-1:0]  r_hcnt, w_hcnt;
    reg  [ALGN_VW*VC_N-1:0]  r_vcnt, w_vcnt;
    reg  [VC_N-1:0]          r_arm;       // SYNC_UP -> 다음 첫 EOP 에서 정렬 (리셋 1: 첫 정렬 자동)
    reg  [VC_N-1:0]          r_ready;     // write 끝난 라인 대기
    reg  [VC_N-1:0]          r_fr_empty;  // 빈 라인 HSYNC (tick 다음 clock)
    reg  [VC_N-1:0]          w_tick, w_vwrap;
    wire [VC_N-1:0]          w_eop_m     = w_eop_vc_m[CFG_VC_SYNC_MODE];
    wire [VC_N-1:0]          w_first_eop = w_eop_m & ((r_fs & ~w_fs) | r_first);
    wire [VC_N-1:0]          w_algn      = ~CFG_SYNC_BYS & w_first_eop & r_arm;
    wire [VC_N-1:0]          w_tick_m    [0:PX_MODE_CASES-1];   // 묶음 모드: 마지막 VC tick 을 앞 VC 에
    assign w_tick_m[0] =  w_tick;
    assign w_tick_m[1] = {w_tick[3:2], {2{w_tick[1]}}};
    assign w_tick_m[2] = {w_tick[3],   {3{w_tick[2]}}};
    assign w_tick_m[3] =  w_tick;
    wire [VC_N-1:0]          w_tick_s    = w_tick_m[CFG_VC_SYNC_MODE];
    // w_vwrap_s : w_vwrap 도 같은 방식으로 묶음 매핑
    wire [VC_N-1:0]          w_rd_start  = (CFG_SYNC_BYS & w_eop_m) | (~CFG_SYNC_BYS & w_tick_s & (r_ready | w_eop_m));

    always @(*) begin
        for (lk = 0; lk < VC_N; lk = lk + 1) begin
            w_tick[lk]  = ~CFG_SYNC_BYS[lk] & ~w_algn[lk] & (r_hcnt[lk*ALGN_HW+:ALGN_HW] == w_cfg_hwto[lk*ALGN_HW+:ALGN_HW] - 1'd1);
            w_vwrap[lk] = w_tick[lk] & (r_vcnt[lk*ALGN_VW+:ALGN_VW] == w_cfg_vwto[lk*ALGN_VW+:ALGN_VW] - 1'd1);
            if (w_algn[lk])       w_hcnt[lk*ALGN_HW+:ALGN_HW] = w_cfg_hwto[lk*ALGN_HW+:ALGN_HW] - 1'd1 - w_cfg_rpos[lk*ALGN_HW+:ALGN_HW];
            else if (w_tick[lk])  w_hcnt[lk*ALGN_HW+:ALGN_HW] = {ALGN_HW{1'd0}};
            else                  w_hcnt[lk*ALGN_HW+:ALGN_HW] = r_hcnt[lk*ALGN_HW+:ALGN_HW] + 1'd1;
            if (w_algn[lk])       w_vcnt[lk*ALGN_VW+:ALGN_VW] = w_cfg_vwto[lk*ALGN_VW+:ALGN_VW] - 1'd1;
            else if (w_vwrap[lk]) w_vcnt[lk*ALGN_VW+:ALGN_VW] = {ALGN_VW{1'd0}};
            else if (w_tick[lk])  w_vcnt[lk*ALGN_VW+:ALGN_VW] = r_vcnt[lk*ALGN_VW+:ALGN_VW] + 1'd1;
            else                  w_vcnt[lk*ALGN_VW+:ALGN_VW] = r_vcnt[lk*ALGN_VW+:ALGN_VW];
        end
    end

    always @(posedge CLK or negedge RSTN) begin
        if (!RSTN) begin
            r_hcnt     <= {ALGN_HW*VC_N{1'd0}};
            r_vcnt     <= {ALGN_VW*VC_N{1'd0}};
            r_arm      <= {VC_N{1'd1}};
            r_ready    <= {VC_N{1'd0}};
            r_fr_empty <= {VC_N{1'd0}};
        end else begin
            r_hcnt     <= w_hcnt;
            r_vcnt     <= w_vcnt;
            r_arm      <= ~w_algn & (r_arm | {VC_N{CFG_SYNC_UP}});
            r_ready    <= ~CFG_SYNC_BYS & ~w_tick_s & (r_ready | w_eop_m);
            r_fr_empty <= ~CFG_SYNC_BYS &  w_tick_s & ~(r_ready | w_eop_m);
        end
    end
```
- 전력: SYNC_BYS=1 일 때 카운터 갱신 막으려면 enable 추가

### F-6-2. 기존 코드 수정 (4 곳)
| 위치                       | 수정                                                         |
| -------------------------- | ------------------------------------------------------------ |
| w_rd_on                    | r_rd_en \| r_rd_en_d \| w_rd_start                           |
| read 시작 (else if EOP)    | end else if (w_rd_start[lm]) begin                           |
| w_err_overrun              | w_eop_m & (r_rd_en \| (~CFG_SYNC_BYS & r_ready & ~w_tick_s)) |
| w_pix_vsync / w_pix_hsync  | 아래                                                         |
```verilog
w_pix_vsync[ln] = CFG_SYNC_BYS[ln] ? w_first_eop[ln] : (w_tick_s[ln] & w_vwrap_s[ln]);   // read 시작과 같은 clock
w_pix_hsync[ln] = (r_rd_en[ln] & ~r_rd_en_d[ln] & (r_hdly_cnt[ln] == {HDLY_WIDTH{1'd0}})) | r_fr_empty[ln];
```
- HSYNC 는 SYNC_BYS 와 상관없이 기존 식 + 빈 라인. HSYNC → H_DLY → DE 관계 유지 → isp_out ACT_DLY / HRPOS_M 그대로
- sync 만 카운터로 바꾸고 read 는 EOP 에 두면 HSYNC → DE 간격이 라인마다 달라짐 → 반드시 read 시작을 tick 으로

## F-7. 묶음 모드 (CFG_VC_SYNC_MODE 1 / 2)
- read 시작 / VSYNC / 빈 라인 모두 w_tick_s, w_vwrap_s (마지막 VC 값을 앞 VC 에 복사) → 묶음 VC HSYNC / DE 같은 clock
- w_first_eop 은 w_eop_vc_m 기반 → 앞 VC 도 마지막 VC 와 같은 clock 에 정렬
- 규칙: 묶음 VC 는 HWTO / VWTO / RPOS 같게

## F-8. 설정 제약 (Caution)
```
D + J  <  RPOS  <  HWTO - NPX - H_DLY - 2 - D - J
  D : 프레임 안 drift = 라인 수 x |HWTO - 센서 평균 라인 주기|  (ppm + 정수로 안 떨어지는 오차)
  J : EOP 지터 (CDC, 버스트), 누적 안 됨
HWTO = 센서 평균 라인 주기 (PCLK clock)     ← 최악값 아님. 평균과 다르면 라인 수만큼 누적
VWTO = 센서 프레임 라인 수 (vblank 포함)
```
- 지터 (누적 X) 는 RPOS 로, 평균 주기 차이 (누적 O) 는 HWTO 를 평균에 맞추고 재정렬로 리셋
- 예) 라인 2200 clk, NPX 1920, H_DLY 16 → 창 262 clk (±131). 50 ppm x 1125 라인 ≈ 124 clk → 1 프레임 겨우
  - 정수 오차 (예: 2200.4 clk → 0.4 x 1125 ≈ 450 clk) 가 있으면 1 프레임도 못 버팀 → 소수부 HWTO 검토
  - 4K (라인 수 2 배) 는 ppm 만으로도 넘음
- 2 뱅크 창이 좁은 이유: EOP 뒤에만 read (single-port ping-pong) → 창 ≈ 수평 blank
  - Sdes 는 2-port cut-through → 창 = 라인 주기 - (read 시간 - write 시간), 훨씬 넓음
  - N 뱅크: 창 = (N-1) x 라인 주기 - NPX - H_DLY - 2 (뱅크 1 개 = 라인 1 주기 여유)
- one-shot 이라 drift 가 프레임마다 쌓임 → FW 가 SYNC_UP 을 주기적으로 (매 프레임) 써야 함
- 설정 변경은 SYNC_BYS=1 일 때, 또는 바꾼 뒤 SYNC_UP

## F-9. 경계 상황
| 상황                        | 동작                                                     |
| --------------------------- | -------------------------------------------------------- |
| 리셋 직후                   | r_arm = 1 → 첫 프레임 자동 정렬                           |
| 정렬과 wrap 같은 clock      | 정렬 우선 (w_tick 에 ~w_algn)                             |
| 정렬 직전 tick              | 그 tick 유효, 정렬 뒤 RPOS 동안 tick 없음                  |
| 정렬 순간 read 진행 중       | read 는 끝까지, 카운터만 재로드                            |
| 프레임 중간 SYNC_UP          | 다음 FS 뒤 첫 라인에서 정렬                                |
| FS 지나고 첫 EOP 전 SYNC_UP  | 이번 프레임에서 정렬                                       |
| 센서 정지 중 SYNC_UP         | 재개 후 첫 프레임까지 arm 유지                             |
| SYNC_UP 여러 번              | 정렬 1 번                                                 |
| 첫 라인 잘림                 | EOP 없음 → 다음 라인이 첫 EOP (그 프레임 영상 한 줄 위로)   |
| VWTO wrap 직후 정렬          | VLOCK 짧은 간격 2 번 (짧은 프레임). Sdes SYNC_ALGN 도 같음   |
| 센서 정지                    | tick 마다 빈 라인, VWTO 마다 VSYNC, DE = 0                 |
| embedded 라인               | pix_stream 에 PIX_EOP 로 오면 그게 첫 EOP (현재 VSYNC 도 같음) → 확인 필요 |

## F-10. 현재 코드 확인 사항 (2026.12.08 기준)
| 위치                  | 내용                                                                  |
| --------------------- | --------------------------------------------------------------------- |
| CFG_SYNC_BYS (95 행)  | `[$clog2(VC_N)-1:0]` (2b) 인데 `[ln]` 으로 4 VC 인덱싱 → `[VC_N-1:0]` |
| 363 행 부근           | 세미콜론 뒤 남은 식 (문법 오류)                                         |
| w_cfg_posw            | ALGN_POSW → ALGN_HW 폭 통일 (이름 w_cfg_rpos)                          |
| w_pix_vsync / hsync   | 카운터 비교 `!=` → 거의 항상 1. F-6-2 처럼 교체                        |
| CFG_SYNC_UP 주석      | quasi-static 아님, PCLK 펄스                                           |
| 이름                  | HWTO / VWTO vs 기존 HTWO / VTWO 철자 통일 여부                          |

## F-11. reg / top
- reg: HWTO / VWTO / RPOS 는 VC 영역 (0x300 + n*0x40, PXN_LINE 옆) quasi-static. SYNC_UP 은 SC 비트, CSI2_RX_CDC_CLR DIN 에 추가 (16 → 17 or 20)
- top: pix_stream 포트 연결만. isp_out 변경 없음 (PIX_HSYNC / VSYNC 로 HLOCK / VLOCK 생성)

## F-12. 검증 (SIM_PIX_STREAM)
| 케이스                     | 확인                                                     |
| -------------------------- | -------------------------------------------------------- |
| SYNC_BYS=1                 | 기존 regression 그대로 PASS                               |
| 정렬                       | 첫 EOP + RPOS 에 HSYNC + VSYNC, 이후 HWTO 간격            |
| 센서 라인 주기 ≠ HWTO       | 창 안: 라인 빠짐 없음 / 창 밖: OVERRUN 또는 빈 라인        |
| vblank / 센서 정지          | 빈 라인 HSYNC HWTO 간격, VSYNC VWTO 간격, DE = 0          |
| SYNC_UP 중간 입력           | 다음 프레임 첫 EOP 에서 재정렬                             |
| 첫 라인 잘림                | 둘째 라인 기준 정렬                                        |
| 묶음 모드 1 / 2             | 묶음 VC HSYNC / DE 동시 시작                               |
- top (SIM_RX_TOP): SYNC_UP CSR → CDC → pix_stream 경로 1 케이스

## F-13. TODO / 미정
- [ ] 기존 칩 FW 가 SYNC_UP 을 매 프레임 쓰는지 / 센서 slave 인지 / SYNC_BYS=1 로 쓰는지 (FW 코드 확인)
- [ ] SYNC_UP VC 별 (4b) vs 공통 (1b)
- [ ] AUTO 정렬 모드 (매 프레임 HW 자동 재정렬, FW 부담 / 지연 없음) 추가 여부
- [ ] RPOS 자동 계산 (창 / 2) + 수동 선택
- [ ] 소수부 HWTO (누산기로 HWTO / HWTO+1 섞기) → 정수 오차 제거
- [ ] 대상 센서 모드별 창 계산 (라인 주기, 센서 클럭, PCLK) → 2 뱅크로 충분한지, 3 뱅크 필요한지
- [ ] DCP: vblank 중 빈 라인 HLOCK / HRPOS_M 이 HRPOS_CHn_VCNT / FBD PRE_M2 에 문제 없는지
- [ ] embedded 라인이 pix_stream 에 PIX_EOP 로 들어오는지
