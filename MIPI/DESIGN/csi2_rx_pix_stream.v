//*************************************************************************************************
// File Name        : csi2_rx_pix_stream.v
// Date Created     : 2026.11.16
// Author           : <YounCheol Seo>
// Description      : CSI-2 RX pixel stream. unpack 출력을 VC 0~3 별 라인 메모리에 버퍼링하고 VC 별 video interface 를 만든다
//                  : write: 최대 8px/clk 입력을 DT 별로 192b 워드에 패킹해 (워드 경계를 넘친 픽셀은 다음 워드) 라인 메모리 (VC 별 256 x 192b, ping-pong 2 뱅크) 에 쓴다
//                  :        워드 구성 RAW8/UD 24px, RAW10/12 16px, RAW14/16/YUV422_8 12px, RAW20/24/YUV422_10 8px
//                  : read : 라인 쓰기가 끝나면 1px/clk 로 PIX_VSYNC / HSYNC / DE [n], PIX_TYPEn / DATAn 을 낸다
//                  :        라인 픽셀 수는 CFG_VCn_IMG_WIDTH, 워드당 픽셀 수 / 비트폭은 PIX_DT 로 정한다
//                  :        read 는 WIDTH px 에서 끝난다 (WC 가 더 긴 라인도 WIDTH px 만, 짧은 라인은 쓴 마지막 워드까지)
//                  : CFG_VC_SYNC_MODE 0 = VC 별 독립 출력, 1 = VC0/1 을 VC1 PIX_EOP 에 동시 출력, 2 = VC0/1/2 를 VC2 PIX_EOP 에 동시 출력, 3 = VC0~3 을 VC3 PIX_EOP 에 동시 출력
//                  : ERR_PIX_OVERRUN[n] : VC n 이 read 중인데 그 VC 의 뱅크 전환 / read 시작 (묶음 모드는 묶음 마지막 VC 의 PIX_EOP) 이 옴
//                  :                 = read 가 write 를 못 따라감. 1 clock 펄스. free-run 은 프레임 첫 EOP 를 뺀다 (vblank 반복 read 와 겹침)
//                  : ERR_LINE_OVF[n] : VC n 라인의 마지막 write 워드 주소가 CFG_PIX_BUF_MODE 의 그 VC 라인 메모리 용량 이상 = 앞 워드를 덮어씀.
//                  :                   PIX_EOP 다음 clock 에 1 clock 펄스. 용량: 0~3 = VC0 256 x (MODE + 1), 그 외 VC 256 / 4~7 = VC0, VC2 512
//                  :                   주소 최댓값 (1023) 을 넘는 write 는 carry (r_wr_ovf) 로 따로 기억해 MODE 3 (VC0 1024 워드) 도 잡는다
//                  : 묶음 drop (CFG_VC_SYNC_MODE 1~3) : 한 행의 묶음 VC 라인 중 하나라도 끝까지 안 오면 (잘림 / 패킷 손실) 그 행의 묶음 전체를 출력하지 않는다
//                  :   묶음 앞 VC 라인 완료 표시 (r_rd_valid): 그 VC PIX_EOP 에 1, 묶음 VC 잘림 / 묶음 마지막 VC 의 PIX_EOP / EV_FS 에 0
//                  :   묶음 마지막 VC PIX_EOP 에 묶음 앞 VC 가 모두 완료일 때만 read 시작 (w_eop_vc_m). drop 행은 뱅크 / VSYNC / ERR_PIX_OVERRUN 변화 없음
//                  :   묶음 VC 잘림은 LINE_ERR_VALID & ERR_TRUNC (잘린 영상 라인, PH 의 VC) 로 본다. 영상 아닌 패킷 / 묶음 밖 VC 의 잘림은 무시
//                  : PIX_VSYNC[n] (bypass) : CFG_VSYNC_GEN_MODE[n] 으로 기준을 고른다 (기존 Sdes VSYNC_ALN 대응. 첫 HLOCK 맞춤은 isp_out CFG_VLOCK_POS)
//                  :   0 : EV_FS 를 기억했다가 그 VC 의 프레임 첫 출력 라인 read 시작에 낸다 (w_first_eop. HSYNC 1 clock 앞, vblank 없어도 앞 프레임 DE 와 안 겹침)
//                  :   1 : EV_FS 2 clock 뒤 (r_ev_fs -> r_pix_vsync). 출력 라인 유무 / 앞 프레임 read 와 상관없이 FS 마다 낸다 (기존 Sdes VSYNC_ALN = 0 과 같음)
//                  :       묶음 모드 (CFG_VC_SYNC_MODE 1 / 2) 도 VC 마다 자기 EV_FS (복사 없음, 기존 Sdes 채널별 VLOCK 과 같음)
//                  : PIX_FRM_ST[n] : PIX_VSYNC[n] 1 clock 앞 (조합). H_DLY 는 다음 clock 부터 본다 -> 이 clock 에 바꾼 H_DLY 가 첫 라인부터 적용
//                  :   CFG_VSYNC_GEN_MODE 0 이면 앞 프레임 read 끝난 뒤, 1 이면 앞 프레임 read 중일 수 있다 (Caution)
//                  : CFG_PIX_BUF_MODE : 라인 메모리 LINE_MEM0~3 (VC 별 256 워드) 를 VC0 (mode 4 는 VC0 / VC2) 에 이어 붙여 긴 라인을 받는다
//                  :   0 : VC0 -> LINE_MEM0,          VC1 -> LINE_MEM1, VC2 -> LINE_MEM2, VC3 -> LINE_MEM3 (VC 마다 256 워드)
//                  :   1 : VC0 -> LINE_MEM0+1 (512),                    VC2 -> LINE_MEM2, VC3 -> LINE_MEM3
//                  :   2 : VC0 -> LINE_MEM0+1+2 (768),                                    VC3 -> LINE_MEM3
//                  :   3 : VC0 -> LINE_MEM0+1+2+3 (1024)
//                  :   4 : VC0 -> LINE_MEM0+1 (512),                    VC2 -> LINE_MEM2+3 (512)   (5~7 은 4 와 같음, [2] 만 본다)
//                  :   w_buf_vc[m] : LINE_MEM m 에 할당된 VC. 0~3 = (m <= MODE) ? VC0 : VCm, 4 = {m[1], 0} (VC0 / VC0 / VC2 / VC2)
//                  :   w_wr_sel / w_rd_sel[m] : 할당 VC 의 write / read 주소 상위 비트가 LINE_MEM m 을 가리키는지 (전용 메모리는 항상 1)
//                  :     0~3 : 주소 [9:8] == m (VC0 에 할당된 LINE_MEM 만 비교)
//                  :     4   : 주소 [8]   == m[0] (LINE_MEM0/1 은 VC0 주소, LINE_MEM2/3 은 VC2 주소)
//                  :   w_wr_req / w_rd_req[m] = 할당 VC 의 write / read 요청 & w_wr_sel / w_rd_sel[m]. 주소 mux 는 할당 VC 의 read 주소
//                  :   read 데이터 (w_rd_data_s) 는 1 clock 늦은 registered 주소로 고른다 (메모리 read latency 1 clock)
//                  :     0~3 : VC0 = LINE_MEM[r_rd_addr[0][9:8]], VCn = LINE_MEM n
//                  :     4   : VC0 = LINE_MEM[{0, r_rd_addr[0][8]}], VC2 = LINE_MEM[{1, r_rd_addr[2][8]}]
//                  :   merge 된 LINE_MEM 의 뱅크 (r_odd) 는 할당 VC (VC0 / VC2) 의 PIX_EOP 에 같이 바뀐다
//                  : Free-run (CFG_FR_BYPASS[n] = 0) : 입력과 상관없이 자체 카운터로 일정한 주기의 PIX_HSYNC / PIX_VSYNC 를 만든다 (기존 Sdes mipi_rx_ch SYNC_BYS = 0 대체)
//                  :   설정 (VC 별, CFG_VCn_FR_*) : HTOTAL / VTOTAL = 출력 주기, VBP = PIX_VSYNC와 line0 간격(Vertial Back Porch), HPHASE = 정렬 위상. 정렬 요청 CFG_FR_ALGN_REQ
//                  :   [주기] r_hcnt : clock 마다 +1, HTOTAL + 1 다음 0 -> 이때 hsync (w_algn_rd_set) -> PIX_HSYNC 간격 = HTOTAL + 2 clock
//                  :          r_vcnt : hsync 마다 +1, VTOTAL 다음 0   -> 이때 vsync (w_algn_vsync)  -> PIX_VSYNC 간격 = VTOTAL + 1 라인
//                  :          HTOTAL / VTOTAL 값은 기존 Sdes HTWO / VTWO 와 같다 (주기 - 2 / 주기 - 1)
//                  :   [출력] 매 hsync 에 PIX_HSYNC + read 시작 (매 라인 DE). 입력이 없어도 (vblank / 센서 정지 / 라인 손실) 계속 나간다
//                  :          새 라인이 없으면 마지막으로 write 끝난 라인을 다시 낸다. 영상 라인은 V ROI 로 고른다
//                  :   [정렬] 카운터는 free-run 이라 센서와 위상이 안 맞는다. CFG_FR_ALGN_REQ 는 한 번 (one-shot), CFG_FR_ALGN_AUTO[n] = 1 은 프레임마다 맞춘다
//                  :          CFG_FR_ALGN_REQ 펄스 -> arm (r_algn_req, 리셋 0) -> 다음 프레임 첫 라인 EOP (w_first_eop, 늦춘 이벤트라 PIX_EOP 다음 clock) 에
//                  :          카운터 로드, arm 해제. 이 clock 에 들어온 ALGN_REQ 는 버려진다 (arm clear 우선)
//                  :          cf) CFG_VSYNC_GEN_MODE[n] = 1 이면 첫 라인 EOP 대신 다음 EV_FS.
//                  :            r_hcnt = HTOTAL + 1 - HPHASE : 정렬 clock 뒤 HPHASE + 1 clock (= PIX_EOP 뒤 HPHASE + 2) 에 첫 hsync -> 센서 line0 read
//                  :            r_vcnt = VBP - 1             : line0 이 VSYNC 뒤 VBP 번째 라인이 된다 (VBP = 0 이면 line0 hsync 에 바로 VSYNC)
//                  :            r_lcnt = VBP                 : V ROI 라인 번호도 line0 = VBP 로 맞춘다
//                  :          free-run 의 PIX_VSYNC 는 CFG_VSYNC_GEN_MODE 와 상관없이 카운터 (r_vcnt) 로 나온다. CFG_VSYNC_GEN_MODE 는 정렬 기준 (첫 EOP / EV_FS) 만 바꾸고
//                  :          정렬 뒤 PIX_HSYNC / PIX_VSYNC 위치는 HPHASE (정렬 clock -> 첫 hsync) / VBP (VSYNC -> line0 라인 수) 로 정한다
//                  :          정렬 clock 에 진행 중인 read 는 끊는다. 정렬 순간에만 PIX_HSYNC / PIX_VSYNC 간격이 한 번 어긋난다
//                  :          한 번 맞춘 뒤에는 센서와 주기 차이 (drift) 가 쌓인다 -> ALGN_AUTO = 1 또는 FW 가 주기적으로 ALGN_REQ
//                  :   [HPHASE / VBP] 하는 일이 다르다
//                  :     HPHASE : 정렬 위상 = 정렬 clock -> hsync 거리 (clock). 출력 모양과는 무관, ping-pong 뱅크가 안전한 곳에 hsync 를 두는 값
//                  :              작으면 (EOP 바로 뒤) EOP 가 조금만 늦어도 앞 라인 반복, 크면 (다음 EOP 바로 앞) read 중 뱅크 전환 (OVERRUN) -> 가운데 권장
//                  :              기존 Sdes HRPOS (HLOCK -> read 시작 위치) 와 다르다. 그 역할은 H_DLY (ISP_VCn_ACT_DLY) 가 한다
//                  :     VBP    : 출력 모양 = PIX_VSYNC -> line0 라인 수. 기존 Sdes VRPOS 와 같은 의미. 라인 버퍼 추가 없이 VSYNC 위치만 앞당긴다
//                  :              정렬 프레임은 VSYNC 시점이 이미 지나서 line0 앞에 VSYNC 가 없다 (VBP > 0). 다음 프레임부터 VSYNC -> VBP 라인 -> line0
//                  :              예) VBP = 2     PIX_VSYNC  |‾|
//                  :                              PIX_HSYNC  |‾|  |‾|  |‾|  |‾| ...
//                  :                              데이터      -    -   L0   L1  ...   (- = 앞 라인 반복, 의미 없음)
//                  :   [묶음 모드] CFG_VC_SYNC_MODE 1 ~ 3 : 묶음 마지막 VC 의 hsync / vsync 를 앞 VC 에 복사 (w_algn_rd_set / w_algn_vsync)
//                  : ROI (CFG_ROI_*, csi2_rx_isp_cfg 가 shadow 에서 만든 경계) : PIX_DE 는 H [HSTART, HEND) px 만. read 는 min (WIDTH, HEND) px 에서 끝난다
//                  :   HSTART 앞 px 는 읽고 DE 만 막는다 (HSYNC -> 첫 DE = H_DLY + 1 + HSTART). HSYNC / VSYNC 는 ROI 와 무관하게 모두 나간다
//                  :   V : 라인 번호 (PIX_VSYNC 뒤 첫 라인 = 0) 가 [VST, VED) 밖이면 PIX_HRPOS_M / PIX_HACTO 없음. ROI_SKIP[n] = 1 이면 read / DE 도 없음
//                  : 앞선 신호 (DCP 용. DE 를 기다리지 않고 H 카운터로 만든다. PIX_HSYNC = 0, 출력은 카운터 다음 clock)
//                  :   PIX_HRPOS_M : [MARK_ST, MARK_END). PIX_HACTO : HACT_ST 부터 min (WIDTH, HEND) - HSTART clock (= 그 라인의 DE 수)
//                  :   라인당 한 번만 낸다. WC 가 WIDTH 보다 짧은 라인과 도중에 끊긴 라인은 PIX_HACTO 가 DE 보다 길다
//
// Pipeline delay   : 라인 write 완료 (그 VC 의 PIX_EOP) -> read 시작 대기 -> PIX_HSYNC[n] 3 clock, 첫 PIX_DE[n] 4 + H_DLY clock, 마지막 PIX_DE[n] NPX + 3 + H_DLY clock
//                  : 라인 이벤트 (PIX_EOP / EV_FS / 묶음 TRUNC) 는 1 clock 늦춰 처리 (EOP 다음 clock 에 마지막 부분 워드 write)
//                  : CFG_VCn_H_DLY : PIX_HSYNC[n] -> 첫 PIX_DE[n] 사이에 넣는 clock 수 (DE = 0). 0 이면 HSYNC 다음 clock 에 DE
//                  : MODE 0 : 대기 없음. VCn PIX_EOP -> PIX_HSYNC[n] 3 clock
//                  : MODE 1 : VC1 은 대기 없음. VC0 은 VC1 PIX_EOP 까지 대기 (VC1 라인 write 시간 + 간격) -> PIX_HSYNC[0] = 대기 + 3 clock
//                  : MODE 2 : VC2 는 대기 없음. VC1 은 VC2 PIX_EOP 까지 (VC2 라인), VC0 은 VC2 PIX_EOP 까지 (VC1 + VC2 라인) 대기
//                  : MODE 3 : VC3 은 대기 없음. VC0~2 는 VC3 PIX_EOP 까지 대기
//                  : 묶음 VC 의 HSYNC / DE 는 같은 clock 에 시작. 위반 PIX_EOP -> ERR_PIX_OVERRUN 1 clock
//                  : PIX_VSYNC[n] (bypass) : CFG_VSYNC_GEN_MODE 0 = 그 프레임 첫 출력 라인의 PIX_HSYNC[n] 1 clock 앞 (EV_FS 시점과 무관), 1 = EV_FS 2 clock 뒤 (PIX_FRM_ST 1 clock 뒤)
//                  : Free-run : hsync -> PIX_VSYNC[n] 1 clock (vsync 인 hsync), PIX_HSYNC[n] 2 clock, 첫 PIX_DE[n] 3 + H_DLY clock
//                  :            정렬 : 프레임 첫 라인 PIX_EOP -> 첫 hsync HPHASE + 2 clock -> PIX_HSYNC[n] HPHASE + 4 clock (VBP = 0 이면 PIX_VSYNC[n] HPHASE + 3)
// Caution          : CLK = pixel clk 단일 클럭.
//                  : 같은 VC 의 PIX_EOP 간격 >= 라인 픽셀 수 + H_DLY + 3 clock (묶음 모드는 묶음 마지막 VC 기준, 묶음 VC 중 최대)
//                  : 어기면 ERR_PIX_OVERRUN 를 낸다. 복구는 하지 않는다 (read 중인 뱅크가 바뀌어 출력이 깨지고, 새 라인 read 시작은 무시된다)
//                  : PIX_EOP 는 보통 라인 마지막 유효 beat (PIX_STRB != 0) 와 같은 clock. beat 당 픽셀 수는 DT 별 unpack 패턴을 따른다
//                  : WC 가 pixel group 배수가 아니면 마지막 워드로 픽셀을 못 채워 PIX_STRB = 0 인 PIX_EOP 가 올 수 있다
//                  :   (pkt_ctrl E_WC_DIFF 라인). 이때도 PIX_EOP 로 write 상태 (addr / ptr) 를 초기화한다. 남은 부분 워드는 쓰지 않는다
//                  : ERR_TRUNC (pkt_dec, 잘린 패킷 = PIX_EOP 없음. 영상 아닌 패킷 포함) 는 1 clock 늦춰 write 상태를 초기화한다. 잘린 라인은 출력하지 않는다
//                  :   (마지막 beat 1 clock 전 ~ 다음 라인 SOP 2 clock 전 사이에 온다고 가정: pkt_ctrl / unpack 2 clock 지연)
//                  : LINE_ERR_VALID 는 영상 라인 끝마다 (정상 / CRC / TRUNC 모두) 1 clock, 늦춘 ERR_TRUNC 와 같은 clock 이어야 한다 (pkt_ctrl 출력)
//                  :   CRC 오류 라인은 EOP 까지 온 라인이라 그대로 출력한다 (묶음 drop 아님)
//                  : 잘린 라인 / 묶음 drop 판정에 PIX_VC / PIX_DT 는 쓰지 않는다 (영상 아닌 패킷 / 0px 잘림에서는 직전 영상 라인 값)
//                  : 묶음 모드는 묶음 앞 VC 의 라인 길이 / DT 는 read 중 갱신되므로 라인마다 같아야 한다
//                  : PIX_TYPEn 은 출력 레지스터 없이 PIX_EOP 2 clock 뒤에 바뀐다 (HSYNC 보다 1 clock 앞섬)
//                  : CFG_VC_SYNC_MODE / CFG_VCn_IMG_WIDTH / CFG_VCn_H_DLY 은 프레임 사이에서만 바꾼다. 묶음 VC 는 H_DLY 를 같게 둔다 (DE 동시 시작)
//                  : CFG_VSYNC_GEN_MODE 0 : VCn 출력 라인이 없는 프레임 (라인이 모두 잘림 / drop) 은 PIX_VSYNC[n] 을 내지 않는다 (출력 라인이 있는 프레임에만 VSYNC)
//                  :                        같은 VC 의 PIX_EOP 간격이 최소면 PIX_VSYNC[n] 이 앞 프레임 마지막 PIX_DE[n] 바로 다음 clock 에 올 수 있다
//                  : CFG_VSYNC_GEN_MODE 1 : 출력 라인이 없는 프레임도 EV_FS 마다 PIX_VSYNC[n] 을 낸다
//                  :                        vblank 가 짧아 EV_FS 가 앞 프레임 마지막 라인 read 중에 오면 PIX_VSYNC / PIX_FRM_ST 가 그 라인 DE 구간에 나온다 (막지 않음, 기존 Sdes 와 같음)
//                  :                        -> isp_out shadow 갱신 / 라인 카운터 리셋이 라인 중간에 일어난다. vblank >= 라인 read 시간 (NPX + H_DLY + 3) 이면 안 겹침
//                  : CFG_VSYNC_GEN_MODE 는 프레임 사이에서만 바꾼다
//                  : PIX_SOP / PIX_VALID / EV_FE 는 사용하지 않는다
//                  : 라인 워드 수 (CFG_VCn_IMG_WIDTH / 워드당 픽셀 수) <= 그 VC 의 라인 메모리
//                  :   CFG_PIX_BUF_MODE 0~3 : VC0 = 256 x (CFG_PIX_BUF_MODE + 1), 그 외 VC = 256 워드 / 4 : VC0, VC2 = 512 워드
//                  :   라인 최대 px   MERGE 0 (256)   1, 4 (512)   2 (768)   3 (1024)
//                  :   RAW8 / UD          6144        12288     18432     24576
//                  :   RAW10 / 12         4096         8192     12288     16384
//                  :   RAW14 / 16 / YUV422_8
//                  :                      3072         6144      9216     12288
//                  :   RAW20 / 24 / YUV422_10
//                  :                      2048         4096      6144      8192
//                  :   넘으면 앞 워드를 덮어쓴다 -> ERR_LINE_OVF
//                  : CFG_PIX_BUF_MODE = N (1~3) 이면 VC1 ~ VCN, 4 이면 VC1 / VC3 은 쓸 수 없다 (그 VC 라인이 오면 할당 VC 의 라인 메모리가 깨진다)
//                  : CFG_PIX_BUF_MODE 1~4 는 CFG_VC_SYNC_MODE 1 ~ 3 (VC1 필요) 과 같이 못 쓴다
//                  : CFG_PIX_BUF_MODE 는 센서 정지 중에 바꾸고 바꾼 뒤 리셋한다 (merge 되는 LINE_MEM 의 뱅크 r_odd 위상이 할당 VC 와 어긋날 수 있다)
//                  : Free-run 설정 조건
//                  :   HTOTAL = 센서 평균 라인 주기 - 2 (clock), VTOTAL = 센서 프레임 라인 수 - 1 (vblank 포함). 예) 1080p 2200 x 1125 -> HTOTAL 2198, VTOTAL 1124
//                  :   HTOTAL >= NPX + H_DLY + 1 (read 가 다음 hsync 전에 끝나야 한다. 아니면 다음 hsync 의 read 무시, DE 없는 PIX_HSYNC). HTOTAL <= 2^ALGN_HW - 2
//                  :   HPHASE : 0 ~ HTOTAL + 1 (넘으면 로드값 wrap). 권장 (HTOTAL - NPX - H_DLY) / 2 (앞 / 뒤 여유가 같아 drift 방향과 무관하게 가장 오래 버팀)
//                  :            D + J < HPHASE < HTOTAL - NPX - H_DLY - D - J (D: 정렬 뒤 쌓인 drift, J: PIX_EOP 지터). 벗어나면 앞 라인 반복 / OVERRUN
//                  :            CFG_VSYNC_GEN_MODE 1 (EV_FS 정렬) 이면 위 값에 F (EV_FS -> 첫 라인 PIX_EOP clock, 센서 고정값) 를 더한다. HTOTAL + 1 을 넘으면 HTOTAL + 2 를 빼고 VBP 로 맞춘다
//                  :            F 가 센서 모드 / 설정에 따라 바뀌면 HPHASE 를 다시 정한다
//                  :   VBP : 0 ~ VTOTAL
//                  :   CFG_FR_BYPASS / HTOTAL / VTOTAL / HPHASE / VBP 는 센서 정지 중에 바꾸거나, 바꾼 뒤 ALGN_REQ
//                  :   묶음 VC 는 HTOTAL / VTOTAL / HPHASE / VBP / ALGN_AUTO 를 같게 둔다
//                  :   ALGN_AUTO = 1 이면 VBP >= 1 (0 이면 drift 로 PIX_VSYNC 가 두 번 나올 수 있다). 프레임 안 drift 는 HPHASE 여유로 흡수한다
//                  :   ALGN_AUTO = 1, CFG_VSYNC_GEN_MODE = 1 이면 EV_FS 마다 진행 중인 read 가 끊긴다 -> 앞 프레임 마지막 라인 read 가 EV_FS 전에 끝나야 한다
//                  :   vblank 반복 라인은 V ROI (ISP_VCn_ROI_VEN / ROI_ACT_MASK) 로 막는다
//*************************************************************************************************

module csi2_rx_pix_stream #(
    parameter                      DT_MAX       = 6'h37            ,
    parameter                      VC_N         = 4                , // 4 고정
    parameter                      PIXEL_DW_O   = 24               ,
    parameter                      IN_PX        = 8                , // beat 당 최대 입력 픽셀 (data_unpack D_W/8)
    parameter                      PIXEL_DW_I   = PIXEL_DW_O * IN_PX, // 1px당 24b, 빈 비트는 0으로 패딩
    parameter                      WC_WIDTH     = 16               ,
    parameter                      HDLY_WIDTH   = 14               ,
    parameter                      ALGN_VW      = 16               , // align vertical width of free-run sync generator
    parameter                      ALGN_HW      = 16                 // align horizontal width of free-run sync generator
)(
    input                          CLK                             ,
    input                          RSTN                            ,
    input  [1:0]                   CFG_VC_SYNC_MODE                , // PIXEL STREAM MODE (CSR, quasi-static) cf) (0) default general, (1) 2line: VC0/1 ← VC1 EOP, (2) 3line: VC0/1/2 ← VC2 EOP, (3) 4line: VC0~3 ← VC3 EOP
    input  [VC_N-1:0]              CFG_VSYNC_GEN_MODE              , // VSYNC 기준 (CSR, quasi-static). bypass: (0) EV_FS hold 후 첫 라인 read 시작에 VSYNC, (1) EV_FS 2 clock 뒤 VSYNC / free-run: 정렬 (0) 첫 라인 EOP, (1) EV_FS
    input  [2:0]                   CFG_PIX_BUF_MODE                , // PIXEL STREAM LINE MEMORY MERGE MODE (CSR, quasi-static) (0) VC0~3 (1) VC0, VC2~3 (2) VC0, VC3 (3) V0 (4) VC0, VC2
    input  [ALGN_HW-1:0]           CFG_VC0_IMG_WIDTH               , // Pixel number per line of VC0 (CSR, quasi-static)
    input  [ALGN_HW-1:0]           CFG_VC1_IMG_WIDTH               , // Pixel number per line of VC1 (CSR, quasi-static)
    input  [ALGN_HW-1:0]           CFG_VC2_IMG_WIDTH               , // Pixel number per line of VC2 (CSR, quasi-static)
    input  [ALGN_HW-1:0]           CFG_VC3_IMG_WIDTH               , // Pixel number per line of VC3 (CSR, quasi-static)
    input  [HDLY_WIDTH-1:0]        CFG_VC0_H_DLY                   , // HSYNC0 -> 첫 DE0 추가 clock (csi2_rx_isp_cfg, quasi-static)
    input  [HDLY_WIDTH-1:0]        CFG_VC1_H_DLY                   ,
    input  [HDLY_WIDTH-1:0]        CFG_VC2_H_DLY                   ,
    input  [HDLY_WIDTH-1:0]        CFG_VC3_H_DLY                   ,
    input  [14*VC_N-1:0]           CFG_ROI_HSTART                  , // H ROI 시작 px. ROI_* 는 csi2_rx_isp_cfg shadow (PIX_FRM_ST 다음 clock 부터 새 값), [w*n +: w] = VC n
    input  [15*VC_N-1:0]           CFG_ROI_HEND                    , // H ROI 끝 px + 1 (15'h7FFF = 라인 끝까지)
    input  [13*VC_N-1:0]           CFG_ROI_VST                     , // V 창 첫 라인 번호
    input  [14*VC_N-1:0]           CFG_ROI_VED                     , // V 창 마지막 라인 번호 + 1
    input  [VC_N-1:0]              CFG_ROI_V0                      , // 라인 0 이 V 창 안 (프레임 첫 라인은 새 VST / VED 비교를 기다릴 수 없다)
    input  [VC_N-1:0]              CFG_ROI_SKIP                    , // 1: V 창 밖 라인은 read / DE 없음
    input  [16*VC_N-1:0]           CFG_MARK_ST                     , // PIX_HRPOS_M 창 [MARK_ST, MARK_END) (csi2_rx_isp_cfg shadow, 아래 HACT_* 도). 16'hFFFF = 안 냄
    input  [16*VC_N-1:0]           CFG_MARK_END                    ,
    input  [16*VC_N-1:0]           CFG_HACT_ST                     , // PIX_HACTO 창 시작. 16'hFFFF = 안 냄
    input  [16*VC_N-1:0]           CFG_HACT_OFS                    , // PIX_HACTO 창 끝 = HACT_OFS + min (WIDTH, HEND) (HACT_ST - HSTART)
    input  [VC_N-1:0]              CFG_FR_BYPASS                   , // (1): PIX_EOP 기준 sync (0): free-run 카운터 sync (CSR, quasi-static)
    input  [ALGN_VW-1:0]           CFG_VC0_FR_VTOTAL               , // free-run PIX_VSYNC 간격 - 1 (라인, Sdes VTWO 와 같은 값) (CSR, quasi-static)
    input  [ALGN_VW-1:0]           CFG_VC1_FR_VTOTAL               ,
    input  [ALGN_VW-1:0]           CFG_VC2_FR_VTOTAL               ,
    input  [ALGN_VW-1:0]           CFG_VC3_FR_VTOTAL               ,
    input  [ALGN_HW-1:0]           CFG_VC0_FR_HTOTAL               , // free-run PIX_HSYNC 간격 - 2 (clock, Sdes HTWO 와 같은 값) (CSR, quasi-static)
    input  [ALGN_HW-1:0]           CFG_VC1_FR_HTOTAL               ,
    input  [ALGN_HW-1:0]           CFG_VC2_FR_HTOTAL               ,
    input  [ALGN_HW-1:0]           CFG_VC3_FR_HTOTAL               ,
    input  [ALGN_VW-1:0]           CFG_VC0_FR_VBP                  , // free-run PIX_VSYNC -> line0 라인 수 (0 = line0 HSYNC 에 VSYNC) (CSR, quasi-static)
    input  [ALGN_VW-1:0]           CFG_VC1_FR_VBP                  ,
    input  [ALGN_VW-1:0]           CFG_VC2_FR_VBP                  ,
    input  [ALGN_VW-1:0]           CFG_VC3_FR_VBP                  ,
    input  [ALGN_HW-1:0]           CFG_VC0_FR_HPHASE               , // free-run 정렬 위상: 프레임 첫 PIX_EOP (VSYNC_GEN_MODE 1: EV_FS) -> 첫 hsync (clock). 출력 모양 무관 (CSR, quasi-static)
    input  [ALGN_HW-1:0]           CFG_VC1_FR_HPHASE               , // **권장: (HTOTAL - NPX - H_DLY) / 2 (앞 / 뒤 여유가 같아 drift 방향과 무관하게 가장 오래 버팀)**
    input  [ALGN_HW-1:0]           CFG_VC2_FR_HPHASE               ,
    input  [ALGN_HW-1:0]           CFG_VC3_FR_HPHASE               ,
    input  [VC_N-1:0]              CFG_FR_ALGN_REQ                 , // free-run 정렬 요청 (CSR SC, PCLK 1 clock 펄스). 다음 프레임 첫 PIX_EOP (VSYNC_GEN_MODE 1: EV_FS) 에서 정렬
    input  [VC_N-1:0]              CFG_FR_ALGN_AUTO                , // 1: 프레임마다 정렬 (시점은 ALGN_REQ 와 같음) (CSR, quasi-static)
    input  [VC_N-1:0]              EV_FS                           ,
    input  [VC_N-1:0]              EV_FE                           ,
    input                          PIX_SOP                         , // write 시작 -> 라인의 첫번째 픽셀과 같이 pulse가 안되는 경우도 존재.
    input                          PIX_EOP                         , // read 시작  -> hsync up
    input  [VC_N-1:0]              LINE_ERR_VALID                  , // VC 별 영상 라인 끝마다 1 clock (정상 / CRC / TRUNC 모두). ERR_TRUNC 와 같이 써서 잘린 영상 라인 VC (묶음 drop)
    input                          ERR_TRUNC                       , // pkt_dec 패킷 잘림 (PIX_EOP 없이 끝난 패킷, 영상 아닌 패킷 포함) -> write 상태 초기화
    input  [$clog2(VC_N)-1:0]      PIX_VC                          ,
    input  [$clog2(DT_MAX)-1:0]    PIX_DT                          ,
    input                          PIX_VALID                       , // STRB가 0인데 VALID가 1일 수 있음.
    input  [IN_PX-1:0]             PIX_STRB                        , // 하위부터 연속
    input  [PIXEL_DW_I-1:0]        PIX_DATA                        ,
    output [VC_N-1:0]              PIX_VSYNC                       ,
    output [VC_N-1:0]              PIX_HSYNC                       ,
    output [VC_N-1:0]              PIX_DE                          ,
    output [$clog2(DT_MAX)-1:0]    PIX_TYPE0                       ,
    output [PIXEL_DW_O-1:0]        PIX_DATA0                       ,
    output [$clog2(DT_MAX)-1:0]    PIX_TYPE1                       ,
    output [PIXEL_DW_O-1:0]        PIX_DATA1                       ,
    output [$clog2(DT_MAX)-1:0]    PIX_TYPE2                       ,
    output [PIXEL_DW_O-1:0]        PIX_DATA2                       ,
    output [$clog2(DT_MAX)-1:0]    PIX_TYPE3                       ,
    output [PIXEL_DW_O-1:0]        PIX_DATA3                       ,
    output [VC_N-1:0]              PIX_FRM_ST                      , // 프레임 시작 (PIX_VSYNC[n] 1 clock 앞, 조합). csi2_rx_isp_cfg 설정 갱신
    output [VC_N-1:0]              PIX_HRPOS_M                     , // 라인 마커 (V 창 안 라인만)
    output [VC_N-1:0]              PIX_HACTO                       , // PIX_DE 보다 앞서는 같은 길이의 신호 (V 창 안 라인만)
    output [VC_N-1:0]              ERR_PIX_OVERRUN                 , // read가 아직 끝나지 않았는데 eop가 발생하는 경우
    output [VC_N-1:0]              ERR_LINE_OVF                      // 라인 메모리가 전체 라인 데이터를 모두 write하지 못하고 덮어써지는 경우 (eop에 발생)
);

//=================================================================================================
// localparam
//=================================================================================================

    // Data Type
    localparam  [5:0]   DT_YUV422_8     = 6'h1E; // 16b/px
    localparam  [5:0]   DT_YUV422_10    = 6'h1F; // 20b/px {Y10, C10}
    localparam  [5:0]   DT_RAW24        = 6'h27;
    localparam  [5:0]   DT_RAW8         = 6'h2A;
    localparam  [5:0]   DT_RAW10        = 6'h2B;
    localparam  [5:0]   DT_RAW12        = 6'h2C;
    localparam  [5:0]   DT_RAW14        = 6'h2D;
    localparam  [5:0]   DT_RAW16        = 6'h2E;
    localparam  [5:0]   DT_RAW20        = 6'h2F;
//    localparam  [5:0]   DT_UD1~8          = 6'h30 ~ 6'h37;

    // Bit Width
    localparam          MAX_PIX_NUM     = 8; // max pixel num per word -> worst case RAW24
    localparam          ACC_WIDTH       = PIXEL_DW_O * MAX_PIX_NUM; // max bit/pix=RAW24 -> 8x -> 24*8 -> 192b
    localparam          MEM_DEPTH       = 256;
    localparam          ADDR_WIDTH      = $clog2(MEM_DEPTH*VC_N); // cf) max word: 512 (4K RAW24)
    localparam          MAX_DT_WIDTH    = $clog2(DT_MAX);
    localparam          MAX_PIXEL_WIDTH = $clog2(PIXEL_DW_O);
    localparam          PIX_PTR_WIDTH   = $clog2(ACC_WIDTH / MAX_PIX_NUM);
    localparam          VC_SYNC_MODE_W  = 2; // [1:0] CFG_VC_SYNC_MODE
    localparam          PX_MODE_CASES   = 1 << VC_SYNC_MODE_W;

//=================================================================================================
// etc
//=================================================================================================

    reg  [WC_WIDTH-1:0]        w_pixel_num          [0:VC_N-1]; // 라인당, 픽셀 개수
    reg  [MAX_DT_WIDTH-1:0]    r_pix_dt [0:VC_N-1]; // 직전 버스트 data type 저장
    reg  [WC_WIDTH-1:0]        r_pxn    [0:VC_N-1]; // 직전 버스트 라인 픽셀 수 저장
    wire [WC_WIDTH*VC_N-1:0]   w_cfg_img_width = {CFG_VC3_IMG_WIDTH, CFG_VC2_IMG_WIDTH, CFG_VC1_IMG_WIDTH, CFG_VC0_IMG_WIDTH};
    // 라인 이벤트 (EOP / FS / 묶음 TRUNC) 는 1 clock 늦춰 본다: EOP 다음 clock 의 마지막 부분 워드 write 가 뱅크 전환 전에 끝나게
    reg  r_err_trunc;
    reg  [VC_N-1:0]            r_eop_vc, r_ev_fs, r_trunc_vc;
    reg  [$clog2(VC_N)-1:0]    r_ev_vc;
    reg  [MAX_DT_WIDTH-1:0]    r_ev_dt;
    reg  [$clog2(24)-1:0]      w_bw, r_ev_bw;        // 입력 DT 비트폭 / at EOP
    reg  [PIX_PTR_WIDTH-1:0]   w_npw, r_ev_npw;      // 워드당 픽셀 수 / at EOP
    reg  [$clog2(24)-1:0]      r_pix_bw  [0:VC_N-1]; // 라인 메모리 워드당 픽셀 비트폭
    reg  [PIX_PTR_WIDTH-1:0]   r_pix_npw [0:VC_N-1]; // 라인 메모리 워드당 픽셀 수
    reg  [PIX_PTR_WIDTH-1:0]   r_last_px [0:VC_N-1]; // 마지막 워드 픽셀 수 저장
    wire [VC_N-1:0]            w_eop_vc    = r_eop_vc; // VC별 EOP (1 clock 늦춤)
    wire [VC_N-1:0]            w_trunc_vc  = r_trunc_vc; // CFG_VC_SYNC_MODE(1~3)에서 영상이 아닌 패킷의 TRUNC에 대한 보호 장치 -> 묶음 drop은 영상 라인 VC로만 판단
    wire [VC_N-1:0]            w_grp       = (CFG_VC_SYNC_MODE == 2'd1) ? 4'b0011 : (CFG_VC_SYNC_MODE == 2'd2) ? 4'b0111 : (CFG_VC_SYNC_MODE == 2'd3) ? 4'b1111 : 4'b0000; // group for DOL
    wire [VC_N-1:0]            w_grp_front = w_grp & (w_grp >> 1); // group front or mid VC
    wire [VC_N-1:0]            w_grp_last  = w_grp & ~w_grp_front; // group last VC
    wire                       w_grp_clr   = (|((w_eop_vc | r_ev_fs) & w_grp_last)) | (|(w_trunc_vc & w_grp));
    reg  [VC_N-1:0]            r_rd_valid; // about CFG_VC_SYNC_MODE + TRUNC error
    wire [VC_N-1:0]            w_rd_valid  = w_grp_clr ? {VC_N{1'd0}} : r_rd_valid | (w_eop_vc & w_grp_front);
    wire [VC_N-1:0]            w_eop_vc_m [0:PX_MODE_CASES-1];
    assign w_eop_vc_m[0] =  w_eop_vc;                                                                // 일반
    assign w_eop_vc_m[1] = {w_eop_vc[3:2], {2{w_eop_vc[1]}} & {2{r_rd_valid[0]}}};                   // 2line: VC0/1 ← VC1 EOP    r_rd_valid 조건 추가 -> valid하지 않으면 read X
    assign w_eop_vc_m[2] = {w_eop_vc[3],   {3{w_eop_vc[2]}} & {3{r_rd_valid[0] & r_rd_valid[1]}}};   // 3line: VC0/1/2 ← VC2 EOP  r_rd_valid 조건 추가 -> valid하지 않으면 read X
    assign w_eop_vc_m[3] = {4{w_eop_vc[3]}} & {4{&r_rd_valid[2:0]}};                                 // 4line: VC0~3 ← VC3 EOP
    reg  [VC_N-1:0]            r_fs, w_fs; // EV_FS save -> when eop, return low
    reg  [VC_N-1:0]            r_first, w_first; // about first line for vsync update about CFG_VC_SYNC_MODE 1~3

    integer li, lj, lk, ll, lm, ln; // for loop idx

    // n % ppw (ppw = 24/16/12/8): 2^k 는 bit slice, 3*2^k 는 mod-3 + bit slice (가변 제수 나눗셈기 대신)
    function [PIX_PTR_WIDTH-1:0] f_last_pixel;
        input [WC_WIDTH-1:0]      n;
        input [PIX_PTR_WIDTH-1:0] ppw;
        reg   [WC_WIDTH-1:0]      q, r;
        begin
            q = ((ppw == 24) ? (n >> 3) : (n >> 2)) % 3;
            case (ppw)
                24      : r = {q[WC_WIDTH-4:0], n[2:0]};
                12      : r = {q[WC_WIDTH-3:0], n[1:0]};
                16      : r = {{(WC_WIDTH-4){1'b0}}, n[3:0]};
                default : r = {{(WC_WIDTH-3){1'b0}}, n[2:0]};
            endcase
            f_last_pixel = r[PIX_PTR_WIDTH-1:0];
        end
    endfunction

    always @(posedge CLK or negedge RSTN) begin
        if (!RSTN) begin
            r_err_trunc <= 1'd0;
            r_eop_vc    <= {VC_N{1'd0}};
            r_ev_fs     <= {VC_N{1'd0}};
            r_trunc_vc  <= {VC_N{1'd0}};
            r_ev_vc     <= {$clog2(VC_N){1'd0}};
            r_ev_dt     <= {MAX_DT_WIDTH{1'd0}};
            r_ev_bw     <= {$clog2(24){1'd0}};
            r_ev_npw    <= {PIX_PTR_WIDTH{1'd0}};
            for (li = 0; li < VC_N; li = li + 1) begin
                r_rd_valid[li] <= 1'd0;
                r_fs[li]       <= 1'd0;
                r_first[li]    <= 1'd0;
                r_pxn[li]      <= {WC_WIDTH{1'd0}};
                r_pix_dt[li]   <= {MAX_DT_WIDTH{1'd0}};
                r_pix_bw[li]   <= {$clog2(24){1'd0}};
                r_pix_npw[li]  <= {PIX_PTR_WIDTH{1'd0}};
                r_last_px[li]  <= {PIX_PTR_WIDTH{1'd0}};
            end
        end else begin
            r_err_trunc <= ERR_TRUNC;
            r_eop_vc    <= {{(VC_N-1){1'd0}}, PIX_EOP} << PIX_VC;
            r_ev_fs     <= EV_FS;
            r_trunc_vc  <= LINE_ERR_VALID & {VC_N{r_err_trunc}};
            if (PIX_EOP) begin
                r_ev_vc  <= PIX_VC;
                r_ev_dt  <= PIX_DT;
                r_ev_bw  <= w_bw;
                r_ev_npw <= w_npw;
            end
            for (li = 0; li < VC_N; li = li + 1) begin
                r_rd_valid[li] <= w_rd_valid[li];
                r_fs[li]       <= w_fs[li];
                r_first[li]    <= w_first[li];
                if (w_eop_vc[li]) begin // write 끝난 라인 DT 저장 -> read 참조용
                    r_pxn[li]     <= w_cfg_img_width[WC_WIDTH*r_ev_vc+:WC_WIDTH];
                    r_pix_dt[li]  <= r_ev_dt;
                    r_pix_bw[li]  <= r_ev_bw;
                    r_pix_npw[li] <= r_ev_npw;
                    r_last_px[li] <= f_last_pixel(w_cfg_img_width[WC_WIDTH*r_ev_vc+:WC_WIDTH], r_ev_npw); // 해당 VC의 마지막 워드 픽셀 수 저장
                end
            end
        end
    end

    always @(*) begin
        for (lj = 0; lj < VC_N; lj = lj + 1) begin
            w_pixel_num[lj]       = r_pxn[lj];
            w_fs[lj]              = r_ev_fs[lj] ? 1'd1 : w_eop_vc[lj] ? 1'd0 : r_fs[lj];
            w_first[lj]           = w_eop_vc_m[CFG_VC_SYNC_MODE][lj] ? 1'd0 : (r_fs[lj] & ~w_fs[lj]) | r_first[lj];
        end
    end

//=================================================================================================
// Write Domain
//   입력 픽셀 (최대 IN_PX) 을 DT 비트폭으로 압축해 누적 워드의 r_cnt 자리부터 붙인다. 워드 (npw 픽셀) 가 차면 write, 넘친 픽셀은 다음 워드로
//   PIX_EOP 에 남은 부분 워드는 다음 clock 에 write (r_pend). 그 clock 의 새 라인 첫 beat (최대 4 px < npw) 는 write 가 없다
//=================================================================================================

    reg  [7:0]               w_wb;          // 워드에 쓰는 비트 = npw * bw
    reg  [ACC_WIDTH-1:0]     w_pk;          // 압축 입력: 픽셀 i = [bw*i +: bw]
    reg  [3:0]               w_n;           // 입력 픽셀 수
    reg  [ACC_WIDTH-1:0]     r_acc;         // 누적 워드 (하위부터)
    reg  [PIX_PTR_WIDTH-1:0] r_cnt;         // 누적 픽셀 수
    reg  [9:0]               r_sh;          // 누적 워드 shift size = bw * cnt
    reg                      r_pend;        // 이 clock 에 앞 라인 마지막 부분 워드 (r_acc) write
    reg  [$clog2(VC_N)-1:0]  r_pend_vc;
    reg  [ADDR_WIDTH-1:0]    r_wr_addr, r_max_nxt, r_max_addr [0:VC_N-1]; // line memory write address, 라인 마지막 워드 주소
    integer                  pi;

    always @(*) begin
        case (PIX_DT)
            DT_RAW10              : begin w_bw = 5'd10; w_npw = 5'd16; w_wb = 8'd160; end
            DT_RAW12              : begin w_bw = 5'd12; w_npw = 5'd16; w_wb = 8'd192; end
            DT_RAW14              : begin w_bw = 5'd14; w_npw = 5'd12; w_wb = 8'd168; end
            DT_RAW16, DT_YUV422_8 : begin w_bw = 5'd16; w_npw = 5'd12; w_wb = 8'd192; end
            DT_RAW20, DT_YUV422_10: begin w_bw = 5'd20; w_npw = 5'd8;  w_wb = 8'd160; end
            DT_RAW24              : begin w_bw = 5'd24; w_npw = 5'd8;  w_wb = 8'd192; end
            default               : begin w_bw = 5'd8;  w_npw = 5'd24; w_wb = 8'd192; end // RAW8, UD
        endcase
        w_pk = {ACC_WIDTH{1'd0}};
        w_n  = 4'd0;
        for (pi = 0; pi < IN_PX; pi = pi + 1) begin
            if (PIX_STRB[pi]) begin
                w_n = w_n + 4'd1;
                case (w_bw)
                    5'd10  : w_pk[10*pi +: 10] = PIX_DATA[PIXEL_DW_O*pi +: 10];
                    5'd12  : w_pk[12*pi +: 12] = PIX_DATA[PIXEL_DW_O*pi +: 12];
                    5'd14  : w_pk[14*pi +: 14] = PIX_DATA[PIXEL_DW_O*pi +: 14];
                    5'd16  : w_pk[16*pi +: 16] = PIX_DATA[PIXEL_DW_O*pi +: 16];
                    5'd20  : w_pk[20*pi +: 20] = PIX_DATA[PIXEL_DW_O*pi +: 20];
                    5'd24  : w_pk[24*pi +: 24] = PIX_DATA[PIXEL_DW_O*pi +: 24];
                    default: w_pk[ 8*pi +:  8] = PIX_DATA[PIXEL_DW_O*pi +:  8];
                endcase
            end
        end
    end

    wire                       w_beat      = |PIX_STRB;
    wire [ACC_WIDTH-1:0]       w_base_acc  = r_pend ? {ACC_WIDTH{1'd0}} : r_acc;        // r_pend: 새 라인은 빈 워드에서
    wire [PIX_PTR_WIDTH-1:0]   w_base_cnt  = r_pend ? {PIX_PTR_WIDTH{1'd0}} : r_cnt;
    wire [ADDR_WIDTH-1:0]      w_base_addr = r_pend ? {ADDR_WIDTH{1'd0}} : r_wr_addr;
    wire [9:0]                 w_sh        = r_pend ? 10'd0 : r_sh;
    wire [9:0]                 w_bwn       = ({10{w_n[0]}} & {5'd0, w_bw}) + ({10{w_n[1]}} & {4'd0, w_bw, 1'd0}) + ({10{w_n[2]}} & {3'd0, w_bw, 2'd0}) + ({10{w_n[3]}} & {2'd0, w_bw, 3'd0}); // bw * n (n = 0~8): 곱셈기 대신 shift + 덧셈
    wire [9:0]                 w_sh_add    = w_sh + w_bwn;
    wire [9:0]                 w_sh_sub    = w_sh_add - {2'd0, w_wb};
    wire [2*ACC_WIDTH-1:0]     w_sft       = {{ACC_WIDTH{1'd0}}, w_pk} << w_sh;
    wire [ACC_WIDTH-1:0]       w_cur       = w_base_acc | w_sft[ACC_WIDTH-1:0];
    wire [PIX_PTR_WIDTH:0]     w_tot       = w_base_cnt + {{(PIX_PTR_WIDTH-4){1'd0}}, w_n};
    wire                       w_full      = w_beat & (w_tot >= {1'd0, w_npw});         // 워드 참 -> write
    wire [PIX_PTR_WIDTH:0]     w_left      = w_full ? (w_tot - {1'd0, w_npw}) : w_tot;  // 다음 워드로 가는 픽셀 수
    wire [ACC_WIDTH-1:0]       w_word      = w_cur & ~({ACC_WIDTH{1'd1}} << w_wb);
    wire                       w_wr_en     = w_full | r_pend;
    wire [ACC_WIDTH-1:0]       w_wr_data   = r_pend ? r_acc : w_word;
    wire [$clog2(VC_N)-1:0]    w_wr_vc     = r_pend ? r_pend_vc : PIX_VC;

    wire [ACC_WIDTH-1:0]       w_ovf       = (w_wb == 8'd160) ? w_sft[160 +: ACC_WIDTH] :
                                             (w_wb == 8'd168) ? w_sft[168 +: ACC_WIDTH] : w_sft[192 +: ACC_WIDTH];
    wire                       w_eop_pend  = PIX_EOP & (w_left != {(PIX_PTR_WIDTH+1){1'd0}});  // 마지막 부분 워드 -> 다음 clock write
    wire                       w_line_end  = r_err_trunc | (PIX_EOP & ~w_eop_pend);
    reg                        r_wr_ovf, r_ovf_nxt;
    wire                       w_wr_ovf    = w_full & (&w_base_addr); // r_wr_addr > {ADDR_WIDTH{1'd1}}

    always @(posedge CLK or negedge RSTN) begin
        if (!RSTN) begin
            r_acc     <= {ACC_WIDTH{1'd0}};
            r_cnt     <= {PIX_PTR_WIDTH{1'd0}};
            r_sh      <= {10{1'd0}};
            r_pend    <= 1'd0;
            r_pend_vc <= {$clog2(VC_N){1'd0}};
            r_wr_addr <= {ADDR_WIDTH{1'd0}};
            r_max_nxt <= {ADDR_WIDTH{1'd0}};
            r_wr_ovf  <= 1'd0;
            r_ovf_nxt <= 1'd0;
            for (lk = 0; lk < VC_N; lk = lk + 1) r_max_addr[lk] <= {ADDR_WIDTH{1'd0}};
        end else begin
            if (w_line_end) begin
                r_acc <= {ACC_WIDTH{1'd0}};
                r_cnt <= {PIX_PTR_WIDTH{1'd0}};
                r_sh  <= {10{1'd0}};
            end else if (w_beat | PIX_EOP | r_pend) begin
                r_acc <= w_full ? w_ovf : w_cur;
                r_cnt <= w_left[PIX_PTR_WIDTH-1:0];
                r_sh  <= w_full ? w_sh_sub : w_sh_add;
            end
            r_pend    <= w_eop_pend & ~r_err_trunc;
            r_wr_addr <= w_line_end ? {ADDR_WIDTH{1'd0}} : (w_base_addr + {{(ADDR_WIDTH-1){1'd0}}, w_full});
            r_wr_ovf  <= w_line_end ? 1'd0 : ((r_wr_ovf & ~r_pend) | w_wr_ovf);
            if (PIX_EOP) begin
                r_pend_vc <= PIX_VC;
                r_max_nxt <= w_base_addr + {{(ADDR_WIDTH-1){1'd0}}, w_full & w_eop_pend}  // 마지막 write 주소
                           - {{(ADDR_WIDTH-1){1'd0}}, ~w_full & ~w_eop_pend & (w_base_addr != {ADDR_WIDTH{1'd0}})}; // 빈 EOP (앞 워드가 이미 참): 앞 주소
                r_ovf_nxt <= (r_wr_ovf & ~r_pend) | (w_eop_pend & w_wr_ovf);
            end
            if (|w_eop_vc) r_max_addr[r_ev_vc] <= r_max_nxt;
        end
    end

    // synopsys translate_off
    always @(posedge CLK) if (RSTN & r_pend & w_full)
        $display("%m, @%0t: Error: pending write and full word in the same clock", $time);
    // synopsys translate_on

    always @(posedge CLK) if (RSTN & w_beat & (w_sh != w_bw * w_base_cnt))
        $display("%m, @%0t: Error: w_sh %0d != bw*cnt %0d", $time, w_sh, w_bw * w_base_cnt);

//=================================================================================================
// Read Domain
//=================================================================================================

    reg  [VC_N-1:0]             r_rd_en, w_rd_en, r_rd_en_d, w_rd_set;
    reg  [PIX_PTR_WIDTH-1:0]    r_rd_ptr  [0:VC_N-1], w_rd_ptr  [0:VC_N-1]; // pointer from word
    reg  [ADDR_WIDTH-1:0]       r_rd_addr [0:VC_N-1], w_rd_addr [0:VC_N-1]; // read address from line memory
    reg  [WC_WIDTH-1:0]         r_rd_cnt  [0:VC_N-1], w_rd_cnt  [0:VC_N-1]; // 이 라인에서 읽은 픽셀 수 (WIDTH 에서 read 종료)
    wire [ACC_WIDTH-1:0]        w_rd_data [0:VC_N-1];
    wire [VC_N-1:0]             w_rd_on = r_rd_en | r_rd_en_d | w_rd_set;
    reg  [HDLY_WIDTH-1:0]       r_hdly_cnt [0:VC_N-1], w_hdly_cnt [0:VC_N-1]; // HSYNC -> DE 대기 clock
    wire [HDLY_WIDTH*VC_N-1:0]  w_hdly = {CFG_VC3_H_DLY, CFG_VC2_H_DLY, CFG_VC1_H_DLY, CFG_VC0_H_DLY};
    reg  [VC_N-1:0]             w_hdly_done; // 대기 끝 -> 다음 clock 부터 DE
    reg  [ALGN_HW*VC_N-1:0]     r_hcnt, w_hcnt; // free-run H / V 카운터 (FR_BYPASS = 0 일 때만 갱신)
    reg  [ALGN_VW*VC_N-1:0]     r_vcnt, w_vcnt;
    wire [ALGN_HW*VC_N-1:0]     w_cfg_fr_htotal = {CFG_VC3_FR_HTOTAL + {{(ALGN_HW-1){1'd0}}, 1'd1}, CFG_VC2_FR_HTOTAL + {{(ALGN_HW-1){1'd0}}, 1'd1}, CFG_VC1_FR_HTOTAL + {{(ALGN_HW-1){1'd0}}, 1'd1}, CFG_VC0_FR_HTOTAL + {{(ALGN_HW-1){1'd0}}, 1'd1}}; // + 1 -> HTOTAL 은 기존 Sdes HTWO 와 같은 값 (PIX_HSYNC 간격 - 2)
    wire [ALGN_VW*VC_N-1:0]     w_cfg_fr_vtotal = {CFG_VC3_FR_VTOTAL, CFG_VC2_FR_VTOTAL, CFG_VC1_FR_VTOTAL, CFG_VC0_FR_VTOTAL};
    wire [ALGN_HW*VC_N-1:0]     w_cfg_fr_hphase = {CFG_VC3_FR_HPHASE, CFG_VC2_FR_HPHASE, CFG_VC1_FR_HPHASE, CFG_VC0_FR_HPHASE};
    wire [ALGN_VW*VC_N-1:0]     w_cfg_fr_vbp    = {CFG_VC3_FR_VBP, CFG_VC2_FR_VBP, CFG_VC1_FR_VBP, CFG_VC0_FR_VBP};
    reg  [VC_N-1:0]             w_algn_rd_set_m; // free-run read 시작 신호
    wire [VC_N-1:0]             w_algn_rd_set [0:PX_MODE_CASES-1];
    assign w_algn_rd_set[0] = w_algn_rd_set_m;
    assign w_algn_rd_set[1] = {w_algn_rd_set_m[3:2], {2{w_algn_rd_set_m[1]}}};
    assign w_algn_rd_set[2] = {w_algn_rd_set_m[3],   {3{w_algn_rd_set_m[2]}}};
    assign w_algn_rd_set[3] = {4{w_algn_rd_set_m[3]}};
    reg  [VC_N-1:0]             w_algn_vsync_m;
    wire [VC_N-1:0]             w_algn_vsync [0:PX_MODE_CASES-1];
    assign w_algn_vsync[0] = w_algn_vsync_m;
    assign w_algn_vsync[1] = {w_algn_vsync_m[3:2], {2{w_algn_vsync_m[1]}}};
    assign w_algn_vsync[2] = {w_algn_vsync_m[3],   {3{w_algn_vsync_m[2]}}};
    assign w_algn_vsync[3] = {4{w_algn_vsync_m[3]}};
    wire [VC_N-1:0]             w_first_eop = (w_eop_vc_m[CFG_VC_SYNC_MODE] & ((r_fs & ~w_fs) | r_first));
    reg  [VC_N-1:0]             r_algn_req; // CFG_FR_ALGN_REQ sticky until align
    wire [VC_N-1:0]             w_algn = (r_algn_req | CFG_FR_ALGN_AUTO) & ((CFG_VSYNC_GEN_MODE & r_ev_fs) | (~CFG_VSYNC_GEN_MODE & w_first_eop)); // ALGN_REQ / ALGN_AUTO 정렬 상태 (1) 정렬 (0) 대기
    reg  [VC_N-1:0]             r_algn_hsync; // 1clk dly용
    reg  [$clog2(ACC_WIDTH)-1:0] r_bit_pos [0:VC_N-1], w_bit_pos  [0:VC_N-1]; // max: 184

    //  ROI: 라인 시작 (w_ln_st) 에 r_lcnt = 그 라인 번호 + 1 = 다음 라인 번호. 다음 라인의 V 비교는 미리 해 두고 (r_vnx), 프레임 첫 라인은 CFG_ROI_V0 을 본다
    reg  [WC_WIDTH-1:0]         r_rd_end [0:VC_N-1];    // read 끝 px = min (WIDTH, HEND)
    reg  [12:0]                 r_lcnt   [0:VC_N-1];
    reg  [VC_N-1:0]             r_vnx, r_vact, r_line0;
    wire [VC_N-1:0]             w_fr_sync = w_algn_rd_set[CFG_VC_SYNC_MODE];
    wire [VC_N-1:0]             w_ln0     = (CFG_FR_BYPASS & w_first_eop) | (~CFG_FR_BYPASS & w_algn_vsync[CFG_VC_SYNC_MODE]); // 라인 번호 0 위치. bypass 는 CFG_VSYNC_GEN_MODE 와 무관
    wire [VC_N-1:0]             w_ln_st   = (CFG_FR_BYPASS & w_rd_set & ~(r_rd_en & r_rd_en_d)) | (~CFG_FR_BYPASS & w_fr_sync);
    wire [VC_N-1:0]             w_vact    = (r_line0 & CFG_ROI_V0) | (~r_line0 & r_vact);
    wire [VC_N-1:0]             w_skip    = CFG_ROI_SKIP & ~w_vact;     // r_rd_en 첫 clock 부터 유효
    genvar gr;
    generate
        for (gr = 0; gr < VC_N; gr = gr + 1) begin : gen_roi
            wire [WC_WIDTH-1:0] w_hend = {{(WC_WIDTH-15){1'd0}}, CFG_ROI_HEND[15*gr+:15]};
            always @(posedge CLK or negedge RSTN) begin
                if (!RSTN) begin
                    r_rd_end[gr] <= {WC_WIDTH{1'd0}};
                    r_lcnt[gr]   <= 13'd0;
                    r_vnx[gr]    <= 1'd0;
                    r_vact[gr]   <= 1'd0;
                    r_line0[gr]  <= 1'd0;
                end else begin
                    r_rd_end[gr] <= (w_hend < w_pixel_num[gr]) ? w_hend : w_pixel_num[gr];
                    r_vnx[gr]    <= (r_lcnt[gr] >= CFG_ROI_VST[13*gr+:13]) & ({1'd0, r_lcnt[gr]} < CFG_ROI_VED[14*gr+:14]);
                    if (~CFG_FR_BYPASS[gr] & w_algn[gr])    r_lcnt[gr] <= w_cfg_fr_vbp[ALGN_VW*gr+:13];
                    else if (w_ln0[gr])                     r_lcnt[gr] <= {12'd0, w_ln_st[gr]};
                    else if (w_ln_st[gr] & ~&r_lcnt[gr])    r_lcnt[gr] <= r_lcnt[gr] + 13'd1;
                    if (w_ln_st[gr]) begin
                        r_vact[gr]  <= r_vnx[gr];
                        r_line0[gr] <= w_ln0[gr];
                    end
                end
            end
            always @(posedge CLK)
                if (RSTN & r_rd_en[gr] & r_rd_en_d[gr] & (r_bit_pos[gr] != r_rd_ptr[gr] * r_pix_bw[gr]))
                    $display("%m, @%0t: Error: VC%0d r_bit_pos %0d != rd_ptr*bw %0d", $time, gr, r_bit_pos[gr], r_rd_ptr[gr] * r_pix_bw[gr]);
        end
    endgenerate

    always @(posedge CLK or negedge RSTN) begin
        if (!RSTN) begin
            for (ll = 0; ll < VC_N; ll = ll + 1) begin
                r_rd_ptr[ll]                <= {PIX_PTR_WIDTH{1'd0}};
                r_rd_cnt[ll]                <= {WC_WIDTH{1'd0}};
                r_rd_addr[ll]               <= {ADDR_WIDTH{1'd0}};
                r_rd_en[ll]                 <= 1'd0;
                r_rd_en_d[ll]               <= 1'd0;
                r_hdly_cnt[ll]              <= {HDLY_WIDTH{1'd0}};
                r_vcnt[ll*ALGN_VW+:ALGN_VW] <= {ALGN_VW{1'd0}};
                r_hcnt[ll*ALGN_HW+:ALGN_HW] <= {ALGN_HW{1'd0}};
                r_algn_req[ll]              <= 1'd0;
                r_algn_hsync[ll]            <= 1'd0;
                r_bit_pos[ll]               <= {($clog2(ACC_WIDTH)){1'd0}};
            end
        end else begin
            for (ll = 0; ll < VC_N; ll = ll + 1) begin
                if (w_rd_on[ll]) begin
                    r_rd_ptr[ll]            <= w_rd_ptr[ll];
                    r_rd_cnt[ll]            <= w_rd_cnt[ll];
                    r_rd_addr[ll]           <= w_rd_addr[ll];
                    r_rd_en[ll]             <= w_rd_en[ll];
                    r_rd_en_d[ll]           <= r_rd_en[ll] & (r_rd_en_d[ll] | (w_hdly_done[ll] & ~w_skip[ll])); // for hsync, H_DLY 대기 뒤 DE
                    r_hdly_cnt[ll]          <= w_hdly_cnt[ll];
                    r_bit_pos[ll]           <= w_bit_pos[ll];
                end
                if (~CFG_FR_BYPASS[ll])  begin
                    r_vcnt[ll*ALGN_VW+:ALGN_VW] <= w_vcnt[ll*ALGN_VW+:ALGN_VW];
                    r_hcnt[ll*ALGN_HW+:ALGN_HW] <= w_hcnt[ll*ALGN_HW+:ALGN_HW];
                    r_algn_req[ll]              <= ~w_algn[ll] & (r_algn_req[ll] | CFG_FR_ALGN_REQ[ll]); // 정렬되면 바로 0으로 초기화 / ALGN_REQ 를 받았는데 정렬되지 않았으면 1 유지
                    r_algn_hsync[ll]            <= w_algn_rd_set[CFG_VC_SYNC_MODE][ll];
                end
            end
        end
    end

    always @(*) begin
        for (lm = 0; lm < VC_N; lm = lm + 1) begin
            w_rd_ptr[lm]       = r_rd_ptr[lm];
            w_rd_cnt[lm]       = r_rd_cnt[lm];
            w_rd_addr[lm]      = r_rd_addr[lm];
            w_rd_en[lm]        = r_rd_en[lm];
            w_hdly_cnt[lm]     = r_hdly_cnt[lm];
            w_hdly_done[lm]    = (r_hdly_cnt[lm] >= w_hdly[HDLY_WIDTH*lm+:HDLY_WIDTH]); // 대기 중 H_DLY 가 줄어도 끝남
            w_rd_set[lm]       = CFG_FR_BYPASS[lm] ? w_eop_vc_m[CFG_VC_SYNC_MODE][lm] : w_algn_rd_set[CFG_VC_SYNC_MODE][lm];

            if (~CFG_FR_BYPASS[lm] & w_algn[lm]) begin // 프레임 벗어난 라인 read x
                w_rd_en[lm]    = 1'd0;
                w_rd_addr[lm]  = {ADDR_WIDTH{1'd0}};
            end else if (r_rd_en[lm] & r_rd_en_d[lm]) begin // read
                w_rd_ptr[lm]   = (r_rd_ptr[lm] < r_pix_npw[lm] - {{(PIX_PTR_WIDTH-1){1'd0}}, 1'd1}) ? (r_rd_ptr[lm] + {{(PIX_PTR_WIDTH-1){1'd0}}, 1'd1}) : {PIX_PTR_WIDTH{1'd0}}; // rd_ptr 증가 or 초기화
                w_rd_addr[lm]  = r_rd_addr[lm] + {{(ADDR_WIDTH-1){1'd0}}, (w_rd_ptr[lm] == {PIX_PTR_WIDTH{1'd0}})}; // 해당 주소를 다 읽었으면 read address 증가
                w_rd_cnt[lm]   = r_rd_cnt[lm] + {{(WC_WIDTH-1){1'd0}}, 1'd1};
                if (((r_rd_addr[lm] == r_max_addr[lm]) && (w_rd_ptr[lm] == r_last_px[lm])) || // write 마지막 주소와 read 주소가 같으면서 rd_ptr와 wc로 계산한 버스트 끝단이 동일한 경우 초기화
                    (w_rd_cnt[lm] >= r_rd_end[lm]))                                                                 // WIDTH (H ROI 면 HEND) px 를 읽었다 (WC 가 긴 라인 / read 중 뱅크 전환 / read 중 WIDTH, DT 가 바뀌어도 끝남)
                    {w_rd_en[lm], w_rd_addr[lm]} = {(1+ADDR_WIDTH){1'd0}}; 
            end else if (w_rd_set[lm]) begin
                w_rd_en[lm]    = 1'd1; // read ready
                w_rd_ptr[lm]   = {PIX_PTR_WIDTH{1'd0}}; // eop rd ptr initialize (read set)
                w_rd_cnt[lm]   = {WC_WIDTH{1'd0}};
                w_hdly_cnt[lm] = {HDLY_WIDTH{1'd0}};
            end else if (r_rd_en[lm] & w_skip[lm]) begin // V 창 밖 라인: HSYNC 만
                w_rd_en[lm]    = 1'd0;
            end else if (r_rd_en[lm] & ~w_hdly_done[lm]) begin // HSYNC -> DE 대기 (첫 워드 read 는 대기 마지막 clock 에만)
                w_hdly_cnt[lm] = r_hdly_cnt[lm] + {{(HDLY_WIDTH-1){1'd0}}, 1'd1};
            end

            // free-run control
            w_algn_rd_set_m[lm] = ~w_algn[lm] & (r_hcnt[ALGN_HW*lm+:ALGN_HW] >= w_cfg_fr_htotal[ALGN_HW*lm+:ALGN_HW]); // hcnt >= htotal & 정렬x
            w_algn_vsync_m[lm]  = w_algn_rd_set_m[lm] & (r_vcnt[ALGN_VW*lm+:ALGN_VW] >= w_cfg_fr_vtotal[ALGN_VW*lm+:ALGN_VW]); // vcnt >= vtotal & read 시작
            if (~CFG_FR_BYPASS[lm] & w_algn[lm]) begin // free-run 모드 & 정렬(ALGN_REQ 발생 & 프레임 첫번째 eop)
                w_hcnt[lm*ALGN_HW+:ALGN_HW] = w_cfg_fr_htotal[lm*ALGN_HW+:ALGN_HW] - w_cfg_fr_hphase[lm*ALGN_HW+:ALGN_HW]; // hcnt <= htotal - hphase
                w_vcnt[lm*ALGN_VW+:ALGN_VW] = w_cfg_fr_vbp[lm*ALGN_VW+:ALGN_VW] - {{(ALGN_VW-1){1'd0}}, 1'd1};//w_cfg_fr_vtotal[lm*ALGN_VW+:ALGN_VW] ; // vcnt <= vbp - 1
            end else if (r_hcnt[lm*ALGN_HW+:ALGN_HW] < w_cfg_fr_htotal[lm*ALGN_HW+:ALGN_HW]) begin // hcnt < htotal
                w_hcnt[lm*ALGN_HW+:ALGN_HW] = r_hcnt[lm*ALGN_HW+:ALGN_HW] + {{(ALGN_HW-1){1'd0}}, 1'd1}; // hcnt = hcnt + 1
                w_vcnt[lm*ALGN_VW+:ALGN_VW] = r_vcnt[lm*ALGN_VW+:ALGN_VW];
            end else begin // hcnt >= htotal
                w_hcnt[lm*ALGN_HW+:ALGN_HW] = {ALGN_HW{1'd0}};
                w_vcnt[lm*ALGN_VW+:ALGN_VW] = (r_vcnt[lm*ALGN_VW+:ALGN_VW] < w_cfg_fr_vtotal[lm*ALGN_VW+:ALGN_VW]) ? r_vcnt[lm*ALGN_VW+:ALGN_VW] + {{(ALGN_VW-1){1'd0}}, 1'd1} : {(ALGN_VW){1'd0}};
            end
        end
    end

//=================================================================================================
// line memory
//=================================================================================================

    wire [VC_N-1:0]         w_cen0, w_cen1, w_wr_req, w_rd_req;
    wire [VC_N-1:0]         w_wr_sel, w_rd_sel; // 같은 VC에 할당된 라인 메모리 중 현재 주소이 상위 비트가 이 메모리를 가리키는지 나타내는 신호
    wire [ADDR_WIDTH-1:0]   w_addr0 [0:VC_N-1], w_addr1 [0:VC_N-1];
    wire [$clog2(VC_N)-1:0] w_buf_vc [0:VC_N-1]; // 라인 메모리에 어떤 VC를 할당할지 결정
    reg  [VC_N-1:0]         r_odd; // 0: bank0 write, bank1 read / 1: bank0 read, bank1 write 
    wire [VC_N-1:0]         w_odd;

    always @(posedge CLK or negedge RSTN) begin
        if (!RSTN) begin
            r_odd <= {VC_N{1'd0}};
        end else begin
            r_odd <= w_odd;
        end
    end

    genvar gl;
    generate
        for (gl = 0; gl < VC_N; gl = gl + 1) begin : gen_line_memory
            assign w_buf_vc[gl] = CFG_PIX_BUF_MODE[2] ? {gl[1], 1'd0} : ((gl[$clog2(VC_N)-1:0] <= CFG_PIX_BUF_MODE[1:0]) ? 0 : gl[$clog2(VC_N)-1:0]);
            // VC0으로 묶는 모드 -> CFG_PIX_BUF_MODE[1:0] 기준으로 조건에 부합하면 VC0으로 할당
            // VC0,VC2로 묶는 모드 -> gl[1]을 기준으로 1이면 VC2로, 0이면 VC0으로 묶기
            assign w_odd[gl]    = w_eop_vc_m[CFG_VC_SYNC_MODE][w_buf_vc[gl]] ? ~r_odd[gl] : r_odd[gl];
            assign w_wr_sel[gl] = CFG_PIX_BUF_MODE[2] ? (r_wr_addr[ADDR_WIDTH-$clog2(VC_N)] == gl[0]) : (w_buf_vc[gl] == 0) ? (r_wr_addr[ADDR_WIDTH-1-:$clog2(VC_N)] == gl[$clog2(VC_N)-1:0]) : 1'd1;
            // if CFG_PIX_BUF_MODE(4), r_wr_addr의 상위 2번째 비트와 gl[0] 비교
            // else, 라인메모리가 vc0에 할당되었다면 r_wr_addr의 상위 2b와 gl비교, vc0에 할당되지 않았다면 1'd1(문제없음)
            assign w_rd_sel[gl] = CFG_PIX_BUF_MODE[2] ? (w_rd_addr[w_buf_vc[gl]][ADDR_WIDTH-$clog2(VC_N)] == gl[0]) : (w_buf_vc[gl] == 0) ? (w_rd_addr[0][ADDR_WIDTH-1-:$clog2(VC_N)] == gl[$clog2(VC_N)-1:0]) : 1'd1;
            // if CFG_PIX_BUF_MODE(4), 라인메모리에 할당된 vc의 r_rd_addr의 상위 2번째 비트와 gl[0] 비교
            // else, 라인메모리가 vc0에 할당되었다면 vc0의 r_wr_addr의 상위 2b와 gl비교, vc0에 할당되지 않았다면 1'd1(문제없음)
            assign w_wr_req[gl] = w_wr_en & (w_wr_vc == w_buf_vc[gl]) & w_wr_sel[gl]; // write 요청 & 라인 메모리에 할당된 vc와 현재 VC가 같은 경우 & 주소 기반 메모리 선택
            assign w_rd_req[gl] = w_rd_en[w_buf_vc[gl]] & ((~r_rd_en_d[w_buf_vc[gl]] & w_hdly_done[w_buf_vc[gl]]) | (w_rd_addr[w_buf_vc[gl]] != r_rd_addr[w_buf_vc[gl]])) & w_rd_sel[gl]; // VC에 할당된 메모리 read 요청 (H_DLY 대기 중엔 마지막 clock 만) & 계속 read하는거 방지 & 주소 기반 메모리 선택
            assign w_cen0[gl]   = ~r_odd[gl] ? ~w_wr_req[gl] : ~w_rd_req[gl]; // active low
            assign w_cen1[gl]   =  r_odd[gl] ? ~w_wr_req[gl] : ~w_rd_req[gl];
            assign w_addr0[gl] = ~r_odd[gl] ? r_wr_addr : w_rd_addr[w_buf_vc[gl]]; // 공유된 메모리에 대해 write/read 주소 포팅 mux
            assign w_addr1[gl] =  r_odd[gl] ? r_wr_addr : w_rd_addr[w_buf_vc[gl]];
            line_mem_256x192_double #(.MEM_DEPTH(MEM_DEPTH), .PIXEL_DW_O(PIXEL_DW_O), .MAX_PIX_NUM(MAX_PIX_NUM)) LINE_MEM ( .Q(w_rd_data[gl]), .CLK(CLK), .CEN0(w_cen0[gl]), .CEN1(w_cen1[gl]), .WEN(r_odd[gl]), .A0(w_addr0[gl][$clog2(MEM_DEPTH)-1:0]), .A1(w_addr1[gl][$clog2(MEM_DEPTH)-1:0]), .D(w_wr_data));
        end
    endgenerate

//=================================================================================================
// Output (Video Interface + ERROR)
//=================================================================================================

    reg  [PIXEL_DW_O*VC_N-1:0] r_pix_data_o;
    reg  [PIXEL_DW_O*VC_N-1:0] w_pix_data_o;
    reg  [VC_N-1:0]            r_pix_vsync, r_pix_hsync, r_pix_de;
    reg  [VC_N-1:0]            w_pix_vsync, w_pix_hsync, w_pix_de;
    reg  [VC_N-1:0]            r_err_overrun; // read가 write를 못 따라가는 경우에 대한 에러 신호 cf) free-run 은 프레임 첫 EOP 제외 (vblank 반복 read 와 겹침)
    wire [VC_N-1:0]            w_err_overrun = w_eop_vc_m[CFG_VC_SYNC_MODE] & r_rd_en & ~(~CFG_FR_BYPASS & w_first_eop);
    wire [ADDR_WIDTH-1:0]      w_cap_last = (CFG_PIX_BUF_MODE == 3'd1) ? ((r_ev_vc == 0) ? 10'd511  : 10'd255) : // 버퍼 모드에 따른 라인 메모리 최대 주소
                                            (CFG_PIX_BUF_MODE == 3'd2) ? ((r_ev_vc == 0) ? 10'd767  : 10'd255) :
                                            (CFG_PIX_BUF_MODE == 3'd3) ? ((r_ev_vc == 0) ? 10'd1023 : 10'd255) :
                                            (CFG_PIX_BUF_MODE[2]     ) ? (~r_ev_vc[0]    ? 10'd511  : 10'd255) : // VC0, VC2
                                                                                                      10'd255; // CFG_PIX_BUF_MODE == 3'd0
    wire                       w_err_line_ovf = r_ovf_nxt | (r_max_nxt > w_cap_last); // 최대 주소 > 1023 or 최대 주소 > w_cap_last

    always @(posedge CLK or negedge RSTN) begin
        if (!RSTN) begin
            r_pix_vsync   <= {VC_N{1'd0}};
            r_pix_hsync   <= {VC_N{1'd0}};
            r_pix_de      <= {VC_N{1'd0}};
            r_pix_data_o  <= {PIXEL_DW_O*VC_N{1'd0}};
            r_err_overrun <= {VC_N{1'd0}};
        end else begin
            r_pix_vsync   <= w_pix_vsync;
            r_pix_hsync   <= w_pix_hsync;
            r_err_overrun <= w_err_overrun; // DE 없는 H_DLY 대기 중 위반도 낸다
            if (|(w_pix_de | r_pix_de)) begin
                r_pix_de     <= w_pix_de;
                r_pix_data_o <= w_pix_data_o;
            end
        end
    end

    // 앞선 신호 (PIX_HRPOS_M / PIX_HACTO)
    reg  [VC_N-1:0]            r_pix_mark, r_pix_hact;
    genvar ge;
    generate
        for (ge = 0; ge < VC_N; ge = ge + 1) begin : gen_early
            reg  [15:0] r_ecnt;         // PIX_HSYNC clock = 0, 포화
            reg  [15:0] r_hact_end;
            reg         r_evact, r_mark_done, r_hact_done;  // done: 라인당 한 번 (프레임 갱신으로 창이 뒤로 가도 앞 라인 카운터로 다시 안 냄)
            wire        w_mark = (r_ecnt >= CFG_MARK_ST[16*ge+:16]) & (r_ecnt < CFG_MARK_END[16*ge+:16]) & r_evact & ~r_mark_done;
            wire        w_hact = (r_ecnt >= CFG_HACT_ST[16*ge+:16]) & (r_ecnt < r_hact_end)              & r_evact & ~r_hact_done;
            always @(posedge CLK or negedge RSTN) begin
                if (!RSTN) begin
                    r_ecnt         <= 16'hFFFF;
                    r_hact_end     <= 16'd0;
                    r_evact        <= 1'd0;
                    r_mark_done    <= 1'd0;
                    r_hact_done    <= 1'd0;
                    r_pix_mark[ge] <= 1'd0;
                    r_pix_hact[ge] <= 1'd0;
                end else begin
                    r_ecnt         <= w_pix_hsync[ge] ? 16'd0 : (r_ecnt + {15'd0, ~&r_ecnt});
                    r_hact_end     <= CFG_HACT_OFS[16*ge+:16] + r_rd_end[ge];
                    if (w_pix_hsync[ge]) r_evact <= w_vact[ge];
                    r_mark_done    <= ~w_pix_hsync[ge] & ~r_pix_hsync[ge] & (r_mark_done | (r_pix_mark[ge] & ~w_mark)); // HSYNC 에 끊긴 펄스는 done 아님
                    r_hact_done    <= ~w_pix_hsync[ge] & ~r_pix_hsync[ge] & (r_hact_done | (r_pix_hact[ge] & ~w_hact));
                    r_pix_mark[ge] <= w_mark;
                    r_pix_hact[ge] <= w_hact;
                end
            end
        end
    endgenerate

    reg  [ACC_WIDTH-1:0]         w_rd_data_s  [0:VC_N-1]; // CFG_PIX_BUF_MODE에 따라 기본 VC마다 할당된 메모리의 rd_data를 선택
    reg  [ACC_WIDTH-1:0]         w_shift      [0:VC_N-1];
    reg  [PIXEL_DW_O-1:0]        w_pix_data_m [0:VC_N-1];

    // <memory read>
    // rd_ptr*px_bw -> bit_pos
    //       |
    // |pppppppp|
    // |pppppppp|
    // |pppppppp| <- rd_addr
    // |pppppppp|
    // |pppppppp|
    always @(*) begin
        for (ln = 0; ln < VC_N; ln = ln + 1) begin
            w_bit_pos[ln]    = w_rd_ptr[ln] * r_pix_bw[ln]; // read 픽셀 위치
            w_rd_data_s[ln]  = CFG_PIX_BUF_MODE[2] ? w_rd_data[{ln[1], r_rd_addr[ln[1]*2][ADDR_WIDTH-$clog2(VC_N)]}] : (ln > 0) ? w_rd_data[ln] : w_rd_data[r_rd_addr[0][ADDR_WIDTH-1-:$clog2(VC_N)]];
            // CFG_PIX_BUF_MODE(4) {VC0(+VC1), VC2(+VC3)}: ln[1]을 보고, VC(0or2)의 read 주소의 상위 비트(할당된 VC의 메모리)를 보고 어떤 메모리에서 read할지 결정
            // CFG_PIX_BUF_MODE(0~3): ln==0 -> read 주소의 상위 2b를 보고 어떤 메모리에서 read할지 선택
            w_shift[ln]      = w_rd_data_s[ln] >> r_bit_pos[ln];
            w_pix_data_m[ln] = w_shift[ln][PIXEL_DW_O-1:0] & ~({PIXEL_DW_O{1'b1}} << r_pix_bw[ln]); // only one pixel (DT bit width)
            w_pix_vsync[ln]  = (CFG_FR_BYPASS[ln] & CFG_VSYNC_GEN_MODE[ln]) ? r_ev_fs[ln] : w_ln0[ln];
            w_pix_hsync[ln]  = CFG_FR_BYPASS[ln] ? (r_rd_en[ln] & ~r_rd_en_d[ln] & (r_hdly_cnt[ln] == {HDLY_WIDTH{1'd0}})) : r_algn_hsync[ln]; // PIX_EOP 다음 클럭 r_rd_en high, H_DLY 대기 뒤 r_rd_en_d high
            w_pix_de[ln]     = r_rd_en[ln] & r_rd_en_d[ln] & (r_rd_cnt[ln] >= {{(WC_WIDTH-14){1'd0}}, CFG_ROI_HSTART[14*ln+:14]});  // PIX_EOP 2 + H_DLY + HSTART clk뒤 data enable
            w_pix_data_o[ln*PIXEL_DW_O+:PIXEL_DW_O] = w_pix_de[ln] ? w_pix_data_m[ln] : {PIXEL_DW_O{1'd0}}; // to remove trash value
        end
    end

    //    EV: (FS)----(EOP)--~--(EOP)--
    // VSYNC:   H L--- --- ---~- --- --
    // HSYNC:   L ---- --H L--~- --H L-
    //    DE:   L ---- --- -H-~L --- -H
    assign PIX_VSYNC                                        = r_pix_vsync;
    assign PIX_FRM_ST                                       = w_pix_vsync;
    assign PIX_HSYNC                                        = r_pix_hsync;
    assign PIX_HRPOS_M                                      = r_pix_mark;
    assign PIX_HACTO                                        = r_pix_hact;
    assign PIX_DE                                           = r_pix_de;
    assign {PIX_DATA3, PIX_DATA2, PIX_DATA1, PIX_DATA0}     = r_pix_data_o;
    assign {PIX_TYPE3, PIX_TYPE2, PIX_TYPE1, PIX_TYPE0}     = {r_pix_dt[3], r_pix_dt[2], r_pix_dt[1], r_pix_dt[0]};
    assign ERR_PIX_OVERRUN                                  = r_err_overrun;
    assign ERR_LINE_OVF                                     = w_eop_vc & {VC_N{w_err_line_ovf}};

endmodule

module line_mem_256x192_double #(
    parameter                         MEM_DEPTH   = 256               ,
    parameter                         PIXEL_DW_O  = 24                ,
    parameter                         MAX_PIX_NUM = 8                 ,
    parameter                         WIDTH = PIXEL_DW_O * MAX_PIX_NUM
) (
    input                             CLK                             ,
    input                             CEN0                            ,
    input                             CEN1                            ,
    input                             WEN                             ,
    input  [$clog2(MEM_DEPTH)-1:0]    A0                              ,
    input  [$clog2(MEM_DEPTH)-1:0]    A1                              ,
    input  [WIDTH-1:0]                D                               ,
    output [WIDTH-1:0]                Q                               
);

    wire [WIDTH-1:0] w_q0, w_q1;

    assign Q = WEN ? w_q0 : w_q1;

    // WEN: read is active high
    // bank0
    spmem_256x64e1  SPMEM_256X64E1_E  ( .Q(w_q0[ 0+: 64]), .CLK(CLK), .CEN( CEN0), .WEN( WEN), .A(A0[7:0]), .D(D[ 0+: 64]));
    spmem_256x128e1 SPMEM_256X128E1_E ( .Q(w_q0[64+:128]), .CLK(CLK), .CEN( CEN0), .WEN( WEN), .A(A0[7:0]), .D(D[64+:128]));

    // bank1
    spmem_256x64e1  SPMEM_256X64E1_O  ( .Q(w_q1[ 0+: 64]), .CLK(CLK), .CEN( CEN1), .WEN( ~WEN), .A(A1[7:0]), .D(D[ 0+: 64]));
    spmem_256x128e1 SPMEM_256X128E1_O ( .Q(w_q1[64+:128]), .CLK(CLK), .CEN( CEN1), .WEN( ~WEN), .A(A1[7:0]), .D(D[64+:128]));
endmodule
