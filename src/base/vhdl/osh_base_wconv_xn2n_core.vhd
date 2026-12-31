---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a simple data-width conversion. The input width
-- must be an integer multiple of the output width (Wi = n*Wo)
--
-- Documentation: doc/base/osh_base_wconv_xn2n.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_wconv_xn2n of Open Logic.
-- Wrappers:
--   osh_base_wconv_xn2n              plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_wconv_xn2n_dtmr         ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_wconv_xn2n_core is
    generic (
        InWidth_g  : positive;
        OutWidth_g : positive;
        Tmr_g      : tmr_mode_t := TmrNone_c
    );
    port (
        Clk        : in    std_logic;
        Rst        : in    tmr_sl_t(Tmr_g'range);
        In_Valid   : in    tmr_sl_t(Tmr_g'range);
        In_Ready   : out   tmr_sl_t(Tmr_g'range);
        In_Data    : in    tmr_slv_t(Tmr_g'range)(InWidth_g - 1 downto 0);
        In_Last    : in    tmr_sl_t(Tmr_g'range)                                       := (others => '0');
        In_WordEna : in    tmr_slv_t(Tmr_g'range)(InWidth_g / OutWidth_g - 1 downto 0) := (others => (others => '1'));
        Out_Valid  : out   tmr_sl_t(Tmr_g'range);
        Out_Ready  : in    tmr_sl_t(Tmr_g'range)                                       := (others => '1');
        Out_Data   : out   tmr_slv_t(Tmr_g'range)(OutWidth_g - 1 downto 0);
        Out_Last   : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_wconv_xn2n_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant EntityName_c : string  := "osh_base_wconv_xn2n";
    constant RatioReal_c  : real    := real(InWidth_g) / real(OutWidth_g);
    constant RatioInt_c   : integer := integer(RatioReal_c);

    -- *** Two Process Method ***
    type TwoProcess_r is record
        Data     : std_logic_vector(InWidth_g - 1 downto 0);
        DataVld  : std_logic_vector(RatioInt_c - 1 downto 0);
        DataLast : std_logic_vector(RatioInt_c - 1 downto 0);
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
            Data     => tmrVote(Regs(0).Data, Regs(1).Data, Regs(2).Data),
            DataVld  => tmrVote(Regs(0).DataVld, Regs(1).DataVld, Regs(2).DataVld),
            DataLast => tmrVote(Regs(0).DataLast, Regs(1).DataLast, Regs(2).DataLast)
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
        report "osh_base_wconv_xn2n_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    assert floor(RatioReal_c) = ceil(RatioReal_c)
        report errorMessage(EntityName_c, "Ratio OutWidth_g/InWidth_g must be an integer number")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Direct wire-through for no width conversion ***
        g_no_conv : if RatioInt_c = 1 generate
            Out_Data(copy)  <= In_Data(copy);
            In_Ready(copy)  <= Out_Ready(copy);
            Out_Valid(copy) <= In_Valid(copy) and In_WordEna(copy)(0);
            Out_Last(copy)  <= In_Last(copy);
        end generate;

    end generate;

    -- *** Width Conversion Required ***
    g_conv : if RatioInt_c > 1 generate

        g_copy : for copy in Tmr_g'range generate

            p_comb : process (all) is
                variable c, v      : TwoProcess_r;
                variable IsReady_v : std_logic;
            begin
                -- *** hold variables stable ***
                c := r_vote(copy);
                v := c;

                -- Halt detection
                IsReady_v := '1';
                if unsigned(c.DataVld(c.DataVld'high downto 1)) /= 0 then
                    IsReady_v := '0';
                elsif c.DataVld(0) = '1' and Out_Ready(copy) = '0' then
                    IsReady_v := '0';
                end if;

                -- Get new data
                if IsReady_v = '1' and In_Valid(copy) = '1' then
                    v.Data    := In_Data(copy);
                    v.DataVld := In_WordEna(copy);
                    -- Assert last to the correct data-word
                    v.DataLast := (others => '0');

                    -- Loop over all input sub-words and assert last to the correct output word
                    for i in RatioInt_c-1 downto 0 loop
                        if In_WordEna(copy)(i) = '1' and In_Last(copy) = '1' then
                            v.DataLast(i) := '1';
                            exit;
                        end if;
                    end loop;

                elsif (Out_Ready(copy) = '1') and (unsigned(c.DataVld) /= 0) then
                    v.Data     := zerosVector(OutWidth_g) & c.Data(c.Data'left downto OutWidth_g);
                    v.DataVld  := '0' & c.DataVld(c.DataVld'left downto 1);
                    v.DataLast := '0' & c.DataLast(c.DataLast'left downto 1);
                end if;

                -- Outputs
                Out_Data(copy)  <= c.Data(OutWidth_g - 1 downto 0);
                In_Ready(copy)  <= IsReady_v;
                Out_Valid(copy) <= c.DataVld(0);
                Out_Last(copy)  <= c.DataLast(0);

                -- *** assign signal ***
                r_next(copy) <= v;
            end process;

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
                        r(i).DataVld <= (others => '0');
                    end if;
                end if;
            end process;

        end generate;

    end generate;

end architecture;
