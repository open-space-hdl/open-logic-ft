---------------------------------------------------------------------------------------------------
-- Copyright (c) 2019 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a simple AXI master. Simple means: It does not
-- support any unaligned reads/writes and it does not do any width conversions.
-- It just executes the transfers requested and splits them into multiple AXI
-- transactions in order to not burst over 4k boundaries and respect the maximum
-- transaction size.
--
-- Documentation: doc/axi/osh_axi_master_simple.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_axi_master_simple of Open Logic.
-- Wrappers:
--   osh_axi_master_simple            plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_axi_master_simple_dtmr       ports with suffix _0/_1/_2, distributed TMR
--
-- Memories: one RAM per copy of the logic, or a single RAM with voted inputs for RamTmr_g = false.
-- Memories are not protected by local TMR.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_string.all;
    use work.osh_axi_pkg_protocol.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_axi_master_simple_core is
    generic (
        -- AXI Configuration
        AxiAddrWidth_g            : positive range 12 to 64  := 32;
        AxiDataWidth_g            : positive range 8 to 1024 := 32;
        AxiMaxBeats_g             : positive range 1 to 256  := 256;
        AxiMaxOpenTransactions_g  : positive range 1 to 8    := 8;
        UserTransactionSizeBits_g : positive                 := 24;
        DataFifoDepth_g           : positive                 := 1024;
        ImplRead_g                : boolean                  := true;
        ImplWrite_g               : boolean                  := true;
        RamBehavior_g             : string                   := "RBW";
        RamStyle_g                : string                   := "auto";
        Tmr_g                     : tmr_mode_t               := TmrNone_c;
        RamTmr_g                  : boolean                  := true  -- Only used for TmrDistributed_c
    -- User Configuration
    );
    port (
        -- Control Signals
        Clk           : in    std_logic;
        Rst           : in    tmr_sl_t(Tmr_g'range);
        -- User Command Interface
        CmdWr_Addr    : in    tmr_slv_t(Tmr_g'range)(AxiAddrWidth_g - 1 downto 0)            := (others => (others => '0'));
        CmdWr_Size    : in    tmr_slv_t(Tmr_g'range)(UserTransactionSizeBits_g - 1 downto 0) := (others => (others => '0'));
        CmdWr_LowLat  : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        CmdWr_Fixed   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        CmdWr_Valid   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        CmdWr_Ready   : out   tmr_sl_t(Tmr_g'range);
        -- User Command Interface
        CmdRd_Addr    : in    tmr_slv_t(Tmr_g'range)(AxiAddrWidth_g - 1 downto 0)            := (others => (others => '0'));
        CmdRd_Size    : in    tmr_slv_t(Tmr_g'range)(UserTransactionSizeBits_g - 1 downto 0) := (others => (others => '0'));
        CmdRd_LowLat  : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        CmdRd_Fixed   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        CmdRd_Valid   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        CmdRd_Ready   : out   tmr_sl_t(Tmr_g'range);
        -- Write Data
        Wr_Data       : in    tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0)            := (others => (others => '0'));
        Wr_Be         : in    tmr_slv_t(Tmr_g'range)(AxiDataWidth_g / 8 - 1 downto 0)        := (others => (others => '0'));
        Wr_Valid      : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        Wr_Ready      : out   tmr_sl_t(Tmr_g'range);
        -- Read Data
        Rd_Data       : out   tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0);
        Rd_Last       : out   tmr_sl_t(Tmr_g'range);
        Rd_Valid      : out   tmr_sl_t(Tmr_g'range);
        Rd_Ready      : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        -- Response
        Wr_Done       : out   tmr_sl_t(Tmr_g'range);
        Wr_Error      : out   tmr_sl_t(Tmr_g'range);
        Wr_ErrorResp  : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        Rd_Done       : out   tmr_sl_t(Tmr_g'range);
        Rd_Error      : out   tmr_sl_t(Tmr_g'range);
        Rd_ErrorResp  : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        -- AXI Address Write Channel
        M_Axi_AwAddr  : out   tmr_slv_t(Tmr_g'range)(AxiAddrWidth_g - 1 downto 0);
        M_Axi_AwLen   : out   tmr_slv_t(Tmr_g'range)(7 downto 0);
        M_Axi_AwSize  : out   tmr_slv_t(Tmr_g'range)(2 downto 0);
        M_Axi_AwBurst : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        M_Axi_AwLock  : out   tmr_sl_t(Tmr_g'range);
        M_Axi_AwCache : out   tmr_slv_t(Tmr_g'range)(3 downto 0);
        M_Axi_AwProt  : out   tmr_slv_t(Tmr_g'range)(2 downto 0);
        M_Axi_AwValid : out   tmr_sl_t(Tmr_g'range);
        M_Axi_AwReady : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        -- AXI Write Data Channel
        M_Axi_WData   : out   tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0);
        M_Axi_WStrb   : out   tmr_slv_t(Tmr_g'range)(AxiDataWidth_g / 8 - 1 downto 0);
        M_Axi_WLast   : out   tmr_sl_t(Tmr_g'range);
        M_Axi_WValid  : out   tmr_sl_t(Tmr_g'range);
        M_Axi_WReady  : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        -- AXI Write Response Channel
        M_Axi_BResp   : in    tmr_slv_t(Tmr_g'range)(1 downto 0)                             := (others => (others => '0'));
        M_Axi_BValid  : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        M_Axi_BReady  : out   tmr_sl_t(Tmr_g'range);
        -- AXI Read Address Channel
        M_Axi_ArAddr  : out   tmr_slv_t(Tmr_g'range)(AxiAddrWidth_g - 1 downto 0);
        M_Axi_ArLen   : out   tmr_slv_t(Tmr_g'range)(7 downto 0);
        M_Axi_ArSize  : out   tmr_slv_t(Tmr_g'range)(2 downto 0);
        M_Axi_ArBurst : out   tmr_slv_t(Tmr_g'range)(1 downto 0);
        M_Axi_ArLock  : out   tmr_sl_t(Tmr_g'range);
        M_Axi_ArCache : out   tmr_slv_t(Tmr_g'range)(3 downto 0);
        M_Axi_ArProt  : out   tmr_slv_t(Tmr_g'range)(2 downto 0);
        M_Axi_ArValid : out   tmr_sl_t(Tmr_g'range);
        M_Axi_ArReady : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        -- AXI Read Data Channel
        M_Axi_RData   : in    tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0)            := (others => (others => '0'));
        M_Axi_RResp   : in    tmr_slv_t(Tmr_g'range)(1 downto 0)                             := (others => (others => '0'));
        M_Axi_RLast   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        M_Axi_RValid  : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        M_Axi_RReady  : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_axi_master_simple_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant EntityName_c     : string  := "osh_axi_master_simple";
    constant UnusedAddrBits_c : natural := log2(AxiDataWidth_g / 8);

    constant BeatsBits_c     : natural := log2ceil(AxiMaxBeats_g + 1);
    constant MaxBeatsNoCmd_c : natural := max(AxiMaxBeats_g * AxiMaxOpenTransactions_g, DataFifoDepth_g);
    constant FixedMaxBeats_c : natural := work.osh_base_pkg_math.min(AxiMaxBeats_g, 16); -- AXI4: FIXED bursts have at most 16 beats

    -- *** Type Definitions ***
    type WriteTfGen_t is (Idle_s, MaxCalc_s, GenTf_s, WriteTf_s);
    type ReadTfGen_t is (Idle_s, MaxCalc_s, GenTf_s, WriteTf_s);
    type AwFsm_t is (Idle_s, Wait_s);
    type ArFsm_t is (Idle_s, Wait_s);
    type WrFsm_t is (Idle_s, NonLast_s, Last_s);

    -- *** Functions ***
    function addrMasked (Addr : in std_logic_vector) return std_logic_vector is
        variable Masked_v : std_logic_vector(Addr'range);
    begin
        Masked_v                                := Addr;
        Masked_v(UnusedAddrBits_c - 1 downto 0) := (others => '0');
        return Masked_v;
    end function;

    -- *** Two Process Record ***
    type TwoProcess_r is record
        -- *** Write Related Registers ***
        -- Command Interface
        CmdWr_Ready     : std_logic;
        Wr_Error        : std_logic;
        Wr_ErrorResp    : std_logic_vector(1 downto 0);
        Wr_Done         : std_logic;
        -- Generate Write Transactions
        WriteTfGenState : WriteTfGen_t;
        WrAddr          : unsigned(AxiAddrWidth_g - 1 downto 0);
        WrBeats         : unsigned(UserTransactionSizeBits_g - 1 downto 0);
        WrLowLat        : std_logic;
        WrFixed         : std_logic;
        WrMaxBeats      : unsigned(BeatsBits_c - 1 downto 0);
        WrTfBeats       : unsigned(BeatsBits_c - 1 downto 0);
        WrTfVld         : std_logic;
        WrTfIsLast      : std_logic;
        -- Execute Aw Commands
        AwFsm           : AwFsm_t;
        AwFsmRdy        : std_logic;
        AwCmdSent       : std_logic;
        AwCmdSize       : unsigned(BeatsBits_c - 1 downto 0);
        AwCmdSizeMin1   : unsigned(BeatsBits_c - 1 downto 0); -- AwCmdSize-1 for timing optimization reasons
        WDataFifoWrite  : std_logic;
        -- Execute W Data
        WFsm            : WrFsm_t;
        WDataFifoRd     : std_logic;
        WDataEna        : std_logic;
        WDataBeats      : unsigned(BeatsBits_c - 1 downto 0);
        -- Write Response
        WrRespError     : std_logic;
        WrRespCode      : std_logic_vector(1 downto 0);
        -- Write General
        WrOpenTrans     : integer range -1 to AxiMaxOpenTransactions_g;
        WrBeatsNoCmd    : signed(log2ceil(MaxBeatsNoCmd_c + 1) downto 0);
        -- AXI Signals
        M_Axi_AwAddr    : std_logic_vector(AxiAddrWidth_g - 1 downto 0);
        M_Axi_AwLen     : std_logic_vector(7 downto 0);
        M_Axi_AwBurst   : std_logic_vector(1 downto 0);
        M_Axi_AwValid   : std_logic;
        M_Axi_WLast     : std_logic;

        -- *** Read Related Registers ***
        -- Command Interface
        CmdRd_Ready     : std_logic;
        Rd_Error        : std_logic;
        Rd_ErrorResp    : std_logic_vector(1 downto 0);
        Rd_Done         : std_logic;
        -- Generate Read Transactions
        ReadTfGenState  : ReadTfGen_t;
        RdAddr          : unsigned(AxiAddrWidth_g - 1 downto 0);
        RdBeats         : unsigned(UserTransactionSizeBits_g - 1 downto 0);
        RdLowLat        : std_logic;
        RdFixed         : std_logic;
        RdMaxBeats      : unsigned(BeatsBits_c - 1 downto 0);
        RdTfBeats       : unsigned(BeatsBits_c - 1 downto 0);
        RdTfVld         : std_logic;
        RdTfIsLast      : std_logic;
        -- Execute Ar Commands
        ArFsm           : ArFsm_t;
        ArFsmRdy        : std_logic;
        ArCmdSent       : std_logic;
        ArCmdSize       : unsigned(BeatsBits_c - 1 downto 0);
        ArCmdSizeMin1   : unsigned(BeatsBits_c - 1 downto 0); -- ArCmdSize-1 for timing optimization reasons
        RDataFifoRead   : std_logic;
        -- Write Response
        RdRespError     : std_logic;
        RdRespCode      : std_logic_vector(1 downto 0);
        -- Read General
        RdOpenTrans     : unsigned(log2ceil(AxiMaxOpenTransactions_g + 1) - 1 downto 0);
        RdFifoSpaceFree : signed(log2ceil(MaxBeatsNoCmd_c + 1) downto 0);
        -- AXI Signals
        M_Axi_ArAddr    : std_logic_vector(AxiAddrWidth_g - 1 downto 0);
        M_Axi_ArLen     : std_logic_vector(7 downto 0);
        M_Axi_ArBurst   : std_logic_vector(1 downto 0);
        M_Axi_ArValid   : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : WriteTfGen_t) return WriteTfGen_t is
    begin
        return WriteTfGen_t'val(tmrVote(WriteTfGen_t'pos(a), WriteTfGen_t'pos(b), WriteTfGen_t'pos(c)));
    end function;

    function tmrVote (a, b, c : AwFsm_t) return AwFsm_t is
    begin
        return AwFsm_t'val(tmrVote(AwFsm_t'pos(a), AwFsm_t'pos(b), AwFsm_t'pos(c)));
    end function;

    function tmrVote (a, b, c : WrFsm_t) return WrFsm_t is
    begin
        return WrFsm_t'val(tmrVote(WrFsm_t'pos(a), WrFsm_t'pos(b), WrFsm_t'pos(c)));
    end function;

    function tmrVote (a, b, c : ReadTfGen_t) return ReadTfGen_t is
    begin
        return ReadTfGen_t'val(tmrVote(ReadTfGen_t'pos(a), ReadTfGen_t'pos(b), ReadTfGen_t'pos(c)));
    end function;

    function tmrVote (a, b, c : ArFsm_t) return ArFsm_t is
    begin
        return ArFsm_t'val(tmrVote(ArFsm_t'pos(a), ArFsm_t'pos(b), ArFsm_t'pos(c)));
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            CmdWr_Ready     => tmrVote(Regs(0).CmdWr_Ready, Regs(1).CmdWr_Ready, Regs(2).CmdWr_Ready),
            Wr_Error        => tmrVote(Regs(0).Wr_Error, Regs(1).Wr_Error, Regs(2).Wr_Error),
            Wr_ErrorResp    => tmrVote(Regs(0).Wr_ErrorResp, Regs(1).Wr_ErrorResp, Regs(2).Wr_ErrorResp),
            Wr_Done         => tmrVote(Regs(0).Wr_Done, Regs(1).Wr_Done, Regs(2).Wr_Done),
            WriteTfGenState => tmrVote(Regs(0).WriteTfGenState, Regs(1).WriteTfGenState, Regs(2).WriteTfGenState),
            WrAddr          => tmrVote(Regs(0).WrAddr, Regs(1).WrAddr, Regs(2).WrAddr),
            WrBeats         => tmrVote(Regs(0).WrBeats, Regs(1).WrBeats, Regs(2).WrBeats),
            WrLowLat        => tmrVote(Regs(0).WrLowLat, Regs(1).WrLowLat, Regs(2).WrLowLat),
            WrFixed         => tmrVote(Regs(0).WrFixed, Regs(1).WrFixed, Regs(2).WrFixed),
            WrMaxBeats      => tmrVote(Regs(0).WrMaxBeats, Regs(1).WrMaxBeats, Regs(2).WrMaxBeats),
            WrTfBeats       => tmrVote(Regs(0).WrTfBeats, Regs(1).WrTfBeats, Regs(2).WrTfBeats),
            WrTfVld         => tmrVote(Regs(0).WrTfVld, Regs(1).WrTfVld, Regs(2).WrTfVld),
            WrTfIsLast      => tmrVote(Regs(0).WrTfIsLast, Regs(1).WrTfIsLast, Regs(2).WrTfIsLast),
            AwFsm           => tmrVote(Regs(0).AwFsm, Regs(1).AwFsm, Regs(2).AwFsm),
            AwFsmRdy        => tmrVote(Regs(0).AwFsmRdy, Regs(1).AwFsmRdy, Regs(2).AwFsmRdy),
            AwCmdSent       => tmrVote(Regs(0).AwCmdSent, Regs(1).AwCmdSent, Regs(2).AwCmdSent),
            AwCmdSize       => tmrVote(Regs(0).AwCmdSize, Regs(1).AwCmdSize, Regs(2).AwCmdSize),
            AwCmdSizeMin1   => tmrVote(Regs(0).AwCmdSizeMin1, Regs(1).AwCmdSizeMin1, Regs(2).AwCmdSizeMin1),
            WDataFifoWrite  => tmrVote(Regs(0).WDataFifoWrite, Regs(1).WDataFifoWrite, Regs(2).WDataFifoWrite),
            WFsm            => tmrVote(Regs(0).WFsm, Regs(1).WFsm, Regs(2).WFsm),
            WDataFifoRd     => tmrVote(Regs(0).WDataFifoRd, Regs(1).WDataFifoRd, Regs(2).WDataFifoRd),
            WDataEna        => tmrVote(Regs(0).WDataEna, Regs(1).WDataEna, Regs(2).WDataEna),
            WDataBeats      => tmrVote(Regs(0).WDataBeats, Regs(1).WDataBeats, Regs(2).WDataBeats),
            WrRespError     => tmrVote(Regs(0).WrRespError, Regs(1).WrRespError, Regs(2).WrRespError),
            WrRespCode      => tmrVote(Regs(0).WrRespCode, Regs(1).WrRespCode, Regs(2).WrRespCode),
            WrOpenTrans     => tmrVote(Regs(0).WrOpenTrans, Regs(1).WrOpenTrans, Regs(2).WrOpenTrans),
            WrBeatsNoCmd    => tmrVote(Regs(0).WrBeatsNoCmd, Regs(1).WrBeatsNoCmd, Regs(2).WrBeatsNoCmd),
            M_Axi_AwAddr    => tmrVote(Regs(0).M_Axi_AwAddr, Regs(1).M_Axi_AwAddr, Regs(2).M_Axi_AwAddr),
            M_Axi_AwLen     => tmrVote(Regs(0).M_Axi_AwLen, Regs(1).M_Axi_AwLen, Regs(2).M_Axi_AwLen),
            M_Axi_AwBurst   => tmrVote(Regs(0).M_Axi_AwBurst, Regs(1).M_Axi_AwBurst, Regs(2).M_Axi_AwBurst),
            M_Axi_AwValid   => tmrVote(Regs(0).M_Axi_AwValid, Regs(1).M_Axi_AwValid, Regs(2).M_Axi_AwValid),
            M_Axi_WLast     => tmrVote(Regs(0).M_Axi_WLast, Regs(1).M_Axi_WLast, Regs(2).M_Axi_WLast),
            CmdRd_Ready     => tmrVote(Regs(0).CmdRd_Ready, Regs(1).CmdRd_Ready, Regs(2).CmdRd_Ready),
            Rd_Error        => tmrVote(Regs(0).Rd_Error, Regs(1).Rd_Error, Regs(2).Rd_Error),
            Rd_ErrorResp    => tmrVote(Regs(0).Rd_ErrorResp, Regs(1).Rd_ErrorResp, Regs(2).Rd_ErrorResp),
            Rd_Done         => tmrVote(Regs(0).Rd_Done, Regs(1).Rd_Done, Regs(2).Rd_Done),
            ReadTfGenState  => tmrVote(Regs(0).ReadTfGenState, Regs(1).ReadTfGenState, Regs(2).ReadTfGenState),
            RdAddr          => tmrVote(Regs(0).RdAddr, Regs(1).RdAddr, Regs(2).RdAddr),
            RdBeats         => tmrVote(Regs(0).RdBeats, Regs(1).RdBeats, Regs(2).RdBeats),
            RdLowLat        => tmrVote(Regs(0).RdLowLat, Regs(1).RdLowLat, Regs(2).RdLowLat),
            RdFixed         => tmrVote(Regs(0).RdFixed, Regs(1).RdFixed, Regs(2).RdFixed),
            RdMaxBeats      => tmrVote(Regs(0).RdMaxBeats, Regs(1).RdMaxBeats, Regs(2).RdMaxBeats),
            RdTfBeats       => tmrVote(Regs(0).RdTfBeats, Regs(1).RdTfBeats, Regs(2).RdTfBeats),
            RdTfVld         => tmrVote(Regs(0).RdTfVld, Regs(1).RdTfVld, Regs(2).RdTfVld),
            RdTfIsLast      => tmrVote(Regs(0).RdTfIsLast, Regs(1).RdTfIsLast, Regs(2).RdTfIsLast),
            ArFsm           => tmrVote(Regs(0).ArFsm, Regs(1).ArFsm, Regs(2).ArFsm),
            ArFsmRdy        => tmrVote(Regs(0).ArFsmRdy, Regs(1).ArFsmRdy, Regs(2).ArFsmRdy),
            ArCmdSent       => tmrVote(Regs(0).ArCmdSent, Regs(1).ArCmdSent, Regs(2).ArCmdSent),
            ArCmdSize       => tmrVote(Regs(0).ArCmdSize, Regs(1).ArCmdSize, Regs(2).ArCmdSize),
            ArCmdSizeMin1   => tmrVote(Regs(0).ArCmdSizeMin1, Regs(1).ArCmdSizeMin1, Regs(2).ArCmdSizeMin1),
            RDataFifoRead   => tmrVote(Regs(0).RDataFifoRead, Regs(1).RDataFifoRead, Regs(2).RDataFifoRead),
            RdRespError     => tmrVote(Regs(0).RdRespError, Regs(1).RdRespError, Regs(2).RdRespError),
            RdRespCode      => tmrVote(Regs(0).RdRespCode, Regs(1).RdRespCode, Regs(2).RdRespCode),
            RdOpenTrans     => tmrVote(Regs(0).RdOpenTrans, Regs(1).RdOpenTrans, Regs(2).RdOpenTrans),
            RdFifoSpaceFree => tmrVote(Regs(0).RdFifoSpaceFree, Regs(1).RdFifoSpaceFree, Regs(2).RdFifoSpaceFree),
            M_Axi_ArAddr    => tmrVote(Regs(0).M_Axi_ArAddr, Regs(1).M_Axi_ArAddr, Regs(2).M_Axi_ArAddr),
            M_Axi_ArLen     => tmrVote(Regs(0).M_Axi_ArLen, Regs(1).M_Axi_ArLen, Regs(2).M_Axi_ArLen),
            M_Axi_ArBurst   => tmrVote(Regs(0).M_Axi_ArBurst, Regs(1).M_Axi_ArBurst, Regs(2).M_Axi_ArBurst),
            M_Axi_ArValid   => tmrVote(Regs(0).M_Axi_ArValid, Regs(1).M_Axi_ArValid, Regs(2).M_Axi_ArValid)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- *** Instantiation Signals ***
    signal WrDataFifoORdy    : tmr_sl_t(Tmr_g'range);
    signal WrDataFifoOVld    : tmr_sl_t(Tmr_g'range);
    signal WrTransFifoInVld  : tmr_sl_t(Tmr_g'range);
    signal WrTransFifoIn     : tmr_slv_t(Tmr_g'range)(BeatsBits_c - 1 downto 0);
    signal WrTransFifoBeats  : tmr_slv_t(Tmr_g'range)(BeatsBits_c - 1 downto 0);
    signal WrTransFifoOutVld : tmr_sl_t(Tmr_g'range);
    signal WrRespIsLast      : tmr_sl_t(Tmr_g'range);
    signal WrRespFifoIn      : tmr_slv_t(Tmr_g'range)(0 downto 0);
    signal WrRespFifoOut     : tmr_slv_t(Tmr_g'range)(0 downto 0);
    signal WrRespFifoVld     : tmr_sl_t(Tmr_g'range);
    signal WrData_Rdy_I      : tmr_sl_t(Tmr_g'range);
    signal RdTransFifoInVld  : tmr_sl_t(Tmr_g'range);
    signal RdRespIsLast      : tmr_sl_t(Tmr_g'range);
    signal RdRespFifoIn      : tmr_slv_t(Tmr_g'range)(0 downto 0);
    signal RdRespFifoOut     : tmr_slv_t(Tmr_g'range)(0 downto 0);
    signal RdRespFifoVld     : tmr_sl_t(Tmr_g'range);
    signal RdDat_Vld_I       : tmr_sl_t(Tmr_g'range);
    signal RdRespLast        : tmr_sl_t(Tmr_g'range);
    signal M_Axi_RReady_I    : tmr_sl_t(Tmr_g'range);

    -- Registers that drive an instance
    signal WDataFifoRd : tmr_sl_t(Tmr_g'range);

    -- Synthesis attributes - keep the copies apart (no effect without TMR)
    attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
    attribute preserve of r                   : signal is Keep_c;
    attribute dont_merge of r                 : signal is Keep_c;
    attribute syn_preserve of r               : signal is KeepInt_c;
    attribute syn_keep of r_vote, r_next      : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_axi_master_simple_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Static Assertions ***
    assert AxiDataWidth_g mod 8 = 0
        report errorMessage(EntityName_c, "AxiDataWidth_g must be a multiple of 8")
        severity failure;

    assert isPower2(AxiDataWidth_g/8)
        report errorMessage(EntityName_c, "AxiDataWidth_g must be 2^X bytes")
        severity failure;

    assert UserTransactionSizeBits_g < AxiAddrWidth_g-log2(AxiDataWidth_g/8)
        report errorMessage(EntityName_c, "UserTransactionSizeBits_g must be smaller than AxiAddrWidth_g-log2(AxiDataWidth_g/8), see documentation")
        severity failure;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Runtime Assertions ***
        -- synthesis translate_off
        p_assert : process (Clk) is
        begin
            if rising_edge(Clk) then
                -- Unexpected read response
                if ImplRead_g and RdRespLast(copy) = '1' then
                    assert RdRespFifoVld(copy) = '1'
                        report errorMessage(EntityName_c, "Unexpected Read Response (RdRespFifo Empty)")
                        severity error;
                end if;
                -- Unexpected write response
                if ImplWrite_g and M_Axi_BValid(copy) = '1' then
                    assert WrRespFifoVld(copy) = '1'
                        report errorMessage(EntityName_c, "Unexpected Write Response (WrRespFifo Empty)")
                        severity error;
                end if;
            end if;
        end process;

        -- synthesis translate_on

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v            : TwoProcess_r;
            variable WrMax4kBeats_v  : unsigned(13 - UnusedAddrBits_c downto 0);
            variable RdMax4kBeats_v  : unsigned(13 - UnusedAddrBits_c downto 0);
            variable Stdlv9Bit_v     : std_logic_vector(8 downto 0);
            variable WDataTransfer_v : boolean;
            variable StartWBurst_v   : boolean := true;
        begin
            -- *** Keep two process variables stable ***
            c := r_vote(copy);
            v := c;

            -- *** Write Related Code ***
            if ImplWrite_g then

                -- Default Value
                WrMax4kBeats_v := (others => '0');

                -- Write Transfer Generation FSM
                case c.WriteTfGenState is
                    when Idle_s =>
                        v.CmdWr_Ready := '1';
                        if (c.CmdWr_Ready = '1') and (CmdWr_Valid(copy) = '1') then
                            v.CmdWr_Ready     := '0';
                            v.WrAddr          := unsigned(addrMasked(CmdWr_Addr(copy)));
                            v.WrBeats         := unsigned(CmdWr_Size(copy));
                            v.WrLowLat        := CmdWr_LowLat(copy);
                            v.WrFixed         := CmdWr_Fixed(copy);
                            v.WriteTfGenState := MaxCalc_s;
                        end if;

                    when MaxCalc_s =>
                        WrMax4kBeats_v := resize(unsigned('0' & not c.WrAddr(11 downto UnusedAddrBits_c)) + 1, WrMax4kBeats_v'length);
                        -- A FIXED burst accesses one address: no 4k limit
                        if c.WrFixed = '1' then
                            v.WrMaxBeats := to_unsigned(FixedMaxBeats_c, BeatsBits_c);
                        elsif WrMax4kBeats_v > AxiMaxBeats_g then
                            v.WrMaxBeats := to_unsigned(AxiMaxBeats_g, BeatsBits_c);
                        else
                            v.WrMaxBeats := resize(WrMax4kBeats_v, BeatsBits_c);
                        end if;
                        v.WriteTfGenState := GenTf_s;

                    when GenTf_s =>
                        if (c.WrMaxBeats < c.WrBeats) then
                            v.WrTfBeats  := c.WrMaxBeats;
                            v.WrTfIsLast := '0';
                        else
                            v.WrTfBeats  := resize(c.WrBeats, BeatsBits_c);
                            v.WrTfIsLast := '1';
                        end if;
                        v.WrTfVld         := '1';
                        v.WriteTfGenState := WriteTf_s;

                    when WriteTf_s =>
                        if (c.WrTfVld = '1') and (c.AwFsmRdy = '1') then
                            v.WrTfVld := '0';
                            v.WrBeats := c.WrBeats - resize(c.WrTfBeats, c.WrBeats'length);
                            -- Shift at address width: natural * unsigned would truncate the bytes per beat to the width of WrTfBeats
                            -- .. A FIXED burst keeps the address
                            if c.WrFixed = '0' then
                                v.WrAddr := c.WrAddr + shift_left(resize(c.WrTfBeats, v.WrAddr'length), UnusedAddrBits_c);
                            end if;
                            if c.WrTfIsLast = '1' then
                                v.WriteTfGenState := Idle_s;
                            else
                                v.WriteTfGenState := MaxCalc_s;
                            end if;
                        end if;

                    -- coverage off
                    when others => v.WriteTfGenState := Idle_s; -- unreachable code, safe recovery
                    -- coverage on

                end case;

                -- ADefault Value
                v.AwCmdSent := '0';

                -- AW generation FSM
                case c.AwFsm is
                    when Idle_s =>
                        -- Check WrTfVld first: WrTfBeats is not reset and undefined until the first transfer
                        if (c.WrTfVld = '1') and (c.WrOpenTrans < AxiMaxOpenTransactions_g) and
                           ((c.WrLowLat = '1') or (c.WrBeatsNoCmd >= signed('0' & c.WrTfBeats))) then
                            v.AwFsmRdy := '1';
                        end if;
                        if (c.AwFsmRdy = '1') and (c.WrTfVld = '1') then
                            v.AwFsmRdy      := '0';
                            v.M_Axi_AwAddr  := std_logic_vector(c.WrAddr);
                            Stdlv9Bit_v     := std_logic_vector(resize(c.WrTfBeats - 1, 9));
                            v.M_Axi_AwLen   := Stdlv9Bit_v(7 downto 0);
                            v.M_Axi_AwValid := '1';
                            v.AwFsm         := Wait_s;
                            v.AwCmdSent     := '1';
                            v.AwCmdSize     := c.WrTfBeats;
                            v.AwCmdSizeMin1 := c.WrTfBeats - 1;
                            if c.WrFixed = '1' then
                                v.M_Axi_AwBurst := AxiBurst_Fixed_c;
                            else
                                v.M_Axi_AwBurst := AxiBurst_Incr_c;
                            end if;
                        end if;

                    when Wait_s =>
                        if M_Axi_AwReady(copy) = '1' then
                            v.WrOpenTrans   := c.WrOpenTrans + 1;
                            v.M_Axi_AwValid := '0';
                            v.AwFsm         := Idle_s;
                        end if;

                    -- coverage off
                    when others => v.AwFsm := Idle_s; -- unreachable code, safe recovery
                    -- coverage on

                end case;

                -- Update counter for FIFO entries that were not yet announced in a command
                -- .. Implementation is a bit weird for timing optimization reasons.
                -- Use registered WDataFifoWrite: This helps with timing and it does not introduce any risk since
                -- .. the decrement is still done immediately, the increment is delayed by one clock cycle. So worst
                -- .. case a High-Latency transfer is delayed by one cycle which is acceptable.
                v.WDataFifoWrite := WrData_Rdy_I(copy) and Wr_Valid(copy);
                if c.AwCmdSent = '1' then
                    if c.WDataFifoWrite = '1' then
                        v.WrBeatsNoCmd := c.WrBeatsNoCmd - signed('0' & c.AwCmdSizeMin1); -- Decrement by size and increment by one (timing opt)
                    else
                        v.WrBeatsNoCmd := c.WrBeatsNoCmd - signed('0' & c.AwCmdSize);
                    end if;
                elsif c.WDataFifoWrite = '1' then
                    v.WrBeatsNoCmd := c.WrBeatsNoCmd + 1;
                end if;

                -- Default Values
                WDataTransfer_v := (c.WDataEna = '1') and (WrDataFifoOVld(copy) = '1') and (WrDataFifoORdy(copy) = '1');
                v.WDataFifoRd   := '0';
                StartWBurst_v   := false;

                -- W generation FSM
                case c.WFsm is
                    when Idle_s =>
                        if WrTransFifoOutVld(copy) = '1' then
                            StartWBurst_v := true;      -- shared code
                        end if;

                    when NonLast_s =>
                        if WDataTransfer_v then
                            if c.WDataBeats = 2 then
                                v.M_Axi_WLast := '1';
                                v.WFsm        := Last_s;
                            end if;
                            v.WDataBeats := c.WDataBeats - 1;
                        end if;

                    when Last_s =>
                        if WDataTransfer_v then
                            -- Immediately start next transfer
                            -- .. WDataFifoRd is checked to leave time for the FIFO to complete the read in case of single cycle transfers
                            if (WrTransFifoOutVld(copy) = '1') and (c.WDataFifoRd = '0') then
                                StartWBurst_v := true;    -- shared code
                            -- End of transfer without a next one back-to-back
                            else
                                v.WDataEna    := '0';
                                v.WFsm        := Idle_s;
                                v.M_Axi_WLast := '0';
                            end if;
                        end if;

                    -- coverage off
                    when others => v.WFsm := Idle_s; -- unreachable code, safe recovery
                    -- coverage on

                end case;

                -- implementation of shared code
                if StartWBurst_v then
                    v.WDataFifoRd := '1';
                    v.WDataEna    := '1';
                    v.WDataBeats  := unsigned(WrTransFifoBeats(copy));
                    if unsigned(WrTransFifoBeats(copy)) = 1 then
                        v.M_Axi_WLast := '1';
                        v.WFsm        := Last_s;
                    else
                        v.M_Axi_WLast := '0';
                        v.WFsm        := NonLast_s;
                    end if;
                end if;

                -- Default values
                v.Wr_Done      := '0';
                v.Wr_Error     := '0';
                v.Wr_ErrorResp := (others => '0');

                -- W response FSM
                -- The first response other than OKAY of a command is captured and reported with Wr_Error
                if M_Axi_BValid(copy) = '1' then
                    v.WrOpenTrans := v.WrOpenTrans - 1; -- Use v. because it may have been modified above and this modification has not to be overriden
                    if WrRespIsLast(copy) = '1' then
                        if c.WrRespError = '1' then
                            v.Wr_Error     := '1';
                            v.Wr_ErrorResp := c.WrRespCode;
                        elsif M_Axi_BResp(copy) /= AxiResp_Okay_c then
                            v.Wr_Error     := '1';
                            v.Wr_ErrorResp := M_Axi_BResp(copy);
                        else
                            v.Wr_Done := '1';
                        end if;
                        v.WrRespError := '0';
                    elsif M_Axi_BResp(copy) /= AxiResp_Okay_c and c.WrRespError = '0' then
                        v.WrRespError := '1';
                        v.WrRespCode  := M_Axi_BResp(copy);
                    end if;
                end if;

            end if;

            -- *** Read Related Code ***
            if ImplRead_g then

                -- Default Values
                RdMax4kBeats_v := (others => '0');

                -- Read generation FSM
                case c.ReadTfGenState is
                    when Idle_s =>
                        v.CmdRd_Ready := '1';
                        if (c.CmdRd_Ready = '1') and (CmdRd_Valid(copy) = '1') then
                            v.CmdRd_Ready    := '0';
                            v.RdAddr         := unsigned(addrMasked(CmdRd_Addr(copy)));
                            v.RdBeats        := unsigned(CmdRd_Size(copy));
                            v.RdLowLat       := CmdRd_LowLat(copy);
                            v.RdFixed        := CmdRd_Fixed(copy);
                            v.ReadTfGenState := MaxCalc_s;
                        end if;

                    when MaxCalc_s =>
                        RdMax4kBeats_v := resize(unsigned('0' & not c.RdAddr(11 downto UnusedAddrBits_c)) + 1, RdMax4kBeats_v'length);
                        -- A FIXED burst accesses one address: no 4k limit
                        if c.RdFixed = '1' then
                            v.RdMaxBeats := to_unsigned(FixedMaxBeats_c, BeatsBits_c);
                        elsif RdMax4kBeats_v > AxiMaxBeats_g then
                            v.RdMaxBeats := to_unsigned(AxiMaxBeats_g, BeatsBits_c);
                        else
                            v.RdMaxBeats := resize(RdMax4kBeats_v, BeatsBits_c);
                        end if;
                        v.ReadTfGenState := GenTf_s;

                    when GenTf_s =>
                        if (c.RdMaxBeats < c.RdBeats) then
                            v.RdTfBeats  := c.RdMaxBeats;
                            v.RdTfIsLast := '0';
                        else
                            v.RdTfBeats  := resize(c.RdBeats, BeatsBits_c);
                            v.RdTfIsLast := '1';
                        end if;
                        v.RdTfVld        := '1';
                        v.ReadTfGenState := WriteTf_s;

                    when WriteTf_s =>
                        if (c.RdTfVld = '1') and (c.ArFsmRdy = '1') then
                            v.RdTfVld := '0';
                            v.RdBeats := c.RdBeats - resize(c.RdTfBeats, c.RdBeats'length);
                            -- Shift at address width: natural * unsigned would truncate the bytes per beat to the width of RdTfBeats
                            -- .. A FIXED burst keeps the address
                            if c.RdFixed = '0' then
                                v.RdAddr := c.RdAddr + shift_left(resize(c.RdTfBeats, v.RdAddr'length), UnusedAddrBits_c);
                            end if;
                            if c.RdTfIsLast = '1' then
                                v.ReadTfGenState := Idle_s;
                            else
                                v.ReadTfGenState := MaxCalc_s;
                            end if;
                        end if;

                    -- coverage off
                    when others => v.ReadTfGenState := Idle_s; -- unreachable code, safe recovery
                    -- coverage on

                end case;

                -- Default Values
                v.ArCmdSent := '0';

                -- AR Generation FSM
                case c.ArFsm is
                    when Idle_s =>
                        -- Check RdTfVld first: RdTfBeats is not reset and undefined until the first transfer
                        if (c.RdTfVld = '1') and (c.RdOpenTrans < AxiMaxOpenTransactions_g) and
                           ((c.RdLowLat = '1') or (c.RdFifoSpaceFree >= signed('0' & c.RdTfBeats))) then
                            v.ArFsmRdy := '1';
                        end if;
                        if (c.ArFsmRdy = '1') and (c.RdTfVld = '1') then
                            v.ArFsmRdy      := '0';
                            v.M_Axi_ArAddr  := std_logic_vector(c.RdAddr);
                            Stdlv9Bit_v     := std_logic_vector(resize(c.RdTfBeats - 1, 9));
                            v.M_Axi_ArLen   := Stdlv9Bit_v(7 downto 0);
                            v.M_Axi_ArValid := '1';
                            v.ArFsm         := Wait_s;
                            v.ArCmdSent     := '1';
                            v.ArCmdSize     := c.RdTfBeats;
                            v.ArCmdSizeMin1 := c.RdTfBeats - 1;
                            if c.RdFixed = '1' then
                                v.M_Axi_ArBurst := AxiBurst_Fixed_c;
                            else
                                v.M_Axi_ArBurst := AxiBurst_Incr_c;
                            end if;
                        end if;

                    when Wait_s =>
                        if M_Axi_ArReady(copy) = '1' then
                            v.RdOpenTrans   := c.RdOpenTrans + 1;
                            v.M_Axi_ArValid := '0';
                            v.ArFsm         := Idle_s;
                        end if;

                    -- coverage off
                    when others => v.ArFsm := Idle_s; -- unreachable code, safe recovery
                    -- coverage on

                end case;

                -- Update counter for FIFO entries that were not yet announced in a command
                -- .. Implementation is a bit weird for timing optimization reasons.
                -- Use registered RDataFifoRead: This helps with timing and it does not introduce any risk since
                -- .. the decrement is still done immediately, the increment is delayed by one clock cycle. So worst
                -- .. case a High-Latency transfer is delayed by one cycle which is acceptable.
                v.RDataFifoRead := Rd_Ready(copy) and RdDat_Vld_I(copy);
                if c.ArCmdSent = '1' then
                    if c.RDataFifoRead = '1' then
                        v.RdFifoSpaceFree := c.RdFifoSpaceFree - signed('0' & c.ArCmdSizeMin1); -- Decrement by size and increment by one (timing opt)
                    else
                        v.RdFifoSpaceFree := c.RdFifoSpaceFree - signed('0' & c.ArCmdSize);
                    end if;
                elsif c.RDataFifoRead = '1' then
                    v.RdFifoSpaceFree := c.RdFifoSpaceFree + 1;
                end if;

                -- *** R Response Generation ***
                -- Default Values
                v.Rd_Done      := '0';
                v.Rd_Error     := '0';
                v.Rd_ErrorResp := (others => '0');

                -- FSM
                -- The first response other than OKAY of a command (any beat) is captured and reported with Rd_Error
                if RdRespLast(copy) = '1' then
                    v.RdOpenTrans := v.RdOpenTrans - 1; -- Use v. because it may have been modified above and this modification has not to be overriden
                    if RdRespIsLast(copy) = '1' then
                        if c.RdRespError = '1' then
                            v.Rd_Error     := '1';
                            v.Rd_ErrorResp := c.RdRespCode;
                        elsif M_Axi_RResp(copy) /= AxiResp_Okay_c then
                            v.Rd_Error     := '1';
                            v.Rd_ErrorResp := M_Axi_RResp(copy);
                        else
                            v.Rd_Done := '1';
                        end if;
                        v.RdRespError := '0';
                    elsif M_Axi_RResp(copy) /= AxiResp_Okay_c and c.RdRespError = '0' then
                        v.RdRespError := '1';
                        v.RdRespCode  := M_Axi_RResp(copy);
                    end if;
                -- An error on any other beat of a burst also leads to Rd_Error
                elsif (M_Axi_RValid(copy) = '1') and (M_Axi_RReady_I(copy) = '1') and (M_Axi_RResp(copy) /= AxiResp_Okay_c) and
                      c.RdRespError = '0' then
                    v.RdRespError := '1';
                    v.RdRespCode  := M_Axi_RResp(copy);
                end if;

            end if;

            -- *** Update Signal ***
            r_next(copy) <= v;
        end process;

        -- *** Outputs ***
        CmdWr_Ready(copy)   <= r_vote(copy).CmdWr_Ready;
        M_Axi_AwAddr(copy)  <= r_vote(copy).M_Axi_AwAddr;
        M_Axi_AwLen(copy)   <= r_vote(copy).M_Axi_AwLen;
        M_Axi_AwBurst(copy) <= r_vote(copy).M_Axi_AwBurst;
        M_Axi_AwValid(copy) <= r_vote(copy).M_Axi_AwValid;
        M_Axi_WLast(copy)   <= r_vote(copy).M_Axi_WLast;
        Wr_Done(copy)       <= r_vote(copy).Wr_Done;
        Wr_Error(copy)      <= r_vote(copy).Wr_Error;
        Wr_ErrorResp(copy)  <= r_vote(copy).Wr_ErrorResp;
        CmdRd_Ready(copy)   <= r_vote(copy).CmdRd_Ready;
        M_Axi_ArAddr(copy)  <= r_vote(copy).M_Axi_ArAddr;
        M_Axi_ArLen(copy)   <= r_vote(copy).M_Axi_ArLen;
        M_Axi_ArBurst(copy) <= r_vote(copy).M_Axi_ArBurst;
        M_Axi_ArValid(copy) <= r_vote(copy).M_Axi_ArValid;
        Rd_Done(copy)       <= r_vote(copy).Rd_Done;
        Rd_Error(copy)      <= r_vote(copy).Rd_Error;
        Rd_ErrorResp(copy)  <= r_vote(copy).Rd_ErrorResp;

        -- *** Constant Outputs ***
        M_Axi_AwSize(copy)  <= toUslv(log2(AxiDataWidth_g / 8), 3);
        M_Axi_ArSize(copy)  <= toUslv(log2(AxiDataWidth_g / 8), 3);
        M_Axi_AwCache(copy) <= "0011";              -- According AXI reference guide
        M_Axi_ArCache(copy) <= "0011";              -- According AXI reference guide
        M_Axi_AwProt(copy)  <= "000";               -- According AXI reference guide
        M_Axi_ArProt(copy)  <= "000";               -- According AXI reference guide
        M_Axi_AwLock(copy)  <= '0';                 -- Exclusive access support not implemented
        M_Axi_ArLock(copy)  <= '0';                 -- Exclusive access support not implemented
        M_Axi_BReady(copy)  <= '1' when ImplWrite_g else '0';

        -- Tie signals to ground if read not implemented
        g_nwrite : if not ImplWrite_g generate
            M_Axi_WStrb(copy)  <= (others => '0');
            M_Axi_WData(copy)  <= (others => '0');
            M_Axi_WValid(copy) <= '0';
            Wr_Ready(copy)     <= '0';
        end generate;

        -- Tie signals to ground if read not implemented
        g_nread : if not ImplRead_g generate
            M_Axi_RReady(copy) <= '0';
            Rd_Data(copy)      <= (others => '0');
            Rd_Valid(copy)     <= '0';
        end generate;

    end generate;

    -- *** Registered Process ***
    g_regp_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_reg : process (Clk) is
        begin
            if rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if Rst(Src_c) = '1' then
                    -- Write Related Registers
                    if ImplWrite_g then
                        r(i).CmdWr_Ready     <= '0';
                        r(i).WriteTfGenState <= Idle_s;
                        r(i).WrTfVld         <= '0';
                        r(i).AwFsm           <= Idle_s;
                        r(i).AwFsmRdy        <= '0';
                        r(i).AwCmdSent       <= '0';
                        r(i).M_Axi_AwValid   <= '0';
                        r(i).M_Axi_AwBurst   <= AxiBurst_Incr_c;
                        r(i).WDataFifoRd     <= '0';
                        r(i).WDataEna        <= '0';
                        r(i).WrOpenTrans     <= 0;
                        r(i).WrRespError     <= '0';
                        r(i).WrRespCode      <= (others => '0');
                        r(i).Wr_Done         <= '0';
                        r(i).Wr_Error        <= '0';
                        r(i).Wr_ErrorResp    <= (others => '0');
                        r(i).WrBeatsNoCmd    <= (others => '0');
                        r(i).WFsm            <= Idle_s;
                        r(i).WDataFifoWrite  <= '0';
                    end if;
                    -- Read Related Registers
                    if ImplRead_g then
                        r(i).CmdRd_Ready     <= '0';
                        r(i).ReadTfGenState  <= Idle_s;
                        r(i).RdTfVld         <= '0';
                        r(i).ArFsmRdy        <= '0';
                        r(i).ArCmdSent       <= '0';
                        r(i).M_Axi_ArValid   <= '0';
                        r(i).M_Axi_ArBurst   <= AxiBurst_Incr_c;
                        r(i).ArFsm           <= Idle_s;
                        r(i).RdOpenTrans     <= (others => '0');
                        r(i).RdRespError     <= '0';
                        r(i).RdRespCode      <= (others => '0');
                        r(i).Rd_Done         <= '0';
                        r(i).Rd_Error        <= '0';
                        r(i).Rd_ErrorResp    <= (others => '0');
                        r(i).RdFifoSpaceFree <= to_signed(DataFifoDepth_g, r(i).RdFifoSpaceFree'length);
                        r(i).RDataFifoRead   <= '0';
                    end if;
                end if;
            end if;
        end process;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Instantiations
    -----------------------------------------------------------------------------------------------

    -- *** Write FIFOs ***
    g_write : if ImplWrite_g generate

        g_copy : for copy in Tmr_g'range generate

            -- *** FIFO for data transfer FSM ***
            -- Generate Valid
            WrTransFifoInVld(copy) <= r_vote(copy).AwFsmRdy and r_vote(copy).WrTfVld;
            WrTransFifoIn(copy)    <= std_logic_vector(r_vote(copy).WrTfBeats);

            WDataFifoRd(copy) <= r_vote(copy).WDataFifoRd;

            WrRespFifoIn(copy)(0) <= r_vote(copy).WrTfIsLast;
            WrRespIsLast(copy)    <= WrRespFifoOut(copy)(0);

        end generate;

        -- Instance
        i_fifo_wr_trans : entity work.osh_base_fifo_sync_core
            generic map (
                Width_g       => BeatsBits_c,
                Depth_g       => AxiMaxOpenTransactions_g,
                RamBehavior_g => RamBehavior_g,
                RamStyle_g    => RamStyle_g,
                Tmr_g         => Tmr_g,
                RamTmr_g      => RamTmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Data   => WrTransFifoIn,
                In_Valid  => WrTransFifoInVld,
                In_Ready  => open,  -- Not required since maximum of open transactions is limitted
                Out_Data  => WrTransFifoBeats,
                Out_Valid => WrTransFifoOutVld,
                Out_Ready => WDataFifoRd
            );

        -- *** Write Data FIFO ***
        b_fifo_wr_data : block is
            signal InData  : tmr_slv_t(Tmr_g'range)(Wr_Data(0)'length + Wr_Be(0)'length - 1 downto 0);
            signal OutData : tmr_slv_t(Tmr_g'range)(Wr_Data(0)'length + Wr_Be(0)'length - 1 downto 0);
        begin

            g_copy : for copy in Tmr_g'range generate

                -- Assemble input
                InData(copy)(Wr_Data(copy)'high downto Wr_Data(copy)'low)                           <= Wr_Data(copy);
                InData(copy)(Wr_Data(copy)'high + Wr_Be(copy)'length downto Wr_Data(copy)'high + 1) <= Wr_Be(copy);

                -- Disassemble output
                M_Axi_WData(copy)    <= OutData(copy)(Wr_Data(copy)'high downto Wr_Data(copy)'low);
                M_Axi_WStrb(copy)    <= OutData(copy)(Wr_Data(copy)'high + Wr_Be(copy)'length downto Wr_Data(copy)'high + 1);
                M_Axi_WValid(copy)   <= WrDataFifoOVld(copy) and r_vote(copy).WDataEna;
                WrDataFifoORdy(copy) <= M_Axi_WReady(copy) and r_vote(copy).WDataEna;
                Wr_Ready(copy)       <= WrData_Rdy_I(copy);

            end generate;

            -- Instance
            i_fifo_wr_data : entity work.osh_base_fifo_sync_core
                generic map (
                    Width_g       => Wr_Data(0)'length + Wr_Be(0)'length,
                    Depth_g       => DataFifoDepth_g,
                    RamBehavior_g => RamBehavior_g,
                    RamStyle_g    => RamStyle_g,
                    Tmr_g         => Tmr_g,
                    RamTmr_g      => RamTmr_g
                )
                port map (
                    Clk       => Clk,
                    Rst       => Rst,
                    In_Data   => InData,
                    In_Valid  => Wr_Valid,
                    In_Ready  => WrData_Rdy_I,
                    Out_Data  => OutData,
                    Out_Valid => WrDataFifoOVld,
                    Out_Ready => WrDataFifoORdy
                );

        end block;

        -- FIFO for write response FSM
        i_fifo_wr_resp : entity work.osh_base_fifo_sync_core
            generic map (
                Width_g       => 1,
                Depth_g       => AxiMaxOpenTransactions_g,
                RamBehavior_g => RamBehavior_g,
                RamStyle_g    => RamStyle_g,
                Tmr_g         => Tmr_g,
                RamTmr_g      => RamTmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Data   => WrRespFifoIn,
                In_Valid  => WrTransFifoInVld,
                In_Ready  => open,  -- Not required since maximum of open transactions is limitted
                Out_Data  => WrRespFifoOut,
                Out_Valid => WrRespFifoVld,
                Out_Ready => M_Axi_BValid
            );

    end generate;

    -- *** Read FIFOs ***
    g_read : if ImplRead_g generate

        -- Read Data FIFO
        b_fifo_rd_data : block is
            signal InData  : tmr_slv_t(Tmr_g'range)(Rd_Data(0)'length downto 0);
            signal OutData : tmr_slv_t(Tmr_g'range)(Rd_Data(0)'length downto 0);
        begin

            g_copy : for copy in Tmr_g'range generate

                -- Assemble Input data
                InData(copy)(M_Axi_RData(copy)'high downto 0) <= M_Axi_RData(copy);
                -- Only forward last flag for the last burst of a user transfer (RdRespIsLast)
                InData(copy)(M_Axi_RData(copy)'high + 1) <= M_Axi_RLast(copy) and RdRespIsLast(copy);

                -- Disassemble Output data
                Rd_Data(copy)      <= OutData(copy)(Rd_Data(copy)'high downto 0);
                Rd_Last(copy)      <= OutData(copy)(Rd_Data(copy)'high+1);
                Rd_Valid(copy)     <= RdDat_Vld_I(copy);
                M_Axi_RReady(copy) <= M_Axi_RReady_I(copy);

            end generate;

            -- FIFO
            i_fifo_rd_data : entity work.osh_base_fifo_sync_core
                generic map (
                    Width_g       => Rd_Data(0)'length+1,
                    Depth_g       => DataFifoDepth_g,
                    RamBehavior_g => RamBehavior_g,
                    RamStyle_g    => RamStyle_g,
                    Tmr_g         => Tmr_g,
                    RamTmr_g      => RamTmr_g
                )
                port map (
                    Clk       => Clk,
                    Rst       => Rst,
                    In_Data   => InData,
                    In_Valid  => M_Axi_RValid,
                    In_Ready  => M_Axi_RReady_I,
                    Out_Data  => OutData,
                    Out_Valid => RdDat_Vld_I,
                    Out_Ready => Rd_Ready
                );

        end block;

        g_copy : for copy in Tmr_g'range generate

            -- Assemble FIFO input
            RdTransFifoInVld(copy) <= r_vote(copy).ArFsmRdy and r_vote(copy).RdTfVld;
            RdRespLast(copy)       <= M_Axi_RValid(copy) and M_Axi_RReady_I(copy) and M_Axi_RLast(copy);

            RdRespFifoIn(copy)(0) <= r_vote(copy).RdTfIsLast;
            RdRespIsLast(copy)    <= RdRespFifoOut(copy)(0);

        end generate;

        -- FIFO instance
        i_fifo_rd_resp : entity work.osh_base_fifo_sync_core
            generic map (
                Width_g       => 1,
                Depth_g       => AxiMaxOpenTransactions_g,
                RamBehavior_g => RamBehavior_g,
                RamStyle_g    => RamStyle_g,
                Tmr_g         => Tmr_g,
                RamTmr_g      => RamTmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Data   => RdRespFifoIn,
                In_Valid  => RdTransFifoInVld,
                In_Ready  => open,  -- Not required since maximum of open transactions is limitted
                Out_Data  => RdRespFifoOut,
                Out_Valid => RdRespFifoVld,
                Out_Ready => RdRespLast
            );

    end generate;

end architecture;
