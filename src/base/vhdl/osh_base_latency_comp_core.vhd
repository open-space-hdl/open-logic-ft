---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This module implements a latency compensation for signals that bypass some processing logic.
--
-- Documentation: doc/base/osh_base_latency_comp.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_latency_comp of Open Logic.
-- Wrappers:
--   osh_base_latency_comp            plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_latency_comp_dtmr       ports with suffix _0/_1/_2, distributed TMR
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
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_latency_comp_core is
    generic (
        Width_g          : positive;
        Mode_g           : string                            := "DYNAMIC";
        Latency_g        : positive range 2 to positive'high := 30;
        AssertsDisable_g : boolean                           := false;
        AssertsName_g    : string                            := "No Name";
        RamBehavior_g    : string                            := "RBW";
        RamStyle_g       : string                            := "auto";
        Resource_g       : string                            := "AUTO";
        Tmr_g            : tmr_mode_t                        := TmrNone_c;
        RamTmr_g         : boolean                           := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Control Ports
        Clk          : in    std_logic;
        Rst          : in    tmr_sl_t(Tmr_g'range);
        -- Input Data
        In_Data      : in    tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
        In_Valid     : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Ready     : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        -- Output Data
        Out_Data     : out   tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
        Out_Valid    : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        Out_Ready    : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        -- Status
        Err_Overrun  : out   tmr_sl_t(Tmr_g'range);
        Err_Underrun : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_latency_comp_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Constant
    constant EntityName_c : string := "osh_base_latency_comp[" & AssertsName_g & "]";

    -- Entity wide signals
    signal In_Beat  : tmr_sl_t(Tmr_g'range);
    signal Out_Beat : tmr_sl_t(Tmr_g'range);

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_base_latency_comp_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Assertions ***
    assert compareNoCase(Mode_g, "DYNAMIC") or compareNoCase(Mode_g, "FIXED_CYCLES")
        report errorMessage(EntityName_c, "Unknown Mode_g - " & Mode_g)
        severity error;

    g_copy : for copy in Tmr_g'range generate

        -- *** Entity Wide Signals ***
        In_Beat(copy)  <= In_Valid(copy) and In_Ready(copy);
        Out_Beat(copy) <= Out_Valid(copy) and Out_Ready(copy);

    end generate;

    -- *** DYNAMIC Mode ***
    g_dynamic : if compareNoCase(Mode_g, "DYNAMIC") generate
        type TwoProcess_r is record
            Overrun  : std_logic;
            Underrun : std_logic;
        end record;

        type TwoProcess_t is array (natural range <>) of TwoProcess_r;

        function vote (
            Regs   : TwoProcess_t;
            Bypass : std_logic) return TwoProcess_r is
        begin
            if Regs'length = 1 or Bypass = '1' then
                return Regs(0);
            end if;
            return (
                Overrun  => tmrVote(Regs(0).Overrun, Regs(1).Overrun, Regs(2).Overrun),
                Underrun => tmrVote(Regs(0).Underrun, Regs(1).Underrun, Regs(2).Underrun)
            );
        end function;

        -- Registers, and per copy of the logic: voted registers and next values
        signal r      : TwoProcess_t(0 to RegCopies_c - 1);
        signal r_vote : TwoProcess_t(Tmr_g'range);
        signal r_next : TwoProcess_t(Tmr_g'range);

        signal In_Rdy  : tmr_sl_t(Tmr_g'range);
        signal Out_Vld : tmr_sl_t(Tmr_g'range);

        -- Synthesis attributes - keep the copies apart (no effect without TMR)
        attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
        attribute preserve of r : signal is Keep_c;
        attribute dont_merge of r : signal is Keep_c;
        attribute syn_preserve of r : signal is KeepInt_c;
        attribute syn_keep of r_vote, r_next : signal is KeepInt_c;
    begin

        -- FIFO
        i_fifo : entity work.osh_base_fifo_sync_core
            generic map (
                Width_g         => Width_g,
                Depth_g         => Latency_g+2,
                AlmFullOn_g     => false,
                AlmEmptyOn_g    => false,
                RamBehavior_g   => RamBehavior_g,
                RamStyle_g      => RamStyle_g,
                ReadyRstState_g => '1',
                Tmr_g           => Tmr_g,
                RamTmr_g        => RamTmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Data   => In_Data,
                In_Valid  => In_Beat,
                In_Ready  => In_Rdy,
                Out_Data  => Out_Data,
                Out_Valid => Out_Vld,
                Out_Ready => Out_Beat
            );

        g_copy : for copy in Tmr_g'range generate

            r_vote(copy) <= vote(r, Bypass(copy));

            -- Error Detection
            p_comb : process (all) is
                variable c, v : TwoProcess_r;
            begin
                c := r_vote(copy);
                v := c;

                if In_Beat(copy) = '1' and In_Rdy(copy) = '0' and Out_Beat(copy) = '0' then
                    v.Overrun := '1';
                end if;
                if Out_Beat(copy) = '1' and Out_Vld(copy) = '0' then
                    v.Underrun := '1';
                end if;

                r_next(copy) <= v;
            end process;

            Err_Overrun(copy)  <= r_vote(copy).Overrun;
            Err_Underrun(copy) <= r_vote(copy).Underrun;

            -- synthesis translate_off
            p_assert : process (Clk) is
            begin
                if rising_edge(Clk) and not AssertsDisable_g then
                    assert not (In_Beat(copy) = '1' and In_Rdy(copy) = '0' and Out_Beat(copy) = '0')
                        report errorMessage(EntityName_c, "Overrun detected in DYNAMIC mode.")
                        severity warning;
                    assert not (Out_Beat(copy) = '1' and Out_Vld(copy) = '0')
                        report errorMessage(EntityName_c, "Underrun detected in DYNAMIC mode.")
                        severity warning;
                end if;
            end process;

            -- synthesis translate_on

        end generate;

        g_reg : for i in r'range generate
            -- Copy of the logic that feeds this copy of the registers
            constant Src_c : natural := i mod Tmr_g'length;
        begin

            p_seq : process (Clk) is
            begin
                if rising_edge(Clk) then
                    r(i) <= r_next(Src_c);
                    if Rst(Src_c) = '1' then
                        r(i).Overrun  <= '0';
                        r(i).Underrun <= '0';
                    end if;
                end if;
            end process;

        end generate;

    end generate;

    -- *** FIXED_CYCLES Mode ***
    g_fixed_cycles : if compareNoCase(Mode_g, "FIXED_CYCLES") generate
        type TwoProcess_r is record
            Overrun     : std_logic;
            Underrun    : std_logic;
            DataLatched : std_logic;
            Data        : std_logic_vector(Width_g-1 downto 0);
        end record;

        type TwoProcess_t is array (natural range <>) of TwoProcess_r;

        function vote (
            Regs   : TwoProcess_t;
            Bypass : std_logic) return TwoProcess_r is
        begin
            if Regs'length = 1 or Bypass = '1' then
                return Regs(0);
            end if;
            return (
                Overrun     => tmrVote(Regs(0).Overrun, Regs(1).Overrun, Regs(2).Overrun),
                Underrun    => tmrVote(Regs(0).Underrun, Regs(1).Underrun, Regs(2).Underrun),
                DataLatched => tmrVote(Regs(0).DataLatched, Regs(1).DataLatched, Regs(2).DataLatched),
                Data        => tmrVote(Regs(0).Data, Regs(1).Data, Regs(2).Data)
            );
        end function;

        -- Registers, and per copy of the logic: voted registers and next values
        signal r      : TwoProcess_t(0 to RegCopies_c - 1);
        signal r_vote : TwoProcess_t(Tmr_g'range);
        signal r_next : TwoProcess_t(Tmr_g'range);

        signal Delay_Data : tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
        signal Delay_Beat : tmr_sl_t(Tmr_g'range);
        signal InData     : tmr_slv_t(Tmr_g'range)(Width_g downto 0);
        signal OutData    : tmr_slv_t(Tmr_g'range)(Width_g downto 0);

        -- Synthesis attributes - keep the copies apart (no effect without TMR)
        attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
        attribute preserve of r : signal is Keep_c;
        attribute dont_merge of r : signal is Keep_c;
        attribute syn_preserve of r : signal is KeepInt_c;
        attribute syn_keep of r_vote, r_next : signal is KeepInt_c;
    begin

        g_copy : for copy in Tmr_g'range generate

            r_vote(copy) <= vote(r, Bypass(copy));

            -- Input assembly
            InData(copy)(Width_g-1 downto 0) <= In_Data(copy);
            InData(copy)(Width_g)            <= In_Beat(copy);

            -- Output disassembly
            Delay_Data(copy) <= OutData(copy)(Width_g-1 downto 0);
            Delay_Beat(copy) <= OutData(copy)(Width_g);

            -- Logic to allow output side handshaking
            -- ... Keep output data valid as long as no new sample arrives
            p_comb : process (all) is
                variable c, v : TwoProcess_r;
            begin
                c := r_vote(copy);
                v := c;

                -- Errors
                if c.DataLatched = '1' and Delay_Beat(copy) = '1' and Out_Beat(copy) = '0' then
                    v.Overrun := '1';
                end if;
                if c.DataLatched = '0' and Out_Beat(copy) = '1' then
                    v.Underrun := '1';
                end if;

                -- Latch output data
                if Delay_Beat(copy) = '1' then
                    v.DataLatched := '1';
                    v.Data        := Delay_Data(copy);
                elsif Out_Beat(copy) = '1' then
                    v.DataLatched := '0';
                end if;

                r_next(copy) <= v;
            end process;

            Out_Data(copy)     <= r_vote(copy).Data;
            Err_Overrun(copy)  <= r_vote(copy).Overrun;
            Err_Underrun(copy) <= r_vote(copy).Underrun;

            -- synthesis translate_off
            p_assert : process (Clk) is
            begin
                if rising_edge(Clk) and not AssertsDisable_g then
                    assert not (r_vote(copy).DataLatched = '1' and Delay_Beat(copy) = '1' and Out_Beat(copy) = '0')
                        report errorMessage(EntityName_c, "Overrun detected in FIXED_CYCLES mode.")
                        severity warning;
                    assert not (r_vote(copy).DataLatched = '0' and Out_Beat(copy) = '1')
                        report errorMessage(EntityName_c, "Underrun detected in FIXED_CYCLES mode.")
                        severity warning;
                end if;
            end process;

            -- synthesis translate_on

        end generate;

        -- Delay Line
        i_delay : entity work.osh_base_delay_core
            generic map (
                Width_g       => Width_g+1,
                Delay_g       => Latency_g-1,
                RstState_g    => true,
                RamBehavior_g => RamBehavior_g,
                Resource_g    => Resource_g,
                RamStyle_g    => RamStyle_g,
                Tmr_g         => Tmr_g,
                RamTmr_g      => RamTmr_g
            )
            port map (
                Clk      => Clk,
                Rst      => Rst,
                In_Data  => InData,
                In_Valid => (others => '1'),
                Out_Data => OutData
            );

        g_reg : for i in r'range generate
            -- Copy of the logic that feeds this copy of the registers
            constant Src_c : natural := i mod Tmr_g'length;
        begin

            p_seq : process (Clk) is
            begin
                if rising_edge(Clk) then
                    r(i) <= r_next(Src_c);
                    if Rst(Src_c) = '1' then
                        r(i).DataLatched <= '0';
                        r(i).Overrun     <= '0';
                        r(i).Underrun    <= '0';
                    end if;
                end if;
            end process;

        end generate;

    end generate;

end architecture;
