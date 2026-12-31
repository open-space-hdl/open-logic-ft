---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a simple data-width conversion. The output width
-- must be an integer multiple of the input width (Wo = n*Wi).
--
-- Documentation: doc/base/osh_base_wconv_n2xn.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_wconv_n2xn of Open Logic.
-- Wrappers:
--   osh_base_wconv_n2xn              plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_wconv_n2xn_dtmr         ports with suffix _0/_1/_2, distributed TMR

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
entity osh_base_wconv_n2xn_core is
    generic (
        InWidth_g  : positive;
        OutWidth_g : positive;
        Tmr_g      : tmr_mode_t := TmrNone_c
    );
    port (
        Clk         : in    std_logic;
        Rst         : in    tmr_sl_t(Tmr_g'range);
        In_Valid    : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Ready    : out   tmr_sl_t(Tmr_g'range);
        In_Data     : in    tmr_slv_t(Tmr_g'range)(InWidth_g - 1 downto 0);
        In_Last     : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        Out_Valid   : out   tmr_sl_t(Tmr_g'range);
        Out_Ready   : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        Out_Data    : out   tmr_slv_t(Tmr_g'range)(OutWidth_g - 1 downto 0);
        Out_Last    : out   tmr_sl_t(Tmr_g'range);
        Out_WordEna : out   tmr_slv_t(Tmr_g'range)(OutWidth_g / InWidth_g - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_wconv_n2xn_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant EntityName_c : string  := "osh_base_wconv_n2xn";
    constant RatioReal_c  : real    := real(OutWidth_g) / real(InWidth_g);
    constant RatioInt_c   : integer := integer(RatioReal_c);

    -- *** Two Process Method ***
    type TwoProcess_r is record
        DataVld     : std_logic_vector(RatioInt_c - 1 downto 0);
        Data        : std_logic_vector(OutWidth_g - 1 downto 0);
        DataLast    : std_logic;
        Out_Valid   : std_logic;
        Out_Data    : std_logic_vector(OutWidth_g - 1 downto 0);
        Out_Last    : std_logic;
        Out_WordEna : std_logic_vector(RatioInt_c - 1 downto 0);
        Cnt         : integer range 0 to RatioInt_c;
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
            DataVld     => tmrVote(Regs(0).DataVld, Regs(1).DataVld, Regs(2).DataVld),
            Data        => tmrVote(Regs(0).Data, Regs(1).Data, Regs(2).Data),
            DataLast    => tmrVote(Regs(0).DataLast, Regs(1).DataLast, Regs(2).DataLast),
            Out_Valid   => tmrVote(Regs(0).Out_Valid, Regs(1).Out_Valid, Regs(2).Out_Valid),
            Out_Data    => tmrVote(Regs(0).Out_Data, Regs(1).Out_Data, Regs(2).Out_Data),
            Out_Last    => tmrVote(Regs(0).Out_Last, Regs(1).Out_Last, Regs(2).Out_Last),
            Out_WordEna => tmrVote(Regs(0).Out_WordEna, Regs(1).Out_WordEna, Regs(2).Out_WordEna),
            Cnt         => tmrVote(Regs(0).Cnt, Regs(1).Cnt, Regs(2).Cnt)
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
        report "osh_base_wconv_n2xn_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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

    assert OutWidth_g >= InWidth_g
        report errorMessage(EntityName_c, "OutWidth_g must be bigger or equal than InWidth_g")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- No conversion required
        g_equalwidth : if OutWidth_g = InWidth_g generate
            Out_Valid(copy)   <= In_Valid(copy);
            Out_Data(copy)    <= In_Data(copy);
            Out_Last(copy)    <= In_Last(copy);
            Out_WordEna(copy) <= (others => '1');
            In_Ready(copy)    <= Out_Ready(copy);

        end generate;

    end generate;

    -- Implement conversion logic only if required
    g_convert : if OutWidth_g > InWidth_g generate

        g_copy : for copy in Tmr_g'range generate

            p_comb : process (all) is
                variable c, v        : TwoProcess_r;
                variable IsStuck_v   : std_logic;
                variable ShiftDone_v : boolean;
            begin
                -- *** hold variables stable ***
                c := r_vote(copy);
                v := c;

                -- Halt detection
                ShiftDone_v := (c.DataVld(c.DataVld'high) = '1') or (c.DataLast = '1');
                if ShiftDone_v and (c.Out_Valid = '1') and (Out_Ready(copy) = '0') then
                    IsStuck_v := '1';
                else
                    IsStuck_v := '0';
                end if;

                -- Reset OutVld when transfer occured
                if (c.Out_Valid = '1') and (Out_Ready(copy) = '1') then
                    v.Out_Valid := '0';
                end if;

                -- Data Deserialization
                if ShiftDone_v and ((c.Out_Valid = '0') or (Out_Ready(copy) = '1')) then
                    v.Out_Valid   := '1';
                    v.Out_Data    := c.Data;
                    v.Out_Last    := c.DataLast;
                    v.Out_WordEna := c.DataVld;
                    v.DataVld     := (others => '0');
                    v.DataLast    := '0';
                end if;
                if In_Valid(copy) = '1' and IsStuck_v = '0' then
                    v.Data((c.Cnt + 1) * InWidth_g - 1 downto c.Cnt * InWidth_g) := In_Data(copy);
                    v.DataVld(c.Cnt)                                             := '1';
                    if In_Last(copy) = '1' then
                        v.DataLast := '1';
                    end if;
                    if (c.Cnt = RatioInt_c - 1) or (In_Last(copy) = '1') then
                        v.Cnt := 0;
                    else
                        v.Cnt := c.Cnt + 1;
                    end if;
                end if;

                -- Outputs
                In_Ready(copy)    <= not IsStuck_v;
                Out_Valid(copy)   <= c.Out_Valid;
                Out_Data(copy)    <= c.Out_Data;
                Out_Last(copy)    <= c.Out_Last;
                Out_WordEna(copy) <= c.Out_WordEna;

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
                        r(i).DataVld   <= (others => '0');
                        r(i).Out_Valid <= '0';
                        r(i).Cnt       <= 0;
                        r(i).DataLast  <= '0';
                    end if;
                end if;
            end process;

        end generate;

    end generate;

end architecture;
