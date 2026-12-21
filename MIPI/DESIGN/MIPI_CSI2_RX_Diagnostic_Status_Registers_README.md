# MIPI D-PHY CSI-2 RX – Diagnostic & Status Registers

## 1. Overview

FW가 CSI-2 RX의 수신 상태와 오류 원인을 확인할 수 있도록 Diagnostic/Status Register를 추가한다.

목표:
- D-PHY 및 CSI-2 Protocol 오류 검출
- Frame/Line/Pixel 수신 상태 확인
- 데이터 유실 및 내부 Buffer 문제 추적
- 오류 발생 시점의 Packet 및 상태 정보 보존
- FW에서 수신 품질과 영상 무결성을 판단할 수 있는 진단 정보 제공

## 2. Diagnostic Items

### 2.1 D-PHY Layer

| Item | Description |
|---|---|
| Lane Stop State | Lane별 Stop State 상태 |
| Lane HS Activity | Lane별 High-Speed 수신 상태 |
| HS Entry/Exit Count | HS 진입 및 종료 횟수 |
| SoT Error Count | Start of Transmission 오류 횟수 |
| SoT Sync Error Count | SoT 동기화 오류 횟수 |
| PHY Error Sticky | D-PHY 오류 발생 여부 |
| Lane Timeout | PHY 상태 전이 Timeout |
| Lane Error Information | 오류가 발생한 Lane 정보 |

### 2.2 CSI-2 Protocol Layer

| Item | Description |
|---|---|
| ECC Corrected Count | ECC로 정정된 Header 횟수 |
| ECC Uncorrectable Count | 정정 불가능한 Header 오류 횟수 |
| CRC Error Count | Payload CRC 오류 횟수 |
| Received Word Count | 실제 수신한 Packet WC |
| Expected Word Count | 예상 WC |
| FS / FE Count | Frame Start / End 수신 횟수 |
| LS / LE Count | Line Start / End 수신 횟수 |
| Packet Count | 전체 Packet 수신 횟수 |
| Unknown DT Count | 지원하지 않는 Data Type 수신 횟수 |
| Invalid VC Count | 유효하지 않은 Virtual Channel 수신 횟수 |
| Protocol Error Sticky | Protocol 오류 발생 여부 |

### 2.3 Pixel Stream Layer

| Item | Description |
|---|---|
| Pixel Count | 출력 Pixel 수 |
| Line Count | 출력 Line 수 |
| Line Length Error | 예상 Pixel 수와 실제 Pixel 수 불일치 |
| FIFO Overflow / Underflow | FIFO 데이터 유실 및 공급 부족 |
| Line Buffer Overflow / Underflow | Line Buffer 오류 |
| Invalid Pixel Count | 유효하지 않은 Pixel 수 |
| DT Mismatch | 수신 DT와 Unpacking 설정 불일치 |
| Pixel Valid Gap | Pixel Valid 중단 구간 또는 횟수 |

### 2.4 Video Integrity

| Item | Description |
|---|---|
| Frame Row Count | 프레임별 실제 Row 수 |
| Frame Pixel Count | 프레임별 실제 Pixel 수 |
| Frame Total WC | 프레임 내 WC 누적값 |
| Min / Max Line WC | 최소 및 최대 Line WC |
| Frame Period | 프레임 주기 및 FPS 통계 |
| Incomplete Frame Count | 비정상적으로 종료된 Frame 수 |
| Missing / Extra Line Count | 누락 또는 초과 Line 수 |
| Expected vs. Actual | 예상 해상도/DT/WC와 실제 수신값 비교 |

> Frame/Line 판정은 구현된 FS/FE, LS/LE 처리 정책과 지원 Packet 형식에 맞춰 정의한다.

### 2.5 System & Debug

| Item | Description |
|---|---|
| RX Active | RX 동작 상태 |
| Last Packet DT / VC / WC | 마지막 수신 Packet 정보 |
| Last Error Code | 마지막 오류 종류 |
| First Error Information | 최초 오류 정보 보존 |
| Last Error Context | 오류 당시 DT/VC/WC 및 Frame/Line 정보 |
| Packet / Frame Timeout Count | Packet 및 Frame Timeout 횟수 |
| Reset Count | RX Reset 횟수 |
| Frame Drop Count | 폐기된 Frame 수 |
| Total Received Bytes | 누적 수신 데이터량 |

### 2.6 Performance Statistics

- FIFO Maximum Occupancy
- SRAM/Line Buffer Maximum Occupancy
- Maximum Line Processing Time
- Maximum Frame Processing Time
- Average Frame Period / FPS
- Total Packet / Frame / Byte Count

## 3. Recommended Register Architecture

| Register Group | Example Registers | Purpose |
|---|---|---|
| RX Status | `RX_STATUS` | RX/Frame/Line 동작 상태 |
| PHY Status | `PHY_STATUS` | Lane Stop State 및 HS Activity |
| PHY Error | `PHY_ERROR`, `PHY_ERROR_CNT` | PHY Sticky 및 오류 카운터 |
| Packet Status | `PKT_STATUS`, `PKT_COUNT` | 마지막 Packet 및 Packet 통계 |
| ECC | `ECC_STATUS`, `ECC_COUNT` | ECC 정정/검출 결과 |
| CRC | `CRC_STATUS`, `CRC_COUNT` | CRC 오류 상태 및 카운터 |
| Frame | `FRAME_STATUS`, `FRAME_COUNT` | Frame/Line/Pixel 통계 |
| Expected/Actual | `FRAME_EXPECTED`, `FRAME_ACTUAL` | 예상값과 실제값 비교 |
| Pixel Stream | `PIXEL_STATUS`, `PIXEL_ERROR` | Pixel/FIFO/Line Buffer 상태 |
| Error Context | `FIRST_ERROR_INFO`, `LAST_ERROR_INFO` | 오류 발생 당시 정보 |
| Debug Control | `DEBUG_CTRL` | Counter Clear 및 Snapshot 제어 |

## 4. Recommended Implementation Priority

### Priority 1 – Essential

- Frame Row Count / Pixel Count
- ECC Corrected / Uncorrectable Count
- CRC Error Count
- Received WC 및 Expected WC 비교
- PHY / Protocol Error Sticky
- FIFO 및 Line Buffer Overflow / Underflow
- First/Last Error Information

### Priority 2 – Useful

- FS/FE/LS/LE Count
- Packet Count 및 DT/VC 통계
- Frame/Packet Timeout
- Frame별 오류 통계
- FIFO Maximum Occupancy
- Frame Period 및 FPS 통계
- Lane별 SoT Error Count

### Priority 3 – Advanced

- Pixel Valid Gap 통계
- Line/Frame Processing Time
- Lane별 HS Activity 통계
- 누적 수신 Byte 통계
- SRAM/Line Buffer Occupancy 통계

## 5. Register Design Considerations

### Counter and Sticky

- Sticky Register: 오류 발생 여부를 유지한다.
- Error Counter: 오류 발생 횟수를 누적한다.
- First Error Capture: 최초 오류 정보를 FW Clear 전까지 보존한다.
- Last Error Capture: 가장 최근 오류 정보를 갱신한다.
- Counter Overflow: Wrap-around 또는 Saturation 정책을 명확히 정의한다.

### Snapshot

Frame 종료 시점에 Frame 단위 통계를 Snapshot으로 저장하는 방식을 권장한다.

예시:
- Frame Row / Pixel Count
- Packet Count 및 Total WC
- ECC / CRC Error Count
- PHY Error Count
- FIFO / Line Buffer Error Count

누적 통계와 Frame별 통계는 별도 관리한다.

### Clock Domain Crossing (CDC)

- PHY/RX Clock Domain의 Counter를 APB Clock Domain에서 직접 다중 비트 샘플링하지 않는다.
- Snapshot Request/Acknowledge Handshake 등 일관된 데이터 전달 구조를 사용한다.
- 단순 2-FF Synchronizer는 다중 비트 Counter 전달에 사용하지 않는다.

### Clear Policy

- Sticky: W1C(Write 1 to Clear) 방식 고려
- Counter: 별도 Clear 명령 또는 제어 비트 사용
- Frame Counter: Frame Start에서 초기화
- Reset: IP Reset 시 초기화
- Clear와 새로운 오류가 같은 사이클에 발생하면 오류 Set 우선 정책 권장

## 6. Key Diagnostic Features

### Per-Frame Statistics
각 Frame의 Row, Pixel, WC, Packet 및 오류 통계를 저장해 Frame 단위 수신 정상 여부를 판단한다.

### Error Context Capture
오류 발생 시 Error Code와 함께 DT, VC, WC, Frame Count, Line Count 및 Lane 정보를 저장해 FW의 원인 분석을 돕는다.

### PHY Quality Monitoring
Lane별 HS Activity 및 SoT 오류 통계를 통해 특정 Lane의 수신 문제와 PHY 신호 품질 변화를 추적한다.

## 7. Study References

### Specifications
- MIPI Alliance CSI-2 Specification
- MIPI Alliance D-PHY Specification

### FPGA IP Documentation
- AMD MIPI CSI-2 Receiver Subsystem Product Guide (PG232)
- Intel MIPI CSI-2 FPGA IP User Guide

### Related Research Topics
- MIPI D-PHY Receiver and Auto-Skew Calibration
- On-Chip Monitoring and Hardware Observability
- Hardware Error Detection and Recovery
- Serial-Link Error Monitoring
- FIFO Overflow/Underflow Detection
- Built-In Self-Test (BIST) and Hardware Diagnostics

## 8. Design Goal

Status Register를 단순한 오류 플래그 집합이 아니라, 아래 세 가지 기능을 갖춘 **RX Diagnostic System**으로 구성한다.

1. **Per-Frame Statistics** – 프레임별 영상 수신 상태 분석
2. **Error Context Capture** – 오류 발생 당시 Packet 및 내부 상태 저장
3. **PHY Quality Monitoring** – PHY 및 Lane별 수신 품질 추적

이를 통해 FW가 영상 이상 발생 시 D-PHY, Protocol, Pixel Stream 중 어느 계층에서 문제가 발생했는지 빠르게 좁힐 수 있도록 한다.

## 9. csi2_rx_monitor 정리 기록

### 오류 정보
- 첫 오류만 있던 정보에 마지막 오류를 추가했다. 마지막 오류는 종류와 위치만 두고, 헤더/CRC까지 남기는 캡처는 비용(VC당 레지스터 한 벌) 대비 효용이 낮아 넣지 않았다. 필요하면 다음 프레임에서 그 라인을 지정해 캡처한다.
- 오류 종류별 카운터는 두지 않는다. 목적이 BER이므로 비트 오류 합계와 수신 바이트 수(링크 전체, STRB 기준)로 충분하다.

### 번호 체계
- 위치 정보를 패킷 번호에서 라인 번호로 바꿨다. FS 뒤 첫 long packet이 0이고 long packet마다 +1, short packet은 다음에 올 라인 번호를 받는다. FW가 "몇 번째 라인"으로 지정하고 해석하기 쉽게 하기 위함이다.
- 지정 캡처는 long packet만 대상으로 하고, 그 라인 직전 short(보통 LS)를 함께 남긴다.

### 라인 수 기준
- 라인 수를 구간과 대상에 따라 나눴다: 블랭킹 포함 전체(FE~FE), 프레임 안(FS~FE), 프레임 안 영상 라인(IMG_DT 일치).
- IMG_DT와 다른 DT(같은 VC로 섞인 UD 등)는 pkt_ctrl에서 E_DT_DIFF로 버려지므로 영상 라인 수에 들어가지 않는다.

### 유효성 표시
- 캡처 여부를 VALID 비트 대신 무효값(-1)으로 표시한다. 정상 값과 겹치지 않는 값만 쓰고, 겹칠 수 있는 값(LP_F, LP_WORD_CNT)은 캡처 라인 번호가 -1인지로 판단한다.

### ISP 출력 라인 수
- TRUNC / 묶음 drop으로 ISP까지 가지 못한 라인을 보기 위해 ISP HLOCK 수를 센다.
- 입력 쪽 값과 같은 프레임끼리 비교되도록 VLOCK이 아니라 SRC_VC의 FE 기준으로 마감한다 (VLOCK 기준이면 FW가 FE 직후 읽을 때 한 프레임 어긋난다). 묶음 모드는 묶음 마지막 VC 기준.
- bypass 모드에서만 의미가 있다. free-run은 HLOCK / DE가 자체 주기로 매 라인 나와 오류가 있어도 개수가 변하지 않는다.
- 다른 모듈 로직은 바꾸지 않고 monitor 안에서 처리했다 (top은 연결만).

### 하지 않기로 한 것
- Frame Period / FPS: FW에서 처리.
- Lane별 오류 수: ERR_PHY sticky와 링크 오류 합계로 충분.
- 오류 라인 수: 오류 위치(첫 / 마지막)로 범위 파악.
- Frame Total WC, Frame Pixel Count, ECC/CRC 개별 카운트: 기존 값으로 대체.

### RTL 구조
- generate를 역할별로 나눴다: 라인 번호 / 이벤트 / 링크 품질 / 개수 / 오류 / 캡처 / ISP. 판정 신호는 이벤트 층에 모으고 각 블록은 이벤트만 받는다.
- 정리 전후를 랜덤 입력 비교 시뮬레이션으로 출력이 같음을 확인했다. 정리 과정에서 선언 전 사용(xcelium 컴파일 오류)도 해결했다.

### 남은 과제
- 같은 VC로 섞여 오는 UD(PDAF 등) 처리 방식 결정 (오류 끄기 / UD 캡처 / VC당 두 번째 DT).
- 블랭킹(FE~FS) 중 short 오류는 이전 프레임 기준 번호로 기록될 수 있다 (필요 시 FS~FE로 제한).
- ISP HLOCK 마감 여유(FE 뒤 8 clock)와 전체 동작은 SIM_RX_TOP 회귀로 확인 필요.
