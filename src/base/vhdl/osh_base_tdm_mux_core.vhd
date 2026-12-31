---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Benoit Stef
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a very basic mux for Time Division Multiplxed data input
--
-- Documentation: doc/base/osh_base_tdm_mux.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_tdm_mux of Open Logic.
-- Wrappers:
--   osh_base_tdm_mux                 plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_tdm_mux_dtmr            ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_tdm_mux_core is
    generic (
        Channels_g : positive;
        Width_g    : positive;
        Tmr_g      : tmr_mode_t := TmrNone_c
    );
    port (
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        In_ChSel  : in    tmr_slv_t(Tmr_g'range)(log2ceil(Channels_g)-1 downto 0);
        In_Valid  : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Data   : in    tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
        In_Last   : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        Out_Valid : out   tmr_sl_t(Tmr_g'range);
        Out_Data  : out   tmr_slv_t(Tmr_g'range)(Width_g-1 downto 0);
        Out_Last  : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_tdm_mux_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Two Process Method
    type TwoProcess_r is record
        -- Stage 0
        Count_0      : integer range 0 to Channels_g-1;
        -- Stage 1
        SelLatched_1 : std_logic_vector(log2ceil(Channels_g)-1 downto 0);
        Data_1       : std_logic_vector(Width_g-1 downto 0);
        Count_1      : integer range 0 to Channels_g-1;
        Vld_1        : std_logic;
        Last_1       : std_logic;
        -- Stage 2
        Data_2       : std_logic_vector(Width_g-1 downto 0);
        Vld_2        : std_logic;
        Last_2       : std_logic;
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
            Count_0      => tmrVote(Regs(0).Count_0, Regs(1).Count_0, Regs(2).Count_0),
            SelLatched_1 => tmrVote(Regs(0).SelLatched_1, Regs(1).SelLatched_1, Regs(2).SelLatched_1),
            Data_1       => tmrVote(Regs(0).Data_1, Regs(1).Data_1, Regs(2).Data_1),
            Count_1      => tmrVote(Regs(0).Count_1, Regs(1).Count_1, Regs(2).Count_1),
            Vld_1        => tmrVote(Regs(0).Vld_1, Regs(1).Vld_1, Regs(2).Vld_1),
            Last_1       => tmrVote(Regs(0).Last_1, Regs(1).Last_1, Regs(2).Last_1),
            Data_2       => tmrVote(Regs(0).Data_2, Regs(1).Data_2, Regs(2).Data_2),
            Vld_2        => tmrVote(Regs(0).Vld_2, Regs(1).Vld_2, Regs(2).Vld_2),
            Last_2       => tmrVote(Regs(0).Last_2, Regs(1).Last_2, Regs(2).Last_2)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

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
        report "osh_base_tdm_mux_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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
            c := r_vote(copy);
            v := c;

            -- *** Stage 0 ***
            -- Count channels and latch the selection with the first channel
            if In_Valid(copy) = '1' then
                if c.Count_0 = 0 then
                    v.SelLatched_1 := In_ChSel(copy);
                end if;
                if (c.Count_0 = Channels_g-1) or (In_Last(copy) = '1') then
                    v.Count_0 := 0;
                else
                    v.Count_0 := c.Count_0 + 1;
                end if;
            end if;
            v.Data_1  := In_Data(copy);
            v.Vld_1   := In_Valid(copy);
            v.Count_1 := c.Count_0;
            v.Last_1  := In_Last(copy);

            -- *** Stage 1 ***
            -- Latch data of the selected channel, output it with the last channel
            if c.Count_1 = unsigned(c.SelLatched_1) then
                v.Data_2 := c.Data_1;
            end if;
            v.Vld_2 := '0';
            if c.Vld_1 = '1' and c.Count_1 = Channels_g-1 then
                v.Vld_2 := '1';
            end if;
            v.Last_2 := c.Last_1;

            r_next(copy) <= v;
        end process;

        -- *** Outputs ***
        Out_Valid(copy) <= r_vote(copy).Vld_2;
        Out_Data(copy)  <= r_vote(copy).Data_2;
        Out_Last(copy)  <= r_vote(copy).Last_2;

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
                    r(i).Count_0 <= 0;
                    r(i).Vld_2   <= '0';
                    r(i).Vld_1   <= '0';
                end if;
            end if;
        end process;

    end generate;

end architecture;
