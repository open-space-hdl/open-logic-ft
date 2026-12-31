---------------------------------------------------------------------------------------------------
-- Copyright (c) 2019 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a full AXI master. In contrast to osh_axi_master_simple,
-- this entity can do unaligned transfers and it supports different width for the
-- AXI interface than for the data interface. The AXI interface can be wider than
-- the data interface but not vice versa.
-- The flexibility of doing unaligned transfers is paid by lower performance for
-- very small transfers. There is an overhead of some clock cycles per command.
--
-- Documentation: doc/axi/osh_axi_master_full.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_axi_master_full of Open Logic.
-- Wrappers:
--   osh_axi_master_full              plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_axi_master_full_dtmr         ports with suffix _0/_1/_2, distributed TMR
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
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_axi_master_full_core is
    generic (
        -- AXI Configuration
        AxiAddrWidth_g            : positive range 12 to 64  := 32;
        AxiDataWidth_g            : positive range 8 to 1024 := 32;
        AxiMaxBeats_g             : positive range 1 to 256  := 256;
        AxiMaxOpenTransactions_g  : positive range 1 to 8    := 8;
        UserTransactionSizeBits_g : positive                 := 24;
        DataFifoDepth_g           : positive                 := 1024;
        UserDataWidth_g           : positive                 := 32;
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
        Wr_Data       : in    tmr_slv_t(Tmr_g'range)(UserDataWidth_g - 1 downto 0)           := (others => (others => '0'));
        Wr_Valid      : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0');
        Wr_Ready      : out   tmr_sl_t(Tmr_g'range);
        -- Read Data
        Rd_Data       : out   tmr_slv_t(Tmr_g'range)(UserDataWidth_g - 1 downto 0);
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
architecture rtl of osh_axi_master_full_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant EntityName_c  : string  := "osh_axi_master_full";
    constant AxiBytes_c    : natural := AxiDataWidth_g / 8;
    constant DataBytes_c   : natural := UserDataWidth_g / 8;
    -- Byte offset within an AXI word: at least one bit, so that 8-bit AXI data has no null range (offset 0)
    constant OffsBits_c    : positive := max(log2(AxiBytes_c), 1);
    -- AXI words of a transfer (the beat count of osh_axi_master_simple): an unaligned transfer of up to
    -- 2**UserTransactionSizeBits_g-1 bytes touches up to 2**(UserTransactionSizeBits_g-log2(AxiBytes_c))+1 words
    constant AxiSizeBits_c : positive := max(UserTransactionSizeBits_g - log2(AxiBytes_c) + 1, 2);

    -- *** Type ***
    type WriteCmdFsm_t is (Idle_s, Calc_s, Apply_s);
    type WriteWconvFsm_t is (Idle_s, Transfer_s);
    type WriteAlignFsm_t is (Idle_s, Transfer_s, Last_s);
    type ReadCmdFsm_t is (Idle_s, Apply_s);
    type ReadDataFsm_t is (Idle_s, Transfer_s, Wait_s);

    -- *** Functions ***
    function alignedAddr (Addr : in unsigned(AxiAddrWidth_g-1 downto 0))
    return unsigned is
        variable Addr_v : unsigned(Addr'range) := (others => '0');
    begin
        Addr_v(Addr'left downto log2(AxiBytes_c)) := Addr(Addr'left downto log2(AxiBytes_c));
        return Addr_v;
    end function;

    function byteOffset (Addr : in unsigned(AxiAddrWidth_g-1 downto 0))
    return unsigned is
    begin
        -- For 8-bit AXI data the slice is a null range, resize returns zero
        return resize(Addr(log2(AxiBytes_c) - 1 downto 0), OffsBits_c);
    end function;

    -- *** Two Process Record ***
    type TwoProcess_r is record
        -- *** Write Related Registers ***
        WrCmdFsm        : WriteCmdFsm_t;
        WrLastAddr      : unsigned(AxiAddrWidth_g - 1 downto 0);
        CmdWr_Ready     : std_logic;
        AxiWrCmd_Addr   : std_logic_vector(AxiAddrWidth_g - 1 downto 0);
        AxiWrCmd_Size   : std_logic_vector(AxiSizeBits_c - 1 downto 0);
        WrAlignCmdSize  : std_logic_vector(AxiSizeBits_c - 1 downto 0);
        AxiWrCmd_LowLat : std_logic;
        AxiWrCmd_Fixed  : std_logic;
        AxiWrCmd_Vld    : std_logic;
        WrWconvStart    : std_logic;
        WrAlignStart    : std_logic;
        WrWconvFsm      : WriteWconvFsm_t;
        WrWordsDone     : unsigned(UserTransactionSizeBits_g - 1 downto 0);
        WrDataWordsCmd  : unsigned(UserTransactionSizeBits_g - 1 downto 0);
        WrDataWordsWc   : unsigned(UserTransactionSizeBits_g - 1 downto 0);
        WrAlignFsm      : WriteAlignFsm_t;
        WrAlignReg      : std_logic_vector(AxiDataWidth_g * 2 - 1 downto 0);
        WrAlignBe       : std_logic_vector(AxiBytes_c * 2 - 1 downto 0);
        WrShift         : unsigned(OffsBits_c - 1 downto 0);
        WrAlignShift    : unsigned(OffsBits_c - 1 downto 0);
        WrAlignVld      : std_logic;
        AxiWordCnt      : unsigned(UserTransactionSizeBits_g - 1 downto 0);
        WrLastBe        : std_logic_vector(AxiBytes_c - 1 downto 0);
        WrAlignLastBe   : std_logic_vector(AxiBytes_c - 1 downto 0);
        WrAlignLast     : std_logic;

        -- *** Read Related Registers ***
        RdCmdFsm        : ReadCmdFsm_t;
        RdLastAddr      : unsigned(AxiAddrWidth_g - 1 downto 0);
        RdFirstAddrOffs : unsigned(OffsBits_c - 1 downto 0);
        CmdRd_Ready     : std_logic;
        AxiRdCmd_Addr   : std_logic_vector(AxiAddrWidth_g - 1 downto 0);
        AxiRdCmd_LowLat : std_logic;
        AxiRdCmd_Fixed  : std_logic;
        AxiRdCmd_Vld    : std_logic;
        AxiRdCmd_Size   : std_logic_vector(AxiSizeBits_c - 1 downto 0);
        RdFirstBe       : std_logic_vector(AxiBytes_c - 1 downto 0);
        RdLastBe        : std_logic_vector(AxiBytes_c - 1 downto 0);
        RdStart         : std_logic;
        RdDataFsm       : ReadDataFsm_t;
        RdDataEna       : std_logic;
        RdDatFirstBe    : std_logic_vector(AxiBytes_c - 1 downto 0);
        RdDatLastBe     : std_logic_vector(AxiBytes_c - 1 downto 0);
        RdDataWords     : unsigned(AxiSizeBits_c - 1 downto 0);
        RdCurrentWord   : unsigned(UserTransactionSizeBits_g - 1 downto 0);
        RdShift         : unsigned(OffsBits_c - 1 downto 0);
        RdLowIdx        : unsigned(log2(AxiBytes_c) downto 0);
        RdAlignShift    : unsigned(OffsBits_c - 1 downto 0);
        RdAlignLowIdx   : unsigned(log2(AxiBytes_c) downto 0);
        RdAlignByteVld  : std_logic_vector(AxiBytes_c * 2 - 1 downto 0);
        RdAlignReg      : std_logic_vector(AxiDataWidth_g * 2 - 1 downto 0);
        RdAlignLast     : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : WriteCmdFsm_t) return WriteCmdFsm_t is
    begin
        return WriteCmdFsm_t'val(tmrVote(WriteCmdFsm_t'pos(a), WriteCmdFsm_t'pos(b), WriteCmdFsm_t'pos(c)));
    end function;

    function tmrVote (a, b, c : WriteWconvFsm_t) return WriteWconvFsm_t is
    begin
        return WriteWconvFsm_t'val(tmrVote(WriteWconvFsm_t'pos(a), WriteWconvFsm_t'pos(b), WriteWconvFsm_t'pos(c)));
    end function;

    function tmrVote (a, b, c : WriteAlignFsm_t) return WriteAlignFsm_t is
    begin
        return WriteAlignFsm_t'val(tmrVote(WriteAlignFsm_t'pos(a), WriteAlignFsm_t'pos(b), WriteAlignFsm_t'pos(c)));
    end function;

    function tmrVote (a, b, c : ReadCmdFsm_t) return ReadCmdFsm_t is
    begin
        return ReadCmdFsm_t'val(tmrVote(ReadCmdFsm_t'pos(a), ReadCmdFsm_t'pos(b), ReadCmdFsm_t'pos(c)));
    end function;

    function tmrVote (a, b, c : ReadDataFsm_t) return ReadDataFsm_t is
    begin
        return ReadDataFsm_t'val(tmrVote(ReadDataFsm_t'pos(a), ReadDataFsm_t'pos(b), ReadDataFsm_t'pos(c)));
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            WrCmdFsm        => tmrVote(Regs(0).WrCmdFsm, Regs(1).WrCmdFsm, Regs(2).WrCmdFsm),
            WrLastAddr      => tmrVote(Regs(0).WrLastAddr, Regs(1).WrLastAddr, Regs(2).WrLastAddr),
            CmdWr_Ready     => tmrVote(Regs(0).CmdWr_Ready, Regs(1).CmdWr_Ready, Regs(2).CmdWr_Ready),
            AxiWrCmd_Addr   => tmrVote(Regs(0).AxiWrCmd_Addr, Regs(1).AxiWrCmd_Addr, Regs(2).AxiWrCmd_Addr),
            AxiWrCmd_Size   => tmrVote(Regs(0).AxiWrCmd_Size, Regs(1).AxiWrCmd_Size, Regs(2).AxiWrCmd_Size),
            WrAlignCmdSize  => tmrVote(Regs(0).WrAlignCmdSize, Regs(1).WrAlignCmdSize, Regs(2).WrAlignCmdSize),
            AxiWrCmd_LowLat => tmrVote(Regs(0).AxiWrCmd_LowLat, Regs(1).AxiWrCmd_LowLat, Regs(2).AxiWrCmd_LowLat),
            AxiWrCmd_Fixed  => tmrVote(Regs(0).AxiWrCmd_Fixed, Regs(1).AxiWrCmd_Fixed, Regs(2).AxiWrCmd_Fixed),
            AxiWrCmd_Vld    => tmrVote(Regs(0).AxiWrCmd_Vld, Regs(1).AxiWrCmd_Vld, Regs(2).AxiWrCmd_Vld),
            WrWconvStart    => tmrVote(Regs(0).WrWconvStart, Regs(1).WrWconvStart, Regs(2).WrWconvStart),
            WrAlignStart    => tmrVote(Regs(0).WrAlignStart, Regs(1).WrAlignStart, Regs(2).WrAlignStart),
            WrWconvFsm      => tmrVote(Regs(0).WrWconvFsm, Regs(1).WrWconvFsm, Regs(2).WrWconvFsm),
            WrWordsDone     => tmrVote(Regs(0).WrWordsDone, Regs(1).WrWordsDone, Regs(2).WrWordsDone),
            WrDataWordsCmd  => tmrVote(Regs(0).WrDataWordsCmd, Regs(1).WrDataWordsCmd, Regs(2).WrDataWordsCmd),
            WrDataWordsWc   => tmrVote(Regs(0).WrDataWordsWc, Regs(1).WrDataWordsWc, Regs(2).WrDataWordsWc),
            WrAlignFsm      => tmrVote(Regs(0).WrAlignFsm, Regs(1).WrAlignFsm, Regs(2).WrAlignFsm),
            WrAlignReg      => tmrVote(Regs(0).WrAlignReg, Regs(1).WrAlignReg, Regs(2).WrAlignReg),
            WrAlignBe       => tmrVote(Regs(0).WrAlignBe, Regs(1).WrAlignBe, Regs(2).WrAlignBe),
            WrShift         => tmrVote(Regs(0).WrShift, Regs(1).WrShift, Regs(2).WrShift),
            WrAlignShift    => tmrVote(Regs(0).WrAlignShift, Regs(1).WrAlignShift, Regs(2).WrAlignShift),
            WrAlignVld      => tmrVote(Regs(0).WrAlignVld, Regs(1).WrAlignVld, Regs(2).WrAlignVld),
            AxiWordCnt      => tmrVote(Regs(0).AxiWordCnt, Regs(1).AxiWordCnt, Regs(2).AxiWordCnt),
            WrLastBe        => tmrVote(Regs(0).WrLastBe, Regs(1).WrLastBe, Regs(2).WrLastBe),
            WrAlignLastBe   => tmrVote(Regs(0).WrAlignLastBe, Regs(1).WrAlignLastBe, Regs(2).WrAlignLastBe),
            WrAlignLast     => tmrVote(Regs(0).WrAlignLast, Regs(1).WrAlignLast, Regs(2).WrAlignLast),
            RdCmdFsm        => tmrVote(Regs(0).RdCmdFsm, Regs(1).RdCmdFsm, Regs(2).RdCmdFsm),
            RdLastAddr      => tmrVote(Regs(0).RdLastAddr, Regs(1).RdLastAddr, Regs(2).RdLastAddr),
            RdFirstAddrOffs => tmrVote(Regs(0).RdFirstAddrOffs, Regs(1).RdFirstAddrOffs, Regs(2).RdFirstAddrOffs),
            CmdRd_Ready     => tmrVote(Regs(0).CmdRd_Ready, Regs(1).CmdRd_Ready, Regs(2).CmdRd_Ready),
            AxiRdCmd_Addr   => tmrVote(Regs(0).AxiRdCmd_Addr, Regs(1).AxiRdCmd_Addr, Regs(2).AxiRdCmd_Addr),
            AxiRdCmd_LowLat => tmrVote(Regs(0).AxiRdCmd_LowLat, Regs(1).AxiRdCmd_LowLat, Regs(2).AxiRdCmd_LowLat),
            AxiRdCmd_Fixed  => tmrVote(Regs(0).AxiRdCmd_Fixed, Regs(1).AxiRdCmd_Fixed, Regs(2).AxiRdCmd_Fixed),
            AxiRdCmd_Vld    => tmrVote(Regs(0).AxiRdCmd_Vld, Regs(1).AxiRdCmd_Vld, Regs(2).AxiRdCmd_Vld),
            AxiRdCmd_Size   => tmrVote(Regs(0).AxiRdCmd_Size, Regs(1).AxiRdCmd_Size, Regs(2).AxiRdCmd_Size),
            RdFirstBe       => tmrVote(Regs(0).RdFirstBe, Regs(1).RdFirstBe, Regs(2).RdFirstBe),
            RdLastBe        => tmrVote(Regs(0).RdLastBe, Regs(1).RdLastBe, Regs(2).RdLastBe),
            RdStart         => tmrVote(Regs(0).RdStart, Regs(1).RdStart, Regs(2).RdStart),
            RdDataFsm       => tmrVote(Regs(0).RdDataFsm, Regs(1).RdDataFsm, Regs(2).RdDataFsm),
            RdDataEna       => tmrVote(Regs(0).RdDataEna, Regs(1).RdDataEna, Regs(2).RdDataEna),
            RdDatFirstBe    => tmrVote(Regs(0).RdDatFirstBe, Regs(1).RdDatFirstBe, Regs(2).RdDatFirstBe),
            RdDatLastBe     => tmrVote(Regs(0).RdDatLastBe, Regs(1).RdDatLastBe, Regs(2).RdDatLastBe),
            RdDataWords     => tmrVote(Regs(0).RdDataWords, Regs(1).RdDataWords, Regs(2).RdDataWords),
            RdCurrentWord   => tmrVote(Regs(0).RdCurrentWord, Regs(1).RdCurrentWord, Regs(2).RdCurrentWord),
            RdShift         => tmrVote(Regs(0).RdShift, Regs(1).RdShift, Regs(2).RdShift),
            RdLowIdx        => tmrVote(Regs(0).RdLowIdx, Regs(1).RdLowIdx, Regs(2).RdLowIdx),
            RdAlignShift    => tmrVote(Regs(0).RdAlignShift, Regs(1).RdAlignShift, Regs(2).RdAlignShift),
            RdAlignLowIdx   => tmrVote(Regs(0).RdAlignLowIdx, Regs(1).RdAlignLowIdx, Regs(2).RdAlignLowIdx),
            RdAlignByteVld  => tmrVote(Regs(0).RdAlignByteVld, Regs(1).RdAlignByteVld, Regs(2).RdAlignByteVld),
            RdAlignReg      => tmrVote(Regs(0).RdAlignReg, Regs(1).RdAlignReg, Regs(2).RdAlignReg),
            RdAlignLast     => tmrVote(Regs(0).RdAlignLast, Regs(1).RdAlignLast, Regs(2).RdAlignLast)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- *** Instantiation Signals ***
    signal WrPl_Data     : tmr_slv_t(Tmr_g'range)(UserDataWidth_g - 1 downto 0);
    signal WrPl_Vld      : tmr_sl_t(Tmr_g'range);
    signal AxiWrCmd_Rdy  : tmr_sl_t(Tmr_g'range);
    signal AxiWrDat_Rdy  : tmr_sl_t(Tmr_g'range);
    signal AxiWrDat_Data : tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0);
    signal WrPl_Rdy      : tmr_sl_t(Tmr_g'range);
    signal AxiWrDat_Be   : tmr_slv_t(Tmr_g'range)(AxiBytes_c - 1 downto 0);
    signal WrWconvEna    : tmr_sl_t(Tmr_g'range);
    signal WrWconv_Vld   : tmr_sl_t(Tmr_g'range);
    signal WrWconv_Rdy   : tmr_sl_t(Tmr_g'range);
    signal WrWconv_Last  : tmr_sl_t(Tmr_g'range);
    signal WrData_Vld    : tmr_sl_t(Tmr_g'range);
    signal WrData_Data   : tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0);
    signal WrData_Last   : tmr_sl_t(Tmr_g'range);
    signal WrData_We     : tmr_slv_t(Tmr_g'range)(AxiBytes_c / DataBytes_c - 1 downto 0);
    signal WrData_Rdy    : tmr_sl_t(Tmr_g'range);
    signal WrDataEna     : tmr_sl_t(Tmr_g'range);
    signal AxiRdCmd_Rdy  : tmr_sl_t(Tmr_g'range);
    signal AxiRdDat_Rdy  : tmr_sl_t(Tmr_g'range);
    signal AxiRdDat_Vld  : tmr_sl_t(Tmr_g'range);
    signal AxiRdDat_Data : tmr_slv_t(Tmr_g'range)(AxiDataWidth_g - 1 downto 0);
    signal AxiRdDat_Last : tmr_sl_t(Tmr_g'range);
    signal RdPl_Rdy      : tmr_sl_t(Tmr_g'range);
    signal RdPl_Data     : tmr_slv_t(Tmr_g'range)(UserDataWidth_g - 1 downto 0);
    signal RdPl_Vld      : tmr_sl_t(Tmr_g'range);
    signal RdPl_Last     : tmr_sl_t(Tmr_g'range);

    -- Registers that drive an instance
    signal AxiWrCmd_Addr   : tmr_slv_t(Tmr_g'range)(AxiAddrWidth_g - 1 downto 0);
    signal AxiWrCmd_Size   : tmr_slv_t(Tmr_g'range)(AxiSizeBits_c - 1 downto 0);
    signal AxiWrCmd_LowLat : tmr_sl_t(Tmr_g'range);
    signal AxiWrCmd_Fixed  : tmr_sl_t(Tmr_g'range);
    signal AxiWrCmd_Vld    : tmr_sl_t(Tmr_g'range);
    signal AxiRdCmd_Addr   : tmr_slv_t(Tmr_g'range)(AxiAddrWidth_g - 1 downto 0);
    signal AxiRdCmd_Size   : tmr_slv_t(Tmr_g'range)(AxiSizeBits_c - 1 downto 0);
    signal AxiRdCmd_LowLat : tmr_sl_t(Tmr_g'range);
    signal AxiRdCmd_Fixed  : tmr_sl_t(Tmr_g'range);
    signal AxiRdCmd_Vld    : tmr_sl_t(Tmr_g'range);
    signal WrAlignVld      : tmr_sl_t(Tmr_g'range);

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
        report "osh_axi_master_full_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Assertions ***
    assert isPower2(AxiDataWidth_g/8)
        report errorMessage(EntityName_c, "AxiDataWidth_g must be a power of two of bytes")
        severity failure;

    assert UserDataWidth_g mod 8 = 0
        report errorMessage(EntityName_c, "UserDataWidth_g must be a multiple of 8")
        severity failure;

    assert AxiDataWidth_g mod UserDataWidth_g = 0
        report errorMessage(EntityName_c, "AxiDataWidth_g must be a multiple of UserDataWidth_g")
        severity failure;

    assert AxiSizeBits_c < AxiAddrWidth_g - log2(AxiBytes_c)
        report errorMessage(EntityName_c, "UserTransactionSizeBits_g must be smaller than AxiAddrWidth_g-1, see documentation")
        severity failure;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v           : TwoProcess_r;
            variable WriteBe_v      : std_logic_vector(AxiBytes_c - 1 downto 0);
            variable RdAlignReady_v : std_logic;
            variable RdLowIdxInt_v  : integer range 0 to AxiBytes_c;
            variable RdDatBe_v      : std_logic_vector(AxiBytes_c - 1 downto 0);
            variable CmdWrAddr_v    : unsigned(AxiAddrWidth_g - 1 downto 0);
            variable CmdRdAddr_v    : unsigned(AxiAddrWidth_g - 1 downto 0);
            variable StartWconv_v   : boolean;
            variable StartAlign_v   : boolean;
            variable StartRd_v      : boolean;
        begin
            -- *** Keep two process variables stable ***
            c := r_vote(copy);
            v := c;

            -- *** Write Related Code ***
            if ImplWrite_g then

                -- *** Command FSM ***
                -- A command sets a start flag for the width conversion FSM and one for the alignment FSM as soon as its
                -- parameters are calculated. Each FSM takes the parameters of the command when it is done with the
                -- previous one, so the commands follow each other without a gap. The AXI command is handed to
                -- osh_axi_master_simple independently: in high-latency mode that entity takes the next command only
                -- after the data of the current one, so the data of a command can reach it before the command. The
                -- next command is accepted when both FSMs took the current one and its AXI command is handed over.
                v.AxiWrCmd_Vld := '0';

                case c.WrCmdFsm is

                    when Idle_s =>
                        -- A FIXED command starts at the AXI word of its address (the low address bits are ignored)
                        if CmdWr_Fixed(copy) = '1' then
                            CmdWrAddr_v := alignedAddr(unsigned(CmdWr_Addr(copy)));
                        else
                            CmdWrAddr_v := unsigned(CmdWr_Addr(copy));
                        end if;
                        -- Handshake: CmdWr_Ready is low in the first cycle after the reset and while a start is pending
                        if (c.CmdWr_Ready = '1') and (CmdWr_Valid(copy) = '1') then
                            v.WrLastAddr := CmdWrAddr_v + unsigned(CmdWr_Size(copy)) - 1;
                            if (DataBytes_c = 1) or (unsigned(CmdWr_Size(copy)(log2(DataBytes_c) - 1 downto 0)) = 0) then
                                v.WrDataWordsCmd := resize(unsigned(CmdWr_Size(copy)(CmdWr_Size(copy)'high downto log2(DataBytes_c))),
                                                           UserTransactionSizeBits_g);
                            else
                                -- Resize before the increment: 2**(UserTransactionSizeBits_g-log2(DataBytes_c)) words need one bit more than the slice
                                v.WrDataWordsCmd := resize(unsigned(CmdWr_Size(copy)(CmdWr_Size(copy)'high downto log2(DataBytes_c))),
                                                           UserTransactionSizeBits_g) + 1;
                            end if;
                            v.AxiWrCmd_Addr   := std_logic_vector(alignedAddr(CmdWrAddr_v));
                            v.WrShift         := byteOffset(CmdWrAddr_v);
                            v.AxiWrCmd_LowLat := CmdWr_LowLat(copy);
                            v.AxiWrCmd_Fixed  := CmdWr_Fixed(copy);
                            v.WrCmdFsm        := Calc_s;
                        end if;

                    when Calc_s =>
                        v.WrWconvStart  := '1';
                        v.WrAlignStart  := '1';
                        v.WrCmdFsm      := Apply_s;
                        v.AxiWrCmd_Size := std_logic_vector(resize(shift_right(alignedAddr(c.WrLastAddr) - unsigned(c.AxiWrCmd_Addr), log2(AxiBytes_c)) + 1,
                                                                   AxiSizeBits_c));

                        -- Calculate byte enables for last word
                        for byte in 0 to AxiBytes_c - 1 loop
                            if byteOffset(c.WrLastAddr) >= byte then
                                v.WrLastBe(byte) := '1';
                            else
                                v.WrLastBe(byte) := '0';
                            end if;
                        end loop;

                    when Apply_s =>
                        if AxiWrCmd_Rdy(copy) = '1' then
                            v.AxiWrCmd_Vld := '1';
                            v.WrCmdFsm     := Idle_s;
                        end if;

                    -- coverage off
                    when others => v.WrCmdFsm := Idle_s; -- unreachable code, safe recovery
                    -- coverage on

                end case;

                -- The parameters of a command stay until both data FSMs took them
                if (c.WrCmdFsm = Idle_s) and (v.WrCmdFsm = Idle_s) and (c.WrWconvStart = '0') and (c.WrAlignStart = '0') then
                    v.CmdWr_Ready := '1';
                else
                    v.CmdWr_Ready := '0';
                end if;

                -- *** Width Conversion FSM ***
                WrWconvEna(copy)   <= '0';
                WrWconv_Last(copy) <= '0';
                StartWconv_v       := false;

                case c.WrWconvFsm is
                    when Idle_s =>
                        StartWconv_v := c.WrWconvStart = '1';

                    -- Execute transfer
                    when Transfer_s =>
                        WrWconvEna(copy) <= '1';
                        if c.WrWordsDone = c.WrDataWordsWc then
                            WrWconv_Last(copy) <= '1';
                        end if;
                        if (WrWconv_Rdy(copy) = '1') and (WrPl_Vld(copy) = '1') then
                            v.WrWordsDone := c.WrWordsDone + 1;
                            if c.WrWordsDone = c.WrDataWordsWc then
                                v.WrWconvFsm := Idle_s;
                                -- The next command follows directly
                                StartWconv_v := c.WrWconvStart = '1';
                            end if;
                        end if;

                    -- coverage off
                    when others => v.WrWconvFsm := Idle_s; -- unreachable code, safe recovery
                    -- coverage on
                end case;

                -- Take the parameters of the next command
                if StartWconv_v then
                    v.WrWconvStart  := '0';
                    v.WrWordsDone   := to_unsigned(1, v.WrWordsDone'length);
                    v.WrDataWordsWc := c.WrDataWordsCmd;
                    v.WrWconvFsm    := Transfer_s;
                end if;

                -- *** Alignment FSM ***
                -- Initial values
                WrDataEna(copy) <= '0';
                StartAlign_v    := false;

                -- Word- to Byte-Enable conversion
                for i in 0 to AxiBytes_c - 1 loop
                    WriteBe_v(i) := WrData_We(copy)(i / DataBytes_c);
                end loop;

                -- FSM
                case c.WrAlignFsm is
                    when Idle_s =>
                        v.WrAlignVld := '0';
                        StartAlign_v := c.WrAlignStart = '1';

                    -- Move data from the FIFO to AXI
                    when Transfer_s =>
                        -- No words from the width converter while the residual word is flushed: the words of the next
                        -- command may already wait there
                        WrDataEna(copy) <= not c.WrAlignLast;
                        if (AxiWrDat_Rdy(copy) = '1') and ((WrData_Vld(copy) = '1') or (c.WrAlignLast = '1')) then
                            -- Don't add new byte enables on last data flushing
                            if c.WrAlignLast = '1' then
                                WriteBe_v := (others => '0');
                            end if;
                            -- Shift
                            v.WrAlignReg(AxiDataWidth_g - 1 downto 0) := c.WrAlignReg(c.WrAlignReg'left downto AxiDataWidth_g);
                            v.WrAlignBe(AxiBytes_c - 1 downto 0)      := c.WrAlignBe(c.WrAlignBe'left downto AxiBytes_c);
                            -- New Data
                            v.WrAlignReg((to_integer(c.WrAlignShift) + AxiBytes_c) * 8 - 1 downto to_integer(c.WrAlignShift) * 8) := WrData_Data(copy);
                            v.WrAlignBe(to_integer(c.WrAlignShift) + AxiBytes_c - 1 downto to_integer(c.WrAlignShift))            := WriteBe_v;
                            -- Flow control
                            v.WrAlignVld := '1';
                            v.AxiWordCnt := c.AxiWordCnt + 1;
                            -- Force last data out
                            v.WrAlignLast := WrData_Last(copy);
                            if c.AxiWordCnt = unsigned(c.WrAlignCmdSize) then
                                v.WrAlignBe(AxiBytes_c - 1 downto 0) := v.WrAlignBe(AxiBytes_c - 1 downto 0) and c.WrAlignLastBe;
                                if c.WrAlignStart = '1' then
                                    -- The next command follows directly: its first word enters with the next accepted beat
                                    StartAlign_v := true;
                                else
                                    v.WrAlignFsm := Last_s;
                                end if;
                            end if;
                        elsif AxiWrDat_Rdy(copy) = '1' then
                            v.WrAlignVld := '0';
                        end if;

                    -- Wait for the last beat te be accepted without reading more data from the FIFO
                    when Last_s =>
                        v.WrAlignVld := '1';
                        if AxiWrDat_Rdy(copy) = '1' then
                            v.WrAlignVld := '0';
                            v.WrAlignFsm := Idle_s;
                            StartAlign_v := c.WrAlignStart = '1';
                        end if;

                    -- coverage off
                    when others => v.WrAlignFsm := Idle_s; -- unreachable code, safe recovery
                    -- coverage on
                end case;

                -- Take the parameters of the next command
                if StartAlign_v then
                    -- The bytes above the last word of the previous command lie beyond its end
                    v.WrAlignReg(v.WrAlignReg'left downto AxiDataWidth_g) := (others => '0');
                    v.WrAlignBe(v.WrAlignBe'left downto AxiBytes_c)       := (others => '0');
                    v.WrAlignStart                                        := '0';
                    v.AxiWordCnt                                          := to_unsigned(1, v.AxiWordCnt'length);
                    v.WrAlignLast                                         := '0';
                    v.WrAlignShift                                        := c.WrShift;
                    v.WrAlignCmdSize                                      := c.AxiWrCmd_Size;
                    v.WrAlignLastBe                                       := c.WrLastBe;
                    v.WrAlignFsm                                          := Transfer_s;
                end if;

            end if;

            -- *** Read Related Code ***
            if ImplRead_g then

                -- *** Variables ***
                RdLowIdxInt_v  := to_integer(c.RdAlignLowIdx);
                RdAlignReady_v := c.RdDataEna;

                -- Vivado workaround
                for i in 0 to AxiBytes_c loop
                    if i = RdLowIdxInt_v then
                        -- no new data fits into shifter, even if output is ready. This only happens for user width < axi width
                        if (DataBytes_c < AxiBytes_c) and (unsigned(c.RdAlignByteVld(c.RdAlignByteVld'high downto i + DataBytes_c)) /= 0) then
                            RdAlignReady_v := '0';
                        -- if output is ready, new data can be accepted (back-to-back)
                        elsif unsigned(c.RdAlignByteVld(c.RdAlignByteVld'high downto i)) /= 0 and RdPl_Rdy(copy) = '0' then
                            RdAlignReady_v := '0';
                        end if;
                    end if;
                end loop;

                -- *** Command FSM ***
                -- A command handed to osh_axi_master_simple sets the start flag of the data FSM, which takes the
                -- parameters when the alignment register is free of the previous command. The next command is accepted
                -- when the data FSM took it.
                v.AxiRdCmd_Vld := '0';

                case c.RdCmdFsm is
                    when Idle_s =>
                        -- A FIXED command starts at the AXI word of its address (the low address bits are ignored)
                        if CmdRd_Fixed(copy) = '1' then
                            CmdRdAddr_v := alignedAddr(unsigned(CmdRd_Addr(copy)));
                        else
                            CmdRdAddr_v := unsigned(CmdRd_Addr(copy));
                        end if;
                        -- Handshake: CmdRd_Ready is low in the first cycle after the reset and while a start is pending
                        if (c.CmdRd_Ready = '1') and (CmdRd_Valid(copy) = '1') then
                            v.RdLastAddr      := CmdRdAddr_v + unsigned(CmdRd_Size(copy)) - 1;
                            v.RdFirstAddrOffs := byteOffset(CmdRdAddr_v);
                            v.AxiRdCmd_Addr   := std_logic_vector(alignedAddr(CmdRdAddr_v));
                            v.AxiRdCmd_LowLat := CmdRd_LowLat(copy);
                            v.AxiRdCmd_Fixed  := CmdRd_Fixed(copy);
                            v.RdShift         := byteOffset(CmdRdAddr_v);
                            v.RdLowIdx        := to_unsigned(AxiBytes_c, v.RdLowIdx'length) - byteOffset(CmdRdAddr_v);
                            v.RdCmdFsm        := Apply_s;
                        end if;

                    -- Send AXI command when core is ready
                    when Apply_s =>
                        if AxiRdCmd_Rdy(copy) = '1' then
                            v.AxiRdCmd_Vld  := '1';
                            v.RdStart       := '1';
                            v.RdCmdFsm      := Idle_s;
                            v.AxiRdCmd_Size := std_logic_vector(resize(shift_right(alignedAddr(c.RdLastAddr) - unsigned(c.AxiRdCmd_Addr), log2(AxiBytes_c)) + 1,
                                                                       AxiSizeBits_c));

                            -- Calculate byte enables for last byte
                            for byte in 0 to AxiBytes_c - 1 loop
                                if byteOffset(c.RdLastAddr) >= byte then
                                    v.RdLastBe(byte) := '1';
                                else
                                    v.RdLastBe(byte) := '0';
                                end if;
                            end loop;

                            -- Calculate byte enables for first byte
                            for byte in 0 to AxiBytes_c - 1 loop
                                if c.RdFirstAddrOffs <= byte then
                                    v.RdFirstBe(byte) := '1';
                                else
                                    v.RdFirstBe(byte) := '0';
                                end if;
                            end loop;

                        end if;

                    -- coverage off
                    when others => v.RdCmdFsm := Idle_s; -- unreachable code, safe recovery
                    -- coverage on
                end case;

                -- The parameters of a command stay until the data FSM took them
                if (c.RdCmdFsm = Idle_s) and (v.RdCmdFsm = Idle_s) and (c.RdStart = '0') then
                    v.CmdRd_Ready := '1';
                else
                    v.CmdRd_Ready := '0';
                end if;

                -- *** Data FSM ***
                v.RdDataEna := '0';
                RdDatBe_v   := (others => '1');
                StartRd_v   := false;

                case c.RdDataFsm is
                    when Idle_s =>
                        StartRd_v := c.RdStart = '1';

                    when Transfer_s =>
                        v.RdDataEna := '1';
                        if c.RdCurrentWord = 1 then
                            RdDatBe_v := RdDatBe_v and c.RdDatFirstBe;
                        end if;
                        if c.RdCurrentWord = c.RdDataWords then
                            RdDatBe_v := RdDatBe_v and c.RdDatLastBe;
                        end if;
                        if (RdAlignReady_v = '1') and (AxiRdDat_Vld(copy) = '1') and (c.RdDataEna = '1') then
                            v.RdCurrentWord := c.RdCurrentWord + 1;
                            if c.RdCurrentWord = c.RdDataWords then
                                v.RdDataEna := '0';
                                v.RdDataFsm := Wait_s;
                            end if;
                        end if;

                    -- Wait until the last bytes leave the alignment register (no AXI data is taken in this state, so the
                    -- register shifts whenever the output is ready)
                    when Wait_s =>
                        if (unsigned(c.RdAlignByteVld(c.RdAlignByteVld'high downto DataBytes_c)) = 0) and
                           ((RdPl_Rdy(copy) = '1') or (unsigned(c.RdAlignByteVld(DataBytes_c - 1 downto 0)) = 0)) then
                            v.RdDataFsm := Idle_s;
                            -- The next command follows directly
                            StartRd_v := c.RdStart = '1';
                        end if;

                    -- coverage off
                    when others => v.RdDataFsm := Idle_s; -- unreachable code, safe recovery
                    -- coverage on
                end case;

                -- Take the parameters of the next command
                if StartRd_v then
                    v.RdStart       := '0';
                    v.RdDatFirstBe  := c.RdFirstBe;
                    v.RdDatLastBe   := c.RdLastBe;
                    v.RdDataWords   := unsigned(c.AxiRdCmd_Size);
                    v.RdCurrentWord := to_unsigned(1, v.RdCurrentWord'length);
                    v.RdAlignShift  := c.RdShift;
                    v.RdAlignLowIdx := c.RdLowIdx;
                    v.RdDataFsm     := Transfer_s;
                    v.RdDataEna     := '1';
                end if;

                -- *** Data Alignment ***
                AxiRdDat_Rdy(copy) <= RdAlignReady_v;
                RdPl_Vld(copy)     <= '0';
                -- shift
                if (RdPl_Rdy(copy) = '1') and (RdAlignReady_v = '0' or AxiRdDat_Vld(copy) = '1' or c.RdAlignLast = '1') then
                    -- Shift is only done if data can be consumed (RdPl_Rdy) and either no new data is required for the next shift (RdAlignReady_v = '0'),
                    -- .. the data is available (AxiRdDat_Vld = '1') or we are at the end of a transfer (r.RdAlignLast = '1')
                    v.RdAlignReg     := zerosVector(UserDataWidth_g) & c.RdAlignReg(c.RdAlignReg'left downto UserDataWidth_g);
                    v.RdAlignByteVld := zerosVector(DataBytes_c) & c.RdAlignByteVld(c.RdAlignByteVld'left downto DataBytes_c);
                    if c.RdAlignLast = '1' then
                        RdPl_Vld(copy) <= or c.RdAlignByteVld(DataBytes_c - 1 downto 0);
                    else
                        RdPl_Vld(copy) <= and c.RdAlignByteVld(DataBytes_c - 1 downto 0);
                    end if;
                end if;
                -- get new data
                if RdAlignReady_v = '1' and AxiRdDat_Vld(copy) = '1' then
                    v.RdAlignReg(RdLowIdxInt_v * 8 + AxiDataWidth_g - 1 downto RdLowIdxInt_v * 8) := AxiRdDat_Data(copy);
                    v.RdAlignByteVld(RdLowIdxInt_v + AxiBytes_c - 1 downto RdLowIdxInt_v)         := RdDatBe_v;
                    v.RdAlignLast                                                                 := AxiRdDat_Last(copy);
                end if;

                -- Send data to FIFO (assert Last when no more data is available after this beat)
                RdPl_Last(copy) <= c.RdAlignLast and not (or c.RdAlignByteVld(c.RdAlignByteVld'high downto DataBytes_c));
                RdPl_Data(copy) <= c.RdAlignReg(UserDataWidth_g - 1 downto 0);

            end if;

            -- *** Update Signal ***
            r_next(copy) <= v;
        end process;

        -- *** Outputs ***
        CmdWr_Ready(copy) <= r_vote(copy).CmdWr_Ready;
        CmdRd_Ready(copy) <= r_vote(copy).CmdRd_Ready;

        -------------------------------------------------------------------------------------------
        -- Instantiations
        -------------------------------------------------------------------------------------------
        -- AXI Master Interface
        AxiWrDat_Data(copy) <= r_vote(copy).WrAlignReg(AxiDataWidth_g - 1 downto 0);
        AxiWrDat_Be(copy)   <= r_vote(copy).WrAlignBe(AxiBytes_c - 1 downto 0);

        AxiWrCmd_Addr(copy)   <= r_vote(copy).AxiWrCmd_Addr;
        AxiWrCmd_Size(copy)   <= r_vote(copy).AxiWrCmd_Size;
        AxiWrCmd_LowLat(copy) <= r_vote(copy).AxiWrCmd_LowLat;
        AxiWrCmd_Fixed(copy)  <= r_vote(copy).AxiWrCmd_Fixed;
        AxiWrCmd_Vld(copy)    <= r_vote(copy).AxiWrCmd_Vld;
        AxiRdCmd_Addr(copy)   <= r_vote(copy).AxiRdCmd_Addr;
        AxiRdCmd_Size(copy)   <= r_vote(copy).AxiRdCmd_Size;
        AxiRdCmd_LowLat(copy) <= r_vote(copy).AxiRdCmd_LowLat;
        AxiRdCmd_Fixed(copy)  <= r_vote(copy).AxiRdCmd_Fixed;
        AxiRdCmd_Vld(copy)    <= r_vote(copy).AxiRdCmd_Vld;
        WrAlignVld(copy)      <= r_vote(copy).WrAlignVld;

        g_nwrite : if not ImplWrite_g generate
            Wr_Ready(copy) <= '0';
        end generate;

        g_nread : if not ImplRead_g generate
            Rd_Valid(copy) <= '0';
            Rd_Data(copy)  <= (others => '0');
            Rd_Last(copy)  <= '0';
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
                    -- *** Write Related Registers ***
                    if ImplWrite_g then
                        r(i).WrCmdFsm     <= Idle_s;
                        r(i).CmdWr_Ready  <= '0';
                        r(i).AxiWrCmd_Vld <= '0';
                        r(i).WrWconvFsm   <= Idle_s;
                        r(i).WrWconvStart <= '0';
                        r(i).WrAlignStart <= '0';
                        r(i).WrAlignFsm   <= Idle_s;
                        r(i).WrAlignVld   <= '0';
                    end if;
                    -- *** Read Related Registers ***
                    if ImplRead_g then
                        r(i).RdCmdFsm       <= Idle_s;
                        r(i).CmdRd_Ready    <= '0';
                        r(i).AxiRdCmd_Vld   <= '0';
                        r(i).RdDataFsm      <= Idle_s;
                        r(i).RdStart        <= '0';
                        r(i).RdDataEna      <= '0';
                        r(i).RdAlignByteVld <= (others => '0');
                        -- Converted to an integer in every cycle, loaded at the start of each read
                        r(i).RdAlignLowIdx <= (others => '0');
                    end if;
                end if;
            end if;
        end process;

    end generate;

    i_axi : entity work.osh_axi_master_simple_core
        generic map (
            AxiAddrWidth_g            => AxiAddrWidth_g,
            AxiDataWidth_g            => AxiDataWidth_g,
            AxiMaxBeats_g             => AxiMaxBeats_g,
            AxiMaxOpenTransactions_g  => AxiMaxOpenTransactions_g,
            UserTransactionSizeBits_g => AxiSizeBits_c,
            DataFifoDepth_g           => DataFifoDepth_g,
            ImplRead_g                => ImplRead_g,
            ImplWrite_g               => ImplWrite_g,
            RamBehavior_g             => RamBehavior_g,
            RamStyle_g                => RamStyle_g,
            Tmr_g                     => Tmr_g,
            RamTmr_g                  => RamTmr_g
        )
        port map (
            -- Control Signals
            Clk           => Clk,
            Rst           => Rst,
            -- User Command Interface
            CmdWr_Addr    => AxiWrCmd_Addr,
            CmdWr_Size    => AxiWrCmd_Size,
            CmdWr_LowLat  => AxiWrCmd_LowLat,
            CmdWr_Fixed   => AxiWrCmd_Fixed,
            CmdWr_Valid   => AxiWrCmd_Vld,
            CmdWr_Ready   => AxiWrCmd_Rdy,
            -- User Command Interface
            CmdRd_Addr    => AxiRdCmd_Addr,
            CmdRd_Size    => AxiRdCmd_Size,
            CmdRd_LowLat  => AxiRdCmd_LowLat,
            CmdRd_Fixed   => AxiRdCmd_Fixed,
            CmdRd_Valid   => AxiRdCmd_Vld,
            CmdRd_Ready   => AxiRdCmd_Rdy,
            -- Write Data
            Wr_Data       => AxiWrDat_Data,
            Wr_Be         => AxiWrDat_Be,
            Wr_Valid      => WrAlignVld,
            Wr_Ready      => AxiWrDat_Rdy,
            -- Read Data
            Rd_Data       => AxiRdDat_Data,
            Rd_Valid      => AxiRdDat_Vld,
            Rd_Ready      => AxiRdDat_Rdy,
            Rd_Last       => AxiRdDat_Last,
            -- Response
            Wr_Done       => Wr_Done,
            Wr_Error      => Wr_Error,
            Wr_ErrorResp  => Wr_ErrorResp,
            Rd_Done       => Rd_Done,
            Rd_Error      => Rd_Error,
            Rd_ErrorResp  => Rd_ErrorResp,
            -- AXI Address Write Channel
            M_Axi_AwAddr  => M_Axi_AwAddr,
            M_Axi_AwLen   => M_Axi_AwLen,
            M_Axi_AwSize  => M_Axi_AwSize,
            M_Axi_AwBurst => M_Axi_AwBurst,
            M_Axi_AwLock  => M_Axi_AwLock,
            M_Axi_AwCache => M_Axi_AwCache,
            M_Axi_AwProt  => M_Axi_AwProt,
            M_Axi_AwValid => M_Axi_AwValid,
            M_Axi_AwReady => M_Axi_AwReady,
            -- AXI Write Data Channel
            M_Axi_WData   => M_Axi_WData,
            M_Axi_WStrb   => M_Axi_WStrb,
            M_Axi_WLast   => M_Axi_WLast,
            M_Axi_WValid  => M_Axi_WValid,
            M_Axi_WReady  => M_Axi_WReady,
            -- AXI Write Response Channel
            M_Axi_BResp   => M_Axi_BResp,
            M_Axi_BValid  => M_Axi_BValid,
            M_Axi_BReady  => M_Axi_BReady,
            -- AXI Read Address Channel
            M_Axi_ArAddr  => M_Axi_ArAddr,
            M_Axi_ArLen   => M_Axi_ArLen,
            M_Axi_ArSize  => M_Axi_ArSize,
            M_Axi_ArBurst => M_Axi_ArBurst,
            M_Axi_ArLock  => M_Axi_ArLock,
            M_Axi_ArCache => M_Axi_ArCache,
            M_Axi_ArProt  => M_Axi_ArProt,
            M_Axi_ArValid => M_Axi_ArValid,
            M_Axi_ArReady => M_Axi_ArReady,
            -- AXI Read Data Channel
            M_Axi_RData   => M_Axi_RData,
            M_Axi_RResp   => M_Axi_RResp,
            M_Axi_RLast   => M_Axi_RLast,
            M_Axi_RValid  => M_Axi_RValid,
            M_Axi_RReady  => M_Axi_RReady
        );

    -- *** Write Releated Code ***
    g_write : if ImplWrite_g generate

        g_copy : for copy in Tmr_g'range generate

            -- Write Data pipeline stage (for improved timing)
            WrPl_Rdy(copy) <= WrWconv_Rdy(copy) and WrWconvEna(copy);

            -- Write Data With Conversion
            WrWconv_Vld(copy) <= WrWconvEna(copy) and WrPl_Vld(copy);
            WrData_Rdy(copy)  <= AxiWrDat_Rdy(copy) and WrDataEna(copy);

        end generate;

        i_pl_wr_data : entity work.osh_base_pl_stage_core
            generic map (
                Width_g => UserDataWidth_g,
                Tmr_g   => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Data   => Wr_Data,
                In_Valid  => Wr_Valid,
                In_Ready  => Wr_Ready,
                Out_Data  => WrPl_Data,
                Out_Valid => WrPl_Vld,
                Out_Ready => WrPl_Rdy
            );

        i_wc_wr : entity work.osh_base_wconv_n2xn_core
            generic map (
                InWidth_g  => UserDataWidth_g,
                OutWidth_g => AxiDataWidth_g,
                Tmr_g      => Tmr_g
            )
            port map (
                Clk         => Clk,
                Rst         => Rst,
                In_Valid    => WrWconv_Vld,
                In_Ready    => WrWconv_Rdy,
                In_Data     => WrPl_Data,
                In_Last     => WrWconv_Last,
                Out_Valid   => WrData_Vld,
                Out_Ready   => WrData_Rdy,
                Out_Data    => WrData_Data,
                Out_Last    => WrData_Last,
                Out_WordEna => WrData_We
            );

    end generate;

    -- *** Read Releated Code ***
    g_read : if ImplRead_g generate
        signal InData  : tmr_slv_t(Tmr_g'range)(UserDataWidth_g downto 0);
        signal OutData : tmr_slv_t(Tmr_g'range)(UserDataWidth_g downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            -- Input assembly
            InData(copy) <= RdPl_Last(copy) & RdPl_Data(copy);

            -- Output disassembly
            Rd_Last(copy) <= OutData(copy)(UserDataWidth_g);
            Rd_Data(copy) <= OutData(copy)(UserDataWidth_g-1 downto 0);

        end generate;

        -- Instance
        i_pl_rd_data : entity work.osh_base_pl_stage_core
            generic map (
                Width_g => UserDataWidth_g+1,
                Tmr_g   => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Data   => InData,
                In_Valid  => RdPl_Vld,
                In_Ready  => RdPl_Rdy,
                Out_Data  => OutData,
                Out_Valid => Rd_Valid,
                Out_Ready => Rd_Ready
            );

    end generate;

end architecture;
