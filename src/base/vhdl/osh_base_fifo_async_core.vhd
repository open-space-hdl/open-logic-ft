---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a very basic asynchronous FIFO. The clocks can be fully asynchronous
-- (unrelated). It  has optional level- and almost-full/empty ports.
--
-- Documentation: doc/base/osh_base_fifo_async.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_fifo_async of Open Logic.
-- Wrappers:
--   osh_base_fifo_async              plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_fifo_async_dtmr         ports with suffix _0/_1/_2, distributed TMR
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
entity osh_base_fifo_async_core is
    generic (
        Width_g         : positive;
        Depth_g         : positive;  -- must be power of two
        AlmFullOn_g     : boolean               := false;
        AlmFullLevel_g  : natural               := 0;
        AlmEmptyOn_g    : boolean               := false;
        AlmEmptyLevel_g : natural               := 0;
        RamStyle_g      : string                := "auto";
        RamBehavior_g   : string                := "RBW";
        ReadyRstState_g : std_logic             := '1';
        Optimization_g  : string                := "SPEED";  -- SPEED or LATENCY
        SyncStages_g    : positive range 2 to 4 := 2;
        Tmr_g           : tmr_mode_t            := TmrNone_c;
        RamTmr_g        : boolean               := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Input interface
        In_Clk       : in    std_logic;
        In_Rst       : in    tmr_sl_t(Tmr_g'range);
        In_RstOut    : out   tmr_sl_t(Tmr_g'range);
        In_Data      : in    tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
        In_Valid     : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Ready     : out   tmr_sl_t(Tmr_g'range);
        -- Input Status
        In_Full      : out   tmr_sl_t(Tmr_g'range);
        In_Empty     : out   tmr_sl_t(Tmr_g'range);
        In_AlmFull   : out   tmr_sl_t(Tmr_g'range);
        In_AlmEmpty  : out   tmr_sl_t(Tmr_g'range);
        In_Level     : out   tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g+1)-1 downto 0);
        -- Output Interface
        Out_Clk      : in    std_logic;
        Out_Rst      : in    tmr_sl_t(Tmr_g'range);
        Out_RstOut   : out   tmr_sl_t(Tmr_g'range);
        Out_Data     : out   tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
        Out_Valid    : out   tmr_sl_t(Tmr_g'range);
        Out_Ready    : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        -- Output Status
        Out_Full     : out   tmr_sl_t(Tmr_g'range);
        Out_Empty    : out   tmr_sl_t(Tmr_g'range);
        Out_AlmFull  : out   tmr_sl_t(Tmr_g'range);
        Out_AlmEmpty : out   tmr_sl_t(Tmr_g'range);
        Out_Level    : out   tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g+1)-1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_fifo_async_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    constant EntityName_c   : string   := "osh_base_fifo_async";
    constant AddrWidth_c    : positive := log2ceil(Depth_g)+1;
    constant RamAddrWidth_c : positive := log2ceil(Depth_g);

    type TwoProcessIn_r is record
        WrAddr     : unsigned(AddrWidth_c-1 downto 0); -- One additional bit for full/empty detection
        WrAddrGray : std_logic_vector(AddrWidth_c-1 downto 0);
        RdAddr     : unsigned(AddrWidth_c-1 downto 0);
        WrAddrReg  : unsigned(AddrWidth_c-1 downto 0);
        RamWr      : std_logic;
        DataReg    : std_logic_vector(Width_g-1 downto 0);
    end record;

    type TwoProcessOut_r is record
        RdAddr     : unsigned(AddrWidth_c-1 downto 0); -- One additional bit for full/empty detection
        RdAddrGray : std_logic_vector(AddrWidth_c-1 downto 0);
        WrAddr     : unsigned(AddrWidth_c-1 downto 0);
        OutLevel   : unsigned(AddrWidth_c-1 downto 0);
    end record;

    constant TwoProcessInInit_c : TwoProcessIn_r := (
        WrAddr     => (others => '0'),
        WrAddrGray => (others => '0'),
        RdAddr     => (others => '0'),
        WrAddrReg  => (others => '0'),
        RamWr      => '0',
        DataReg    => (others => '0')
    );

    constant TwoProcessOutInit_c : TwoProcessOut_r := (
        RdAddr     => (others => '0'),
        RdAddrGray => (others => '0'),
        WrAddr     => (others => '0'),
        OutLevel   => (others => '0')
    );

    type TwoProcessIn_t is array (natural range <>) of TwoProcessIn_r;

    function vote (
        Regs   : TwoProcessIn_t;
        Bypass : std_logic) return TwoProcessIn_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            WrAddr     => tmrVote(Regs(0).WrAddr, Regs(1).WrAddr, Regs(2).WrAddr),
            WrAddrGray => tmrVote(Regs(0).WrAddrGray, Regs(1).WrAddrGray, Regs(2).WrAddrGray),
            RdAddr     => tmrVote(Regs(0).RdAddr, Regs(1).RdAddr, Regs(2).RdAddr),
            WrAddrReg  => tmrVote(Regs(0).WrAddrReg, Regs(1).WrAddrReg, Regs(2).WrAddrReg),
            RamWr      => tmrVote(Regs(0).RamWr, Regs(1).RamWr, Regs(2).RamWr),
            DataReg    => tmrVote(Regs(0).DataReg, Regs(1).DataReg, Regs(2).DataReg)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal ri      : TwoProcessIn_t(0 to RegCopies_c - 1) := (others => TwoProcessInInit_c);
    signal ri_vote : TwoProcessIn_t(Tmr_g'range);
    signal ri_next : TwoProcessIn_t(Tmr_g'range);

    type TwoProcessOut_t is array (natural range <>) of TwoProcessOut_r;

    function vote (
        Regs   : TwoProcessOut_t;
        Bypass : std_logic) return TwoProcessOut_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            RdAddr     => tmrVote(Regs(0).RdAddr, Regs(1).RdAddr, Regs(2).RdAddr),
            RdAddrGray => tmrVote(Regs(0).RdAddrGray, Regs(1).RdAddrGray, Regs(2).RdAddrGray),
            WrAddr     => tmrVote(Regs(0).WrAddr, Regs(1).WrAddr, Regs(2).WrAddr),
            OutLevel   => tmrVote(Regs(0).OutLevel, Regs(1).OutLevel, Regs(2).OutLevel)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal ro      : TwoProcessOut_t(0 to RegCopies_c - 1) := (others => TwoProcessOutInit_c);
    signal ro_vote : TwoProcessOut_t(Tmr_g'range);
    signal ro_next : TwoProcessOut_t(Tmr_g'range);

    signal RstInInt     : tmr_sl_t(Tmr_g'range);
    signal RstOutInt    : tmr_sl_t(Tmr_g'range);
    signal RamRdAddr    : tmr_slv_t(Tmr_g'range)(RamAddrWidth_c-1 downto 0);
    signal RamWrAddr    : tmr_slv_t(Tmr_g'range)(RamAddrWidth_c-1 downto 0);
    signal RamWr        : tmr_sl_t(Tmr_g'range);
    signal RamWrData    : tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
    signal WrAddrGray   : tmr_slv_t(Tmr_g'range)(AddrWidth_c-1 downto 0);
    signal RdAddrGray   : tmr_slv_t(Tmr_g'range)(AddrWidth_c-1 downto 0);
    signal WrAddrGrayIn : tmr_slv_t(Tmr_g'range)(AddrWidth_c-1 downto 0);
    signal RdAddrGrayIn : tmr_slv_t(Tmr_g'range)(AddrWidth_c-1 downto 0);

    -- Synthesis attributes - keep the copies apart (no effect without TMR)
    attribute dont_touch of ri, ri_vote, ri_next : signal is Keep_c;
    attribute dont_touch of ro, ro_vote, ro_next : signal is Keep_c;
    attribute preserve of ri                     : signal is Keep_c;
    attribute preserve of ro                     : signal is Keep_c;
    attribute dont_merge of ri                   : signal is Keep_c;
    attribute dont_merge of ro                   : signal is Keep_c;
    attribute syn_preserve of ri                 : signal is KeepInt_c;
    attribute syn_preserve of ro                 : signal is KeepInt_c;
    attribute syn_keep of ri_vote, ri_next       : signal is KeepInt_c;
    attribute syn_keep of ro_vote, ro_next       : signal is KeepInt_c;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_fifo_async_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    assert log2(Depth_g) = log2ceil(Depth_g)
        report errorMessage(EntityName_c, "only power of two Depth_g is allowed")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        ri_vote(copy) <= vote(ri, Bypass(copy));
        ro_vote(copy) <= vote(ro, Bypass(copy));

        p_comb : process (all) is
            variable ci, vi    : TwoProcessIn_r;
            variable co, vo    : TwoProcessOut_r;
            variable InLevel_v : unsigned(log2ceil(Depth_g) downto 0);
        begin
            -- *** hold variables stable ***
            ci := ri_vote(copy);
            vi := ci;
            co := ro_vote(copy);
            vo := co;

            -- *** Write Side ***
            -- Defaults
            In_Ready(copy)    <= '0';
            In_Full(copy)     <= '0';
            In_Empty(copy)    <= '0';
            In_AlmFull(copy)  <= '0';
            In_AlmEmpty(copy) <= '0';
            vi.RamWr          := '0';

            -- Level Detection
            InLevel_v      := ci.WrAddr - ci.RdAddr;
            In_Level(copy) <= std_logic_vector(InLevel_v);

            -- Full
            -- if InLevel_v = Depth_g then --> Below if-condition implements this in a more timing optimal way
            -- .. by avoiding relying on the carry chain for InLevel_v. Equivalence is given becasue FIFO
            -- .. depth is power of two.
            if (ci.WrAddr(ci.WrAddr'left) /= ci.RdAddr(ci.RdAddr'left)) and
               (ci.WrAddr(ci.WrAddr'left-1 downto 0) = ci.RdAddr(ci.RdAddr'left-1 downto 0)) then
                In_Full(copy) <= '1';
            else
                In_Ready(copy) <= '1';
                -- Execute Write
                if In_Valid(copy) = '1' then
                    vi.WrAddr := ci.WrAddr + 1;
                    vi.RamWr  := '1';
                end if;
            end if;
            -- Artificially keep InRdy low during reset if required
            if (ReadyRstState_g = '0') and (RstInInt(copy) = '1') then
                In_Ready(copy) <= '0';
            end if;

            -- Status Detection
            if InLevel_v = 0 then
                In_Empty(copy) <= '1';
            end if;
            if InLevel_v >= AlmFullLevel_g and AlmFullOn_g then
                In_AlmFull(copy) <= '1';
            end if;
            if InLevel_v <= AlmEmptyLevel_g and AlmEmptyOn_g then
                In_AlmEmpty(copy) <= '1';
            end if;

            -- Pipeline registers for speed optimization
            vi.WrAddrReg := ci.WrAddr;
            vi.DataReg   := In_Data(copy);

            -- *** Read Side ***
            -- Defaults
            Out_Valid(copy)    <= '0';
            Out_Full(copy)     <= '0';
            Out_Empty(copy)    <= '0';
            Out_AlmFull(copy)  <= '0';
            Out_AlmEmpty(copy) <= '0';

            -- Level Detection
            if co.WrAddr = co.RdAddr then
                vo.OutLevel := (others => '0');
            else
                vo.OutLevel := co.WrAddr - co.RdAddr;
                if (Out_Ready(copy) = '1') and (co.OutLevel /= 0) then
                    vo.OutLevel := vo.OutLevel - 1;
                end if;
            end if;
            Out_Level(copy) <= std_logic_vector(co.OutLevel);

            -- Empty
            if co.OutLevel = 0 then
                Out_Empty(copy) <= '1';
            else
                Out_Valid(copy) <= '1';
                -- Execute read
                if Out_Ready(copy) = '1' then
                    vo.RdAddr := co.RdAddr + 1;
                end if;
            end if;
            RamRdAddr(copy) <= std_logic_vector(vo.RdAddr(log2ceil(Depth_g) - 1 downto 0));

            -- Status Detection
            if co.OutLevel = Depth_g then
                Out_Full(copy) <= '1';
            end if;
            if co.OutLevel >= AlmFullLevel_g and AlmFullOn_g then
                Out_AlmFull(copy) <= '1';
            end if;
            if co.OutLevel <= AlmEmptyLevel_g and AlmEmptyOn_g then
                Out_AlmEmpty(copy) <= '1';
            end if;

            -- *** Address Clock domain crossings ***
            -- Bin->Gray is simple, can be done without additional FF
            vi.WrAddrGray := binaryToGray(std_logic_vector(vi.WrAddr));
            vo.RdAddrGray := binaryToGray(std_logic_vector(vo.RdAddr));

            -- Gray->Bin involves some logic, needs additional FF
            vi.RdAddr := unsigned(grayToBinary(RdAddrGray(copy)));
            vo.WrAddr := unsigned(grayToBinary(WrAddrGray(copy)));

            -- *** Assign signal ***
            ri_next(copy) <= vi;
            ro_next(copy) <= vo;

        end process;

        -- Optional pipeline stage for speed optimization
        RamWrAddr(copy) <= std_logic_vector(ri_vote(copy).WrAddr(log2ceil(Depth_g) - 1 downto 0)) when compareNoCase(Optimization_g, "LATENCY") else
                           std_logic_vector(ri_vote(copy).WrAddrReg(log2ceil(Depth_g) - 1 downto 0));
        RamWr(copy)     <= ri_next(copy).RamWr when compareNoCase(Optimization_g, "LATENCY") else ri_vote(copy).RamWr;
        RamWrData(copy) <= In_Data(copy) when compareNoCase(Optimization_g, "LATENCY") else ri_vote(copy).DataReg;

        -- Wr -> Rd Sync
        WrAddrGrayIn(copy) <= ri_next(copy).WrAddrGray when compareNoCase(Optimization_g, "LATENCY") else ri_vote(copy).WrAddrGray; -- optional register stage

        -- Rd -> Wr Sync
        RdAddrGrayIn(copy) <= ro_next(copy).RdAddrGray when compareNoCase(Optimization_g, "LATENCY") else ro_vote(copy).RdAddrGray; -- optional register stage

        Out_RstOut(copy) <= RstOutInt(copy);
        In_RstOut(copy)  <= RstInInt(copy);

    end generate;

    g_reg_in : for i in ri'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq_in : process (In_Clk) is
        begin
            if rising_edge(In_Clk) then
                ri(i) <= ri_next(Src_c);
                if RstInInt(Src_c) = '1' then
                    ri(i).WrAddr     <= (others => '0');
                    ri(i).WrAddrGray <= (others => '0');
                    ri(i).RdAddr     <= (others => '0');
                    ri(i).RamWr      <= '0';
                end if;
            end if;
        end process;

    end generate;

    g_reg_out : for i in ro'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq_out : process (Out_Clk) is
        begin
            if rising_edge(Out_Clk) then
                ro(i) <= ro_next(Src_c);
                if RstOutInt(Src_c) = '1' then
                    ro(i).RdAddr     <= (others => '0');
                    ro(i).RdAddrGray <= (others => '0');
                    ro(i).WrAddr     <= (others => '0');
                    ro(i).OutLevel   <= (others => '0');
                end if;
            end if;
        end process;

    end generate;

    i_ram : entity work.osh_base_ram_sdp_core
        generic map (
            Depth_g       => Depth_g,
            Width_g       => Width_g,
            RamStyle_g    => RamStyle_g,
            IsAsync_g     => true,
            RamBehavior_g => RamBehavior_g,
            Tmr_g         => Tmr_g,
            RamTmr_g      => RamTmr_g
        )
        port map (
            Clk     => In_Clk,
            Wr_Addr => RamWrAddr,
            Wr_Ena  => RamWr,
            Wr_Data => RamWrData,
            Rd_Clk  => Out_Clk,
            Rd_Addr => RamRdAddr,
            Rd_Data => Out_Data
        );

    i_cc_wr_rd : entity work.osh_base_cc_bits_core
        generic map (
            Width_g      => AddrWidth_c,
            SyncStages_g => SyncStages_g,
            Tmr_g        => Tmr_g
        )
        port map (
            In_Clk   => In_Clk,
            In_Rst   => RstInInt,
            In_Data  => WrAddrGrayIn,
            Out_Clk  => Out_Clk,
            Out_Rst  => RstOutInt,
            Out_Data => WrAddrGray
        );

    i_cc_rd_wr : entity work.osh_base_cc_bits_core
        generic map (
            Width_g      => AddrWidth_c,
            SyncStages_g => SyncStages_g,
            Tmr_g        => Tmr_g
        )
        port map (
            In_Clk   => Out_Clk,
            In_Rst   => RstOutInt,
            In_Data  => RdAddrGrayIn,  -- use unregistered signal because CC contains register
            Out_Clk  => In_Clk,
            Out_Rst  => RstInInt,
            Out_Data => RdAddrGray
        );

    -- Reset CC
    i_rst_cc : entity work.osh_base_cc_reset_core
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            A_Clk    => In_Clk,
            A_RstIn  => In_Rst,
            A_RstOut => RstInInt,
            B_Clk    => Out_Clk,
            B_RstIn  => Out_Rst,
            B_RstOut => RstOutInt
        );

end architecture;
