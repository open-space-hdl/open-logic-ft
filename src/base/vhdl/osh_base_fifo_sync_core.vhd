---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a very basic synchronous FIFO. It  has optional level- and
-- almost-full/empty ports.
--
-- Documentation: doc/base/osh_base_fifo_sync.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_fifo_sync of Open Logic.
-- Wrappers:
--   osh_base_fifo_sync               plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_fifo_sync_dtmr          ports with suffix _0/_1/_2, distributed TMR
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
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_fifo_sync_core is
    generic (
        Width_g         : positive;
        Depth_g         : positive;
        AlmFullOn_g     : boolean    := false;
        AlmFullLevel_g  : natural    := 0;
        AlmEmptyOn_g    : boolean    := false;
        AlmEmptyLevel_g : natural    := 0;
        RamStyle_g      : string     := "auto";
        RamBehavior_g   : string     := "RBW";
        ReadyRstState_g : std_logic  := '1';
        AsyncReset_g    : boolean    := false;
        ResetAll_g      : boolean    := false;
        Tmr_g           : tmr_mode_t := TmrNone_c;
        RamTmr_g        : boolean    := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Control Ports
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        -- Input Data
        In_Data   : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        In_Valid  : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Ready  : out   tmr_sl_t(Tmr_g'range);
        In_Level  : out   tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g + 1) - 1 downto 0);
        -- Output Data
        Out_Data  : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_Valid : out   tmr_sl_t(Tmr_g'range);
        Out_Ready : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        Out_Level : out   tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g + 1) - 1 downto 0);
        -- Status
        Full      : out   tmr_sl_t(Tmr_g'range);
        AlmFull   : out   tmr_sl_t(Tmr_g'range);
        Empty     : out   tmr_sl_t(Tmr_g'range);
        AlmEmpty  : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_fifo_sync_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    type TwoProcess_r is record
        WrLevel : std_logic_vector(log2ceil(Depth_g + 1) - 1 downto 0);
        RdLevel : std_logic_vector(log2ceil(Depth_g + 1) - 1 downto 0);
        RdUp    : std_logic;
        WrDown  : std_logic;
        WrAddr  : std_logic_vector(log2ceil(Depth_g) - 1 downto 0);
        RdAddr  : std_logic_vector(log2ceil(Depth_g) - 1 downto 0);
    end record;

    -- Reset value of every register
    constant TwoProcessRst_c : TwoProcess_r := (
        WrLevel => (others => '0'),
        RdLevel => (others => '0'),
        RdUp    => '0',
        WrDown  => '0',
        WrAddr  => (others => '0'),
        RdAddr  => (others => '0')
    );

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            WrLevel => tmrVote(Regs(0).WrLevel, Regs(1).WrLevel, Regs(2).WrLevel),
            RdLevel => tmrVote(Regs(0).RdLevel, Regs(1).RdLevel, Regs(2).RdLevel),
            RdUp    => tmrVote(Regs(0).RdUp, Regs(1).RdUp, Regs(2).RdUp),
            WrDown  => tmrVote(Regs(0).WrDown, Regs(1).WrDown, Regs(2).WrDown),
            WrAddr  => tmrVote(Regs(0).WrAddr, Regs(1).WrAddr, Regs(2).WrAddr),
            RdAddr  => tmrVote(Regs(0).RdAddr, Regs(1).RdAddr, Regs(2).RdAddr)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    signal RamWr     : tmr_sl_t(Tmr_g'range);
    signal RamWrAddr : tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
    signal RamRdAddr : tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);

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
        report "osh_base_fifo_sync_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            -- hold variables stable
            c := r_vote(copy);
            v := c;

            -- Write side
            v.RdUp      := '0';
            RamWr(copy) <= '0';
            if unsigned(c.WrLevel) /= Depth_g and In_Valid(copy) = '1' then
                if unsigned(c.WrAddr) /= Depth_g - 1 then
                    v.WrAddr := std_logic_vector(unsigned(c.WrAddr) + 1);
                else
                    v.WrAddr := (others => '0');
                end if;
                RamWr(copy) <= '1';
                v.RdUp      := '1';
                if c.WrDown = '0' then
                    v.WrLevel := std_logic_vector(unsigned(c.WrLevel) + 1);
                end if;
            elsif c.WrDown = '1' then
                v.WrLevel := std_logic_vector(unsigned(c.WrLevel) - 1);
            end if;

            -- Write side status
            if unsigned(c.WrLevel) = Depth_g then
                In_Ready(copy) <= '0';
                Full(copy)     <= '1';
            else
                In_Ready(copy) <= '1';
                Full(copy)     <= '0';
            end if;
            -- Artificially keep InRdy low during reset if required
            if (ReadyRstState_g = '0') and (Rst(copy) = '1') then
                In_Ready(copy) <= '0';
            end if;

            if AlmFullOn_g and unsigned(c.WrLevel) >= AlmFullLevel_g then
                AlmFull(copy) <= '1';
            else
                AlmFull(copy) <= '0';
            end if;

            -- Read side
            v.WrDown := '0';
            if unsigned(c.RdLevel) /= 0 and Out_Ready(copy) = '1' then
                if unsigned(c.RdAddr) /= Depth_g - 1 then
                    v.RdAddr := std_logic_vector(unsigned(c.RdAddr) + 1);
                else
                    v.RdAddr := (others => '0');
                end if;
                v.WrDown := '1';
                if c.RdUp = '0' then
                    v.RdLevel := std_logic_vector(unsigned(c.RdLevel) - 1);
                end if;
            elsif c.RdUp = '1' then
                v.RdLevel := std_logic_vector(unsigned(c.RdLevel) + 1);
            end if;
            RamRdAddr(copy) <= v.RdAddr;

            -- Read side status
            if unsigned(c.RdLevel) > 0 then
                Out_Valid(copy) <= '1';
                Empty(copy)     <= '0';
            else
                Out_Valid(copy) <= '0';
                Empty(copy)     <= '1';
            end if;

            if AlmEmptyOn_g and unsigned(c.RdLevel) <= AlmEmptyLevel_g then
                AlmEmpty(copy) <= '1';
            else
                AlmEmpty(copy) <= '0';
            end if;

            -- Assign signal
            r_next(copy) <= v;

        end process;

        -- Synchronous Outputs
        Out_Level(copy) <= r_vote(copy).RdLevel;
        In_Level(copy)  <= r_vote(copy).WrLevel;
        RamWrAddr(copy) <= r_vote(copy).WrAddr;

    end generate;

    -- *** Sequential Process ***
    -- Every register is reset, so ResetAll_g has no effect.
    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk, Rst) is
        begin
            if AsyncReset_g and Rst(Src_c) = '1' then
                r(i) <= TwoProcessRst_c;
            elsif rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if not AsyncReset_g and Rst(Src_c) = '1' then
                    r(i) <= TwoProcessRst_c;
                end if;
            end if;
        end process;

    end generate;

    i_ram : entity work.osh_base_ram_sdp_core
        generic map (
            Depth_g       => Depth_g,
            Width_g       => Width_g,
            RamStyle_g    => RamStyle_g,
            RamBehavior_g => RamBehavior_g,
            Tmr_g         => Tmr_g,
            RamTmr_g      => RamTmr_g
        )
        port map (
            Clk     => Clk,
            Wr_Addr => RamWrAddr,
            Wr_Ena  => RamWr,
            Wr_Data => In_Data,
            Rd_Addr => RamRdAddr,
            Rd_Data => Out_Data
        );

end architecture;
