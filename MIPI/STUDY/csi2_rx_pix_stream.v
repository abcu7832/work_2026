//*************************************************************************************************
// File Name        : csi2_rx_pix_stream.v
// Date Created     : 2026.11.16
// Author           : <YounCheol Seo>
// Description      : CSI-2 RX pixel stream. unpack 출력을 VC 0~3 별 라인 메모리에 버퍼링하고 VC 별 video interface 를 만든다
//                  : write: 최대 4px/clk 입력을 DT 별로 192b 워드에 패킹해 라인 메모리 (VC 별 256 x 192b, ping-pong 2 뱅크) 에 쓴다
//                  :        워드 구성 RAW8/UD 24px, RAW10/12 16px, RAW14/16/YUV422_8 12px, RAW20/24/YUV422_10 8px
//                  : read : 라인 쓰기가 끝나면 1px/clk 로 PIX_VSYNCn / HSYNCn / DEn / TYPEn / DATAn 을 낸다
//                  :        라인 픽셀 수는 CFG_VCn_IMG_WIDTH, 워드당 픽셀 수 / 비트폭은 PH_DT 로 정한다
//                  : CFG_VC_SYNC_MODE 0 = VC 별 독립 출력, 1 = VC0/1 을 VC1 PIX_EOP 에 동시 출력, 2 = VC0/1/2 를 VC2 PIX_EOP 에 동시 출력, 3 = 0 과 같음
//                  : ERR_PIX_OVERRUN[n] : VC n 이 read 중인데 그 VC 의 뱅크 전환 / read 시작 (묶음 모드는 묶음 마지막 VC 의 PIX_EOP) 이 옴
//                  :                 = read 가 write 를 못 따라감. 1 clock 펄스
//                  : 묶음 drop (CFG_VC_SYNC_MODE 1/2) : 한 행의 묶음 VC 라인 중 하나라도 끝까지 안 오면 (잘림 / 패킷 손실) 그 행의 묶음 전체를 출력하지 않는다
//                  :   묶음 앞 VC 라인 완료 표시 (r_rd_valid): 그 VC PIX_EOP 에 1, 묶음 VC 잘림 / 묶음 마지막 VC 의 PIX_EOP / EV_FS 에 0
//                  :   묶음 마지막 VC PIX_EOP 에 묶음 앞 VC 가 모두 완료일 때만 read 시작 (w_eop_vc_m). drop 행은 뱅크 / VSYNC / ERR_PIX_OVERRUN 변화 없음
//                  :   묶음 VC 잘림은 LINE_ERR_VALID & ERR_TRUNC (잘린 영상 라인, PH 의 VC) 로 본다. 영상 아닌 패킷 / 묶음 밖 VC 의 잘림은 무시
//                  : PIX_VSYNCn : EV_FS 를 기억했다가 그 VC 의 프레임 첫 출력 라인 read 시작에 낸다 (HSYNC 1 clock 앞, vblank 없어도 앞 프레임 DE 와 안 겹침)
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
//
// Pipeline delay   : 라인 write 완료 (그 VC 의 PIX_EOP) -> read 시작 대기 -> PIX_HSYNCn 2 clock, 첫 PIX_DEn 3 + H_DLY clock, 마지막 PIX_DEn NPX + 2 + H_DLY clock
//                  : CFG_VCn_H_DLY : PIX_HSYNCn -> 첫 PIX_DEn 사이에 넣는 clock 수 (DE = 0). 0 이면 HSYNC 다음 clock 에 DE
//                  : MODE 0 : 대기 없음. VCn PIX_EOP -> PIX_HSYNCn 2 clock
//                  : MODE 1 : VC1 은 대기 없음. VC0 은 VC1 PIX_EOP 까지 대기 (VC1 라인 write 시간 + 간격) -> PIX_HSYNC0 = 대기 + 2 clock
//                  : MODE 2 : VC2 는 대기 없음. VC1 은 VC2 PIX_EOP 까지 (VC2 라인), VC0 은 VC2 PIX_EOP 까지 (VC1 + VC2 라인) 대기
//                  : 묶음 VC 의 HSYNC / DE 는 같은 clock 에 시작. 위반 PIX_EOP -> ERR_PIX_OVERRUN 1 clock
//                  : PIX_VSYNCn 은 그 프레임 첫 출력 라인의 PIX_HSYNCn 1 clock 앞 (EV_FS 시점과 무관)
// Caution          : CLK = pixel clk 단일 클럭.
//                  : 같은 VC 의 PIX_EOP 간격 >= 라인 픽셀 수 + H_DLY + 2 clock (묶음 모드는 묶음 마지막 VC 기준, 묶음 VC 중 최대)
//                  : 어기면 ERR_PIX_OVERRUN 를 낸다. 복구는 하지 않는다 (read 중인 뱅크가 바뀌어 출력이 깨지고, 새 라인 read 시작은 무시된다)
//                  : PIX_EOP 는 보통 라인 마지막 유효 beat (PIX_STRB != 0) 와 같은 clock. beat 당 픽셀 수는 DT 별 unpack 패턴을 따른다
//                  : WC 가 pixel group 배수가 아니면 마지막 워드로 픽셀을 못 채워 PIX_STRB = 0 인 PIX_EOP 가 올 수 있다
//                  :   (pkt_ctrl E_WC_DIFF 라인). 이때도 PIX_EOP 로 write 상태 (addr / ptr) 를 초기화한다. 남은 부분 워드는 쓰지 않는다
//                  : ERR_TRUNC (pkt_dec, 잘린 패킷 = PIX_EOP 없음. 영상 아닌 패킷 포함) 는 1 clock 늦춰 write 상태를 초기화한다. 잘린 라인은 출력하지 않는다
//                  :   (마지막 beat 1 clock 전 ~ 다음 라인 SOP 3 clock 전 사이에 온다고 가정: pkt_ctrl / unpack 2 clock 지연)
//                  : LINE_ERR_VALID 는 영상 라인 끝마다 (정상 / CRC / TRUNC 모두) 1 clock, 늦춘 ERR_TRUNC 와 같은 clock 이어야 한다 (pkt_ctrl 출력)
//                  :   CRC 오류 라인은 EOP 까지 온 라인이라 그대로 출력한다 (묶음 drop 아님)
//                  : 잘린 라인 / 묶음 drop 판정에 VIRTUAL_CHANNEL / PH_DT 는 쓰지 않는다 (영상 아닌 패킷 / 0px 잘림에서는 직전 영상 라인 값)
//                  : 묶음 모드는 묶음 앞 VC 의 라인 길이 / DT 는 read 중 갱신되므로 라인마다 같아야 한다
//                  : PIX_TYPEn 은 출력 레지스터 없이 PIX_EOP 다음 clock 에 바뀐다 (HSYNC 보다 1 clock 앞섬)
//                  : CFG_VC_SYNC_MODE / CFG_VCn_IMG_WIDTH / CFG_VCn_H_DLY 은 프레임 사이에서만 바꾼다. 묶음 VC 는 H_DLY 를 같게 둔다 (DE 동시 시작)
//                  : VCn 출력 라인이 없는 프레임 (라인이 모두 잘림 / drop) 은 PIX_VSYNCn 을 내지 않는다 (출력 라인이 있는 프레임에만 VSYNC)
//                  : 같은 VC 의 PIX_EOP 간격이 최소면 PIX_VSYNCn 이 앞 프레임 마지막 PIX_DEn 바로 다음 clock 에 올 수 있다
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
//                  :   넘으면 앞 워드를 덮어쓴다 (오류 신호 없음)
//                  : CFG_PIX_BUF_MODE = N (1~3) 이면 VC1 ~ VCN, 4 이면 VC1 / VC3 은 쓸 수 없다 (그 VC 라인이 오면 할당 VC 의 라인 메모리가 깨진다)
//                  : CFG_PIX_BUF_MODE 1~4 는 CFG_VC_SYNC_MODE 1 / 2 (VC1 필요) 와 같이 못 쓴다
//                  : CFG_PIX_BUF_MODE 는 센서 정지 중에 바꾸고 바꾼 뒤 리셋한다 (merge 되는 LINE_MEM 의 뱅크 r_odd 위상이 할당 VC 와 어긋날 수 있다)
//*************************************************************************************************

module csi2_rx_pix_stream #(
    parameter                      DT_MAX       = 6'h37            ,
    parameter                      VC_N         = 4                , // 4 고정
    parameter                      PIXEL_DW_O   = 24               ,
    parameter                      PIXEL_DW_I   = PIXEL_DW_O * VC_N, // 1px당 24b, 빈 비트는 0으로 패딩
    parameter                      WC_WIDTH     = 16               ,
    parameter                      HDLY_WIDTH   = 14               ,
    parameter                      ALGN_HW      = 14               , // align horizontal width of free-run sync generator
    parameter                      ALGN_VW      = 14                 // align vertial width of free-run sync generator
)(
    input                          CLK                             ,
    input                          RSTN                            ,
    input  [1:0]                   CFG_VC_SYNC_MODE                , // PIXEL STREAM MODE (CSR, quasi-static) cf) (0) default general, (1) 2line: VC0/1 ← VC1 EOP, (2) 3line: VC0/1/2 ← VC2 EOP
    input  [2:0]                   CFG_PIX_BUF_MODE                , // PIXEL STREAM LINE MEMORY MERGE MODE (CSR, quasi-static) (0) VC0~3 (1) VC0, VC2~3 (2) VC0, VC3 (3) V0 (4) VC0, VC2
    input  [WC_WIDTH-1:0]          CFG_VC0_IMG_WIDTH               , // Pixel number per line of VC0 (CSR, quasi-static)
    input  [WC_WIDTH-1:0]          CFG_VC1_IMG_WIDTH               , // Pixel number per line of VC1 (CSR, quasi-static)
    input  [WC_WIDTH-1:0]          CFG_VC2_IMG_WIDTH               , // Pixel number per line of VC2 (CSR, quasi-static)
    input  [WC_WIDTH-1:0]          CFG_VC3_IMG_WIDTH               , // Pixel number per line of VC3 (CSR, quasi-static)
    input  [HDLY_WIDTH-1:0]        CFG_VC0_H_DLY                   , // HSYNC0 -> 첫 DE0 추가 clock (csi2_rx_isp_out, quasi-static)
    input  [HDLY_WIDTH-1:0]        CFG_VC1_H_DLY                   ,
    input  [HDLY_WIDTH-1:0]        CFG_VC2_H_DLY                   ,
    input  [HDLY_WIDTH-1:0]        CFG_VC3_H_DLY                   ,
    input  [VC_N-1:0]              CFG_SYNC_BYS                    , // (1): SYNC 정렬x (0): SYNC 정렬 모드 (CSR, quasi-static)
    input  [VC_N-1:0]              CFG_SYNC_UP                     , // SYNC_UP from Firmware (CSR, quasi-static)
    input  [ALGN_VW-1:0]           CFG_VC0_VWTO                    , // Vertical Count of VC0 (CSR, quasi-static)
    input  [ALGN_VW-1:0]           CFG_VC1_VWTO                    , // Vertical Count of VC1 (CSR, quasi-static)
    input  [ALGN_VW-1:0]           CFG_VC2_VWTO                    , // Vertical Count of VC2 (CSR, quasi-static)
    input  [ALGN_VW-1:0]           CFG_VC3_VWTO                    , // Vertical Count of VC3 (CSR, quasi-static)
    input  [ALGN_HW-1:0]           CFG_VC0_HWTO                    , // Horizontal Count of VC0 (CSR, quasi-static)
    input  [ALGN_HW-1:0]           CFG_VC1_HWTO                    , // Horizontal Count of VC1 (CSR, quasi-static)
    input  [ALGN_HW-1:0]           CFG_VC2_HWTO                    , // Horizontal Count of VC2 (CSR, quasi-static)
    input  [ALGN_HW-1:0]           CFG_VC3_HWTO                    , // Horizontal Count of VC3 (CSR, quasi-static)
    input  [ALGN_HW-1:0]           CFG_VC0_RPOS                    , // Read Position of VC0 (CSR, quasi-static)
    input  [ALGN_HW-1:0]           CFG_VC1_RPOS                    , // Read Position of VC1 (CSR, quasi-static)
    input  [ALGN_HW-1:0]           CFG_VC2_RPOS                    , // Read Position of VC2 (CSR, quasi-static)
    input  [ALGN_HW-1:0]           CFG_VC3_RPOS                    , // Read Position of VC3 (CSR, quasi-static)
    input  [VC_N-1:0]              EV_FS                           ,
    input  [VC_N-1:0]              EV_FE                           ,
    input                          PIX_SOP                         , // write 시작 -> 라인의 첫번째 픽셀과 같이 pulse가 안되는 경우도 존재.
    input                          PIX_EOP                         , // read 시작  -> hsync up
    input  [VC_N-1:0]              LINE_ERR_VALID                  , // VC 별 영상 라인 끝마다 1 clock (정상 / CRC / TRUNC 모두). ERR_TRUNC 와 같이 써서 잘린 영상 라인 VC (묶음 drop)
    input                          ERR_TRUNC                       , // pkt_dec 패킷 잘림 (PIX_EOP 없이 끝난 패킷, 영상 아닌 패킷 포함) -> write 상태 초기화
    input  [$clog2(VC_N)-1:0]      VIRTUAL_CHANNEL                 ,
    input  [$clog2(DT_MAX)-1:0]    PH_DT                           ,
    input                          PIX_VALID                       , // STRB가 0인데 VALID가 1일 수 있음.
    input  [VC_N-1:0]              PIX_STRB                        ,
    input  [PIXEL_DW_I-1:0]        PIX_DATA                        ,
    output                         PIX_VSYNC0                      ,
    output                         PIX_HSYNC0                      ,
    output                         PIX_DE0                         ,
    output [$clog2(DT_MAX)-1:0]    PIX_TYPE0                       ,
    output [PIXEL_DW_O-1:0]        PIX_DATA0                       ,
    output                         PIX_VSYNC1                      ,
    output                         PIX_HSYNC1                      ,
    output                         PIX_DE1                         ,
    output [$clog2(DT_MAX)-1:0]    PIX_TYPE1                       ,
    output [PIXEL_DW_O-1:0]        PIX_DATA1                       ,
    output                         PIX_VSYNC2                      ,
    output                         PIX_HSYNC2                      ,
    output                         PIX_DE2                         ,
    output [$clog2(DT_MAX)-1:0]    PIX_TYPE2                       ,
    output [PIXEL_DW_O-1:0]        PIX_DATA2                       ,
    output                         PIX_VSYNC3                      ,
    output                         PIX_HSYNC3                      ,
    output                         PIX_DE3                         ,
    output [$clog2(DT_MAX)-1:0]    PIX_TYPE3                       ,
    output [PIXEL_DW_O-1:0]        PIX_DATA3                       ,
    output [VC_N-1:0]              ERR_PIX_OVERRUN                 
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

    reg  [MAX_PIXEL_WIDTH-1:0] w_pixel_bit_width    [0:VC_N-1]; // 라인 메모리 워드에 담긴 픽셀 한개의 비트폭
    reg  [PIX_PTR_WIDTH-1:0]   w_pixel_num_per_word [0:VC_N-1]; // 라인 메모리 워드에 담긴 픽셀 개수
    reg  [WC_WIDTH-1:0]        w_pixel_num          [0:VC_N-1]; // 라인당, 픽셀 개수
    reg  [MAX_DT_WIDTH-1:0]    r_ph_dt [0:VC_N-1]; // 직전 버스트 data type 저장
    reg  [WC_WIDTH-1:0]        r_pxn   [0:VC_N-1]; // 직전 버스트 라인 픽셀 수 저장
    wire [WC_WIDTH*VC_N-1:0]   w_cfg_img_width = {CFG_VC3_IMG_WIDTH, CFG_VC2_IMG_WIDTH, CFG_VC1_IMG_WIDTH, CFG_VC0_IMG_WIDTH};
    wire [VC_N-1:0]            w_eop_vc = {{(VC_N-1){1'd0}}, PIX_EOP} << VIRTUAL_CHANNEL; // VC별 EOP
    reg  r_err_trunc;
    wire [VC_N-1:0]            w_trunc_vc  = LINE_ERR_VALID & {VC_N{r_err_trunc}}; // CFG_VC_SYNC_MODE(1/2)에서 영상이 아닌 패킷의 TRUNC에 대한 보호 장치 -> 묶음 drop은 영상 라인 VC로만 판단
    wire [VC_N-1:0]            w_grp       = (CFG_VC_SYNC_MODE == 2'd1) ? 4'b0011 : (CFG_VC_SYNC_MODE == 2'd2) ? 4'b0111 : 4'b0000; // group for DOL
    wire [VC_N-1:0]            w_grp_front = w_grp & (w_grp >> 1); // group front or mid VC
    wire [VC_N-1:0]            w_grp_last  = w_grp & ~w_grp_front; // group last VC
    wire                       w_grp_clr   = (|((w_eop_vc | EV_FS) & w_grp_last)) | (|(w_trunc_vc & w_grp));
    reg  [VC_N-1:0]            r_rd_valid; // about CFG_VC_SYNC_MODE + TRUNC error
    wire [VC_N-1:0]            w_rd_valid  = w_grp_clr ? {VC_N{1'd0}} : r_rd_valid | (w_eop_vc & w_grp_front);
    wire [VC_N-1:0]            w_eop_vc_m [0:PX_MODE_CASES-1];
    assign w_eop_vc_m[0] =  w_eop_vc;                                                                // 일반
    assign w_eop_vc_m[1] = {w_eop_vc[3:2], {2{w_eop_vc[1]}} & {2{r_rd_valid[0]}}};                   // 2line: VC0/1 ← VC1 EOP    r_rd_valid 조건 추가 -> valid하지 않으면 read X
    assign w_eop_vc_m[2] = {w_eop_vc[3],   {3{w_eop_vc[2]}} & {3{r_rd_valid[0] & r_rd_valid[1]}}};   // 3line: VC0/1/2 ← VC2 EOP  r_rd_valid 조건 추가 -> valid하지 않으면 read X
    assign w_eop_vc_m[3] =  w_eop_vc;                                                                // 일반
    reg  [VC_N-1:0]            r_fs, w_fs; // EV_FS save -> when eop, return low
    reg  [VC_N-1:0]            r_first_eop, w_first_eop; // about first line for vsync update about CFG_VC_SYNC_MODE 1,2

    integer li, lj, lk, ll, lm, ln; // for loop idx

    always @(posedge CLK or negedge RSTN) begin
        if (!RSTN) begin
            r_err_trunc <= 1'd0;
            for (li = 0; li < VC_N; li = li + 1) begin
                r_rd_valid[li]  <= 1'd0;
                r_fs[li]        <= 1'd0;
                r_first_eop[li] <= 1'd0;
                r_pxn[li]       <= {WC_WIDTH{1'd0}};
                r_ph_dt[li]     <= {MAX_DT_WIDTH{1'd0}};
            end
        end else begin
            r_err_trunc <= ERR_TRUNC;
            for (li = 0; li < VC_N; li = li + 1) begin
                r_rd_valid[li]  <= w_rd_valid[li];
                r_fs[li]        <= w_fs[li];
                r_first_eop[li] <= w_first_eop[li];
                if (w_eop_vc[li]) begin // write 끝난 라인 DT 저장 -> read 참조용 // 해당 VC의 라인 픽셀 수 저장
                    r_pxn[li]   <= w_cfg_img_width[WC_WIDTH*VIRTUAL_CHANNEL+:WC_WIDTH];
                    r_ph_dt[li] <= PH_DT;
                end
            end
        end
    end

    always @(*) begin
        for (lj = 0; lj < VC_N; lj = lj + 1) begin
            // VC0으로 묶는 모드 -> CFG_PIX_BUF_MODE[1:0] 기준으로 조건에 부합하면 VC0으로 할당
            // VC0,VC2로 묶는 모드 -> lj[1]을 기준으로 1이면 VC2로, 0이면 VC0으로 묶기
            w_pixel_num[lj] = r_pxn[lj];
            w_fs[lj]        = EV_FS[lj] ? 1'd1 : w_eop_vc[lj] ? 1'd0 : r_fs[lj];
            w_first_eop[lj] = w_eop_vc_m[CFG_VC_SYNC_MODE][lj] ? 1'd0 : (r_fs[lj] & ~w_fs[lj]) | r_first_eop[lj];
            case (r_ph_dt[lj])
                DT_RAW10              : begin w_pixel_bit_width[lj] = 10; w_pixel_num_per_word[lj] = 16; end
                DT_RAW12              : begin w_pixel_bit_width[lj] = 12; w_pixel_num_per_word[lj] = 16; end
                DT_RAW14              : begin w_pixel_bit_width[lj] = 14; w_pixel_num_per_word[lj] = 12; end
                DT_RAW16, DT_YUV422_8 : begin w_pixel_bit_width[lj] = 16; w_pixel_num_per_word[lj] = 12; end
                DT_RAW20, DT_YUV422_10: begin w_pixel_bit_width[lj] = 20; w_pixel_num_per_word[lj] =  8; end
                DT_RAW24              : begin w_pixel_bit_width[lj] = 24; w_pixel_num_per_word[lj] =  8; end
                default               : begin w_pixel_bit_width[lj] =  8; w_pixel_num_per_word[lj] = 24; end // RAW8, UD
            endcase
        end
    end

//=================================================================================================
// Write Domain
//=================================================================================================

    reg                      w_wr_en; // pack completed! -> write
    reg  [PIX_PTR_WIDTH-1:0] r_acc_ptr, w_acc_ptr; // accumulator pointer
    reg  [ADDR_WIDTH-1:0]    r_wr_addr, w_wr_addr, r_max_addr [0:VC_N-1]; // line memory write address, max address
    reg  [ACC_WIDTH-1:0]     r_acc, w_acc, w_acc_m; // accumulate: 192b
    wire [PIXEL_DW_I-1:0]    w_pix_data = PIX_STRB[3] ?                        PIX_DATA                              :
                                          PIX_STRB[2] ? {{PIXEL_DW_O*1{1'd0}}, PIX_DATA[0+:PIXEL_DW_I-PIXEL_DW_O*1]} :
                                          PIX_STRB[1] ? {{PIXEL_DW_O*2{1'd0}}, PIX_DATA[0+:PIXEL_DW_I-PIXEL_DW_O*2]} :
                                                        {{PIXEL_DW_O*3{1'd0}}, PIX_DATA[0+:PIXEL_DW_I-PIXEL_DW_O*3]} ;
    wire w_pix_strb_or = |PIX_STRB;

    always @(posedge CLK or negedge RSTN) begin // Accumulator
        if (!RSTN) begin
            r_acc       <= {ACC_WIDTH{1'd0}};
            r_acc_ptr   <= {PIX_PTR_WIDTH{1'd0}};
            r_wr_addr   <= {ADDR_WIDTH{1'd0}};
            for (lk = 0; lk < VC_N; lk = lk + 1) r_max_addr[lk] <= {ADDR_WIDTH{1'd0}};
        end else begin
            if (w_pix_strb_or | PIX_EOP | r_err_trunc) begin
                r_acc     <= w_acc;
                r_acc_ptr <= w_acc_ptr;
                r_wr_addr <= w_wr_addr;
            end
            if (PIX_EOP)  r_max_addr[VIRTUAL_CHANNEL] <= r_wr_addr; // max address save!
        end
    end

    always @(*) begin
        w_acc_m   = r_acc;
        w_acc     = r_acc;
        w_acc_ptr = r_acc_ptr;
        w_wr_addr = r_wr_addr;
        w_wr_en   = 1'd0;
        if (w_pix_strb_or) begin
            case (PH_DT)
                DT_RAW10: begin // 4 4 4 4 10b*16px
                    w_acc_m   = {32'd0, w_pix_data[PIXEL_DW_O*3+:10], w_pix_data[PIXEL_DW_O*2+:10], w_pix_data[PIXEL_DW_O*1+:10], w_pix_data[PIXEL_DW_O*0+:10], r_acc[ACC_WIDTH-33:40]}; // 0 2 8 10
                    w_acc_ptr = r_acc_ptr + 5'd4; // 0 4 8
                    w_wr_en   = r_acc_ptr[3] & r_acc_ptr[2]; // 12
                end
                DT_RAW12: begin // 2 2 4 2 2 4 12b*16px
                    w_acc_m   = ~r_acc_ptr[2] ? {w_pix_data[PIXEL_DW_O*1+:12], w_pix_data[PIXEL_DW_O*0+:12], r_acc[ACC_WIDTH-1:24]} : {w_pix_data[PIXEL_DW_O*3+:12], w_pix_data[PIXEL_DW_O*2+:12], w_pix_data[PIXEL_DW_O*1+:12], w_pix_data[PIXEL_DW_O*0+:12], r_acc[ACC_WIDTH-1:48]}; // 0 2 8 10 / 4 12
                    w_acc_ptr = ~r_acc_ptr[2] ? (r_acc_ptr + 5'd2) : (r_acc_ptr + 5'd4); // 0 2 4 8 10
                    w_wr_en   = r_acc_ptr[3] & r_acc_ptr[2]; // 12
                end
                DT_RAW14: begin // 4 4 4 14b*12px
                    w_acc_m   = {24'd0, w_pix_data[PIXEL_DW_O*3+:14], w_pix_data[PIXEL_DW_O*2+:14], w_pix_data[PIXEL_DW_O*1+:14], w_pix_data[PIXEL_DW_O*0+:14], r_acc[ACC_WIDTH-25:56]};
                    w_acc_ptr = r_acc_ptr + 5'd4; // 0 4
                    w_wr_en   = r_acc_ptr[3]; // 8
                end
                DT_RAW16, DT_YUV422_8: begin // 2 2 2 2 2 2 16b*12px
                    w_acc_m   = {w_pix_data[PIXEL_DW_O*1+:16], w_pix_data[PIXEL_DW_O*0+:16], r_acc[ACC_WIDTH-1:32]};
                    w_acc_ptr = r_acc_ptr + 5'd2; // 0 2 4 6 8
                    w_wr_en   = r_acc_ptr[3] & r_acc_ptr[1]; // 10
                end
                DT_RAW20, DT_YUV422_10: begin // 2 2 2 2 20b*8px
                    w_acc_m   = {32'd0, w_pix_data[PIXEL_DW_O*1+:20], w_pix_data[PIXEL_DW_O*0+:20], r_acc[ACC_WIDTH-33:40]};
                    w_acc_ptr = r_acc_ptr + 5'd2; // 0 2 4
                    w_wr_en   = r_acc_ptr[2] & r_acc_ptr[1]; // 6
                end
                DT_RAW24: begin // 1 1 2 1 1 2 24b*8px
                    w_acc_m   = ~r_acc_ptr[1] ? {w_pix_data[PIXEL_DW_O*0+:24], r_acc[ACC_WIDTH-1:24]} : {w_pix_data[PIXEL_DW_O*1+:24], w_pix_data[PIXEL_DW_O*0+:24], r_acc[ACC_WIDTH-1:48]}; // 0 1 4 5 / 2 6
                    w_acc_ptr = ~r_acc_ptr[1] ? (r_acc_ptr + 5'd1) : (r_acc_ptr + 5'd2); // 0 1 2 4 5
                    w_wr_en   = r_acc_ptr[2] & r_acc_ptr[1]; // 6
                end
                default: begin // 4 4 4 4 4 4 8b*24px -> DT_RAW8, UserDefined
                    w_acc_m   = {w_pix_data[PIXEL_DW_O*3+:8], w_pix_data[PIXEL_DW_O*2+:8], w_pix_data[PIXEL_DW_O*1+:8], w_pix_data[PIXEL_DW_O*0+:8], r_acc[ACC_WIDTH-1:32]};
                    w_acc_ptr = r_acc_ptr + 5'd4; // 0 4 8 12 16
                    w_wr_en   = r_acc_ptr[4] & r_acc_ptr[2]; // 20
                end
            endcase

            w_acc = w_acc_m; // PIX_EOP & acc에 가득찬 경우
            if (PIX_EOP & ~w_wr_en) begin // PIX_EOP & acc에 가득차지 않는 경우 -> acc ls부터 채워지도록 shift
                case (PH_DT)
                    DT_RAW10: w_acc = w_acc_m >> (ACC_WIDTH - 32 - w_acc_ptr * 10);
                    DT_RAW12: w_acc = w_acc_m >> (ACC_WIDTH      - w_acc_ptr * 12);
                    DT_RAW14: w_acc = w_acc_m >> (ACC_WIDTH - 24 - w_acc_ptr * 14);
                    DT_RAW16, DT_YUV422_8:  w_acc = w_acc_m >> (ACC_WIDTH - w_acc_ptr * 16);
                    DT_RAW20, DT_YUV422_10: w_acc = w_acc_m >> (ACC_WIDTH - 32 - w_acc_ptr * 20);
                    DT_RAW24: w_acc = w_acc_m >> (ACC_WIDTH      - w_acc_ptr * 24);
                    default : w_acc = w_acc_m >> (ACC_WIDTH      - w_acc_ptr * 8 );
                endcase
                w_wr_en = 1'd1; // PIX_EOP & acc에 가득차지 않는 경우에도 write enable!
            end
        end
        if (PIX_EOP | w_wr_en | r_err_trunc)  w_acc_ptr = {PIX_PTR_WIDTH{1'd0}}; // acc 패킹 완료 -> 패킹 포인터 0 초기화
        w_wr_addr = ~(PIX_EOP | r_err_trunc) ? (r_wr_addr + {{(ADDR_WIDTH-1){1'd0}}, w_wr_en}) : {ADDR_WIDTH{1'd0}}; // acc 패킹 완료 -> write address 증가 / acc 패킹 완료x -> write address 유지
    end

//=================================================================================================
// Read Domain
//=================================================================================================

    reg  [VC_N-1:0]             r_rd_en, w_rd_en, r_rd_en_d;
    reg  [PIX_PTR_WIDTH-1:0]    r_rd_ptr  [0:VC_N-1], w_rd_ptr  [0:VC_N-1]; // pointer from word
    reg  [ADDR_WIDTH-1:0]       r_rd_addr [0:VC_N-1], w_rd_addr [0:VC_N-1]; // read address from line memory
    reg  [WC_WIDTH-1:0]         w_last_pixel [0:VC_N-1]; // address에 data가 가득 채워지지 않은 경우를 방지하기 위함.
    wire [ACC_WIDTH-1:0]        w_rd_data [0:VC_N-1];
    wire [VC_N-1:0]             w_rd_on = r_rd_en | r_rd_en_d | w_eop_vc_m[CFG_VC_SYNC_MODE];
    reg  [HDLY_WIDTH-1:0]       r_hdly_cnt [0:VC_N-1], w_hdly_cnt [0:VC_N-1]; // HSYNC -> DE 대기 clock
    wire [HDLY_WIDTH*VC_N-1:0]  w_hdly = {CFG_VC3_H_DLY, CFG_VC2_H_DLY, CFG_VC1_H_DLY, CFG_VC0_H_DLY};
    reg  [VC_N-1:0]             w_hdly_done; // 대기 끝 -> 다음 clock 부터 DE
    reg  [ALGN_VW*VC_N-1:0]     r_vcnt, w_vcnt; // sync align, not based sensor (sync)
    reg  [ALGN_HW*VC_N-1:0]     r_hcnt, w_hcnt;
    wire [ALGN_VW*VC_N-1:0]     w_cfg_vwto = {CFG_VC3_VWTO, CFG_VC2_VWTO, CFG_VC1_VWTO, CFG_VC0_VWTO};
    wire [ALGN_HW*VC_N-1:0]     w_cfg_hwto = {CFG_VC3_HWTO, CFG_VC2_HWTO, CFG_VC1_HWTO, CFG_VC0_HWTO};
    wire [ALGN_HW*VC_N-1:0]     w_cfg_posw = {CFG_VC3_RPOS, CFG_VC2_RPOS, CFG_VC1_RPOS, CFG_VC0_RPOS};
    wire [VC_N-1:0]             w_first_eop = (w_eop_vc_m[CFG_VC_SYNC_MODE] & ((r_fs & ~w_fs) | r_first_eop));
    reg  [VC_N-1:0]             r_sync_up; // CFG_SYNC sticky
    wire [VC_N-1:0]             w_algn_vsync_m;
    wire [VC_N-1:0]             w_algn_vsync [0:PX_MODE_CASES-1];
    assign w_algn_vsync[0] = w_algn_vsync_m;
    assign w_algn_vsync[1] = {w_algn_vsync_m[3:2], {2{w_algn_vsync_m[1]}}};
    assign w_algn_vsync[2] = {w_algn_vsync_m[3],   {3{w_algn_vsync_m[2]}}};
    assign w_algn_vsync[3] = w_algn_vsync_m;
    wire [VC_N-1:0]             w_algn_hsync_m;
    wire [VC_N-1:0]             w_algn_hsync [0:PX_MODE_CASES-1];
    assign w_algn_hsync[0] = w_algn_hsync_m;
    assign w_algn_hsync[1] = {w_algn_hsync_m[3:2], {2{w_algn_hsync_m[1]}}};
    assign w_algn_hsync[2] = {w_algn_hsync_m[3],   {3{w_algn_hsync_m[2]}}};
    assign w_algn_hsync[3] = w_algn_hsync_m;
    wire [VC_N-1:0]             w_read_set;

    always @(posedge CLK or negedge RSTN) begin
        if (!RSTN) begin
            for (ll = 0; ll < VC_N; ll = ll + 1) begin
                r_rd_ptr[ll]    <= {PIX_PTR_WIDTH{1'd0}};
                r_rd_addr[ll]   <= {ADDR_WIDTH{1'd0}};
                r_rd_en[ll]     <= 1'd0;
                r_rd_en_d[ll]   <= 1'd0;
                r_hdly_cnt[ll]  <= {HDLY_WIDTH{1'd0}};
            end
            r_vcnt    <= {ALGN_VW*VC_N{1'd0}};
            r_hcnt    <= {ALGN_HW*VC_N{1'd0}};
            r_sync_up <= {VC_N{1'd1}};
        end else begin
            for (ll = 0; ll < VC_N; ll = ll + 1) begin
                if (w_rd_on[ll]) begin
                    r_rd_ptr[ll]    <= w_rd_ptr[ll];
                    r_rd_addr[ll]   <= w_rd_addr[ll];
                    r_rd_en[ll]     <= w_rd_en[ll];
                    r_rd_en_d[ll]   <= r_rd_en[ll] & (r_rd_en_d[ll] | w_hdly_done[ll]); // for hsync, H_DLY 대기 뒤 DE
                    r_hdly_cnt[ll]  <= w_hdly_cnt[ll];
                end
                if (~CFG_SYNC_BYS[ll])  begin
                    r_vcnt[ll*ALGN_VW+:ALGN_VW] <= w_vcnt[ll*ALGN_VW+:ALGN_VW];
                    r_hcnt[ll*ALGN_HW+:ALGN_HW] <= w_hcnt[ll*ALGN_HW+:ALGN_HW];
                    if (CFG_SYNC_UP[ll] | w_algn_vsync_m[ll])  r_sync_up[ll] <= CFG_SYNC_UP[ll]; // sticky
                end
            end
        end
    end

    always @(*) begin
        for (lm = 0; lm < VC_N; lm = lm + 1) begin
            w_rd_ptr[lm]       = r_rd_ptr[lm];
            w_rd_addr[lm]      = r_rd_addr[lm];
            w_rd_en[lm]        = r_rd_en[lm];
            w_hdly_cnt[lm]     = r_hdly_cnt[lm];
            w_hdly_done[lm]    = (r_hdly_cnt[lm] == w_hdly[HDLY_WIDTH*lm+:HDLY_WIDTH]);
            w_last_pixel[lm]   = w_pixel_num[lm] % {{(WC_WIDTH-PIX_PTR_WIDTH){1'd0}}, w_pixel_num_per_word[lm]};
            w_algn_hsync_m[lm] = (r_hcnt[ALGN_HW*lm+:ALGN_HW] == w_cfg_hwto[ALGN_HW*lm+:ALGN_HW] - {(ALGN_HW-1){1'd0}, 1'd1}) & ~(w_first_eop[lm] & r_sync_up[lm]);
            w_algn_vsync_m[lm] = w_algn_hsync_m[lm] & (r_vcnt[ALGN_VW*lm+:ALGN_VW] == w_cfg_vwto[ALGN_VW*lm+:ALGN_VW] - {(ALGN_VW-1){1'd0}, 1'd1});
            w_read_set[lm]     = CFG_SYNC_BYS[lm] ? w_eop_vc_m[CFG_VC_SYNC_MODE][lm] : w_algn_hsync[CFG_VC_SYNC_MODE][lm];

            if (r_rd_en[lm] & r_rd_en_d[lm]) begin // read
                w_rd_ptr[lm] = (r_rd_ptr[lm] != w_pixel_num_per_word[lm] - {{(PIX_PTR_WIDTH-1){1'd0}}, 1'd1}) ? (r_rd_ptr[lm] + {{(PIX_PTR_WIDTH-1){1'd0}}, 1'd1}) : {PIX_PTR_WIDTH{1'd0}}; // rd_ptr 증가 or 초기화
                w_rd_addr[lm] = r_rd_addr[lm] + {{(ADDR_WIDTH-1){1'd0}}, (w_rd_ptr[lm] == {PIX_PTR_WIDTH{1'd0}})}; // 해당 주소를 다 읽었으면 read address 증가
                if ((r_rd_addr[lm] == r_max_addr[lm]) && (w_rd_ptr[lm] == w_last_pixel[lm][PIX_PTR_WIDTH-1:0]))  {w_rd_en[lm], w_rd_addr[lm]} = {(1+ADDR_WIDTH){1'd0}}; // write 마지막 주소와 read 주소가 같으면서 rd_ptr와 wc로 계산한 버스트 끝단이 동일한 경우 초기화
            end else if (w_read_set[lm]) begin
                w_rd_en[lm]     = 1'd1; // read ready
                w_rd_ptr[lm]    = {PIX_PTR_WIDTH{1'd0}}; // eop rd ptr initialize (read set)
                w_hdly_cnt[lm]  = {HDLY_WIDTH{1'd0}};
            end else if (r_rd_en[lm] & ~w_hdly_done[lm]) begin // HSYNC -> DE 대기 (첫 워드 read 는 대기 중 반복, 마지막 clock 값 사용)
                w_hdly_cnt[lm]  = r_hdly_cnt[lm] + {{(HDLY_WIDTH-1){1'd0}}, 1'd1};
            end

            if (r_hcnt[lm*ALGN_HW+:ALGN_HW] < w_cfg_hwto[lm*ALGN_HW+:ALGN_HW] - {{(ALGN_HW-1){1'd0}}, 1'd1}) begin
                w_vcnt[lm*ALGN_VW+:ALGN_VW] = r_vcnt[lm*ALGN_VW+:ALGN_VW];
                w_hcnt[lm*ALGN_HW+:ALGN_HW] = r_hcnt[lm*ALGN_HW+:ALGN_HW] + {(ALGN_HW-1){1'd0}, 1'd1};
            end else begin
                w_vcnt[lm*ALGN_VW+:ALGN_VW] = r_vcnt[lm*ALGN_VW+:ALGN_VW] + {(ALGN_VW-1){1'd0}, 1'd1};
                w_hcnt[lm*ALGN_HW+:ALGN_HW] = {ALGN_HW{1'd0}};
            end
            if (~CFG_SYNC_BYS[lm] & r_sync_up[lm] & w_first_eop[lm]) begin // 정렬모드 & SYNC_UP 발생 & 프레임내 첫번째 eop 
                w_vcnt[lm*ALGN_VW+:ALGN_VW] = w_cfg_vwto[lm*ALGN_VW+:ALGN_VW] - {{(ALGN_VW-1){1'd0}}, 1'd1}; // vcnt <= VWTO - 1
                w_hcnt[lm*ALGN_HW+:ALGN_HW] = w_cfg_hwto[lm*ALGN_HW+:ALGN_HW] - {{(ALGN_HW-1){1'd0}}, 1'd1} - w_cfg_posw[lm*ALGN_HW+:ALGN_HW]; // hcnt <= HWTO - 1 - RPOS
            end 
        end
    end

//=================================================================================================
// line memory
//=================================================================================================

    wire [VC_N-1:0]         w_cen0, w_cen1, w_wr_req, w_rd_req;
    wire [VC_N-1:0]         w_wr_sel, w_rd_sel; // 같은 VC에 할당된 라인 메모리 중 현재 주소이 상위 비트가 이 메모리를 가리키는지 나타내는 신호
    wire [ADDR_WIDTH-1:0]   w_addr_0 [0:VC_N-1], w_addr_1 [0:VC_N-1];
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
            assign w_odd[gl]    = w_read_set[w_buf_vc[gl]] ? ~r_odd[gl] : r_odd[gl];
            assign w_wr_sel[gl] = CFG_PIX_BUF_MODE[2] ? (r_wr_addr[ADDR_WIDTH-$clog2(VC_N)] == gl[0]) : (w_buf_vc[gl] == 0) ? (r_wr_addr[ADDR_WIDTH-1-:$clog2(VC_N)] == gl[$clog2(VC_N)-1:0]) : 1'd1;
            // if CFG_PIX_BUF_MODE(4), r_wr_addr의 상위 2번째 비트와 gl[0] 비교
            // else, 라인메모리가 vc0에 할당되었다면 r_wr_addr의 상위 2b와 gl비교, vc0에 할당되지 않았다면 1'd1(문제없음)
            assign w_rd_sel[gl] = CFG_PIX_BUF_MODE[2] ? (w_rd_addr[w_buf_vc[gl]][ADDR_WIDTH-$clog2(VC_N)] == gl[0]) : (w_buf_vc[gl] == 0) ? (w_rd_addr[0][ADDR_WIDTH-1-:$clog2(VC_N)] == gl[$clog2(VC_N)-1:0]) : 1'd1;
            // if CFG_PIX_BUF_MODE(4), 라인메모리에 할당된 vc의 r_rd_addr의 상위 2번째 비트와 gl[0] 비교
            // else, 라인메모리가 vc0에 할당되었다면 vc0의 r_wr_addr의 상위 2b와 gl비교, vc0에 할당되지 않았다면 1'd1(문제없음)
            assign w_wr_req[gl] = w_wr_en & (VIRTUAL_CHANNEL == w_buf_vc[gl]) & w_wr_sel[gl]; // write 요청 & 라인 메모리에 할당된 vc와 현재 VC가 같은 경우 & 주소 기반 메모리 선택
            assign w_rd_req[gl] = w_rd_en[w_buf_vc[gl]] & (~r_rd_en_d[w_buf_vc[gl]] | (w_rd_addr[w_buf_vc[gl]] != r_rd_addr[w_buf_vc[gl]])) & w_rd_sel[gl]; // VC에 할당된 메모리 read 요청 & 계속 read하는거 방지 & 주소 기반 메모리 선택
            assign w_cen0[gl]   = ~r_odd[gl] ? ~w_wr_req[gl] : ~w_rd_req[gl]; // active low
            assign w_cen1[gl]   =  r_odd[gl] ? ~w_wr_req[gl] : ~w_rd_req[gl];
            assign w_addr_0[gl] = ~r_odd[gl] ? r_wr_addr : w_rd_addr[w_buf_vc[gl]]; // 공유된 메모리에 대해 write/read 주소 포팅 mux
            assign w_addr_1[gl] =  r_odd[gl] ? r_wr_addr : w_rd_addr[w_buf_vc[gl]];
            line_mem_256x192_double #(.MEM_DEPTH(MEM_DEPTH), .PIXEL_DW_O(PIXEL_DW_O), .MAX_PIX_NUM(MAX_PIX_NUM)) LINE_MEM ( .Q(w_rd_data[gl]), .CLK(CLK), .CEN0(w_cen0[gl]), .CEN1(w_cen1[gl]), .WEN(r_odd[gl]), .A0(w_addr_0[gl][$clog2(MEM_DEPTH)-1:0]), .A1(w_addr_1[gl][$clog2(MEM_DEPTH)-1:0]), .D(w_acc));
        end
    endgenerate

//=================================================================================================
// Output (Video Interface + ERROR)
//=================================================================================================

    reg  [PIXEL_DW_O*VC_N-1:0] r_pix_data_o;
    reg  [PIXEL_DW_O*VC_N-1:0] w_pix_data_o;
    reg  [VC_N-1:0]            r_pix_vsync, r_pix_hsync, r_pix_de;
    reg  [VC_N-1:0]            w_pix_vsync, w_pix_hsync, w_pix_de;
    reg  [VC_N-1:0]            r_err_overrun; // read가 write를 못 따라가는 경우에 대한 에러 신호
    wire [VC_N-1:0]            w_err_overrun = w_eop_vc_m[CFG_VC_SYNC_MODE] & r_rd_en;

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

    reg [$clog2(ACC_WIDTH)-1:0] w_bit_pos    [0:VC_N-1]; // max: 184
    reg [ACC_WIDTH-1:0]         w_rd_data_s  [0:VC_N-1]; // CFG_PIX_BUF_MODE에 따라 기본 VC마다 할당된 메모리의 rd_data를 선택
    reg [ACC_WIDTH-1:0]         w_shift      [0:VC_N-1];
    reg [PIXEL_DW_O-1:0]        w_pix_data_m [0:VC_N-1];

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
            w_bit_pos[ln]    = r_rd_ptr[ln] * w_pixel_bit_width[ln]; // read 픽셀 위치
            w_rd_data_s[ln]  = CFG_PIX_BUF_MODE[2] ? w_rd_data[{ln[1], r_rd_addr[ln[1]*2][ADDR_WIDTH-$clog2(VC_N)]}] : (ln > 0) ? w_rd_data[ln] : w_rd_data[r_rd_addr[0][ADDR_WIDTH-1-:$clog2(VC_N)]];
            // CFG_PIX_BUF_MODE(4) {VC0(+VC1), VC2(+VC3)}: ln[1]을 보고, VC(0or2)의 read 주소의 상위 비트(할당된 VC의 메모리)를 보고 어떤 메모리에서 read할지 결정
            // CFG_PIX_BUF_MODE(0~3): ln==0 -> read 주소의 상위 2b를 보고 어떤 메모리에서 read할지 선택
            w_shift[ln]      = w_rd_data_s[ln] >> w_bit_pos[ln];
            w_pix_data_m[ln] = w_shift[ln][PIXEL_DW_O-1:0] & ~({PIXEL_DW_O{1'b1}} << w_pixel_bit_width[ln]); // only one pixel (DT bit width)
            w_pix_vsync[ln]  = CFG_SYNC_BYS[ln] ? w_first_eop[ln] : w_algn_vsync[ln]; // 기준 VC eop & r_fs negedge -> vsync pulse
            w_pix_hsync[ln]  = r_rd_en[ln] & ~r_rd_en_d[ln] & (r_hdly_cnt[ln] == {HDLY_WIDTH{1'd0}}); // PIX_EOP 다음 클럭 r_rd_en high, H_DLY 대기 뒤 r_rd_en_d high
            w_pix_de[ln]     = r_rd_en[ln] & r_rd_en_d[ln];  // PIX_EOP 2 + H_DLY clk뒤 data enable
            w_pix_data_o[ln*PIXEL_DW_O+:PIXEL_DW_O] = w_pix_de[ln] ? w_pix_data_m[ln] : {PIXEL_DW_O{1'd0}}; // to remove trash value
        end
    end

    //    EV: (FS)----(EOP)--~--(EOP)--
    // VSYNC:   H L--- --- ---~- --- --
    // HSYNC:   L ---- --H L--~- --H L-
    //    DE:   L ---- --- -H-~L --- -H
    assign {PIX_VSYNC3, PIX_VSYNC2, PIX_VSYNC1, PIX_VSYNC0} = r_pix_vsync;
    assign {PIX_HSYNC3, PIX_HSYNC2, PIX_HSYNC1, PIX_HSYNC0} = r_pix_hsync;
    assign {PIX_DE3, PIX_DE2, PIX_DE1, PIX_DE0}             = r_pix_de;
    assign {PIX_DATA3, PIX_DATA2, PIX_DATA1, PIX_DATA0}     = r_pix_data_o;
    assign {PIX_TYPE3, PIX_TYPE2, PIX_TYPE1, PIX_TYPE0}     = {r_ph_dt[3], r_ph_dt[2], r_ph_dt[1], r_ph_dt[0]};
    assign ERR_PIX_OVERRUN                                  = r_err_overrun;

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
