------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2026 by Oliver Bruendler
-- Authors: Oliver Bruendler
------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a binary division of two fixed-point numbers using a non-restoring
-- division algorithm.
--
-- Documentation: doc/fix/osh_fix_bin_div.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_fix_bin_div of Open Logic.
-- Wrappers:
--   osh_fix_bin_div                  plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_fix_bin_div_dtmr             ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.en_cl_fix_pkg.all;
    use work.osh_fix_pkg.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_bin_div_core is
    generic (
        NumFmt_g   : string;
        DenomFmt_g : string;
        OutFmt_g   : string;
        Mode_g     : string     := "PIPELINED";
        Round_g    : string     := FixRound_Trunc_c;
        Saturate_g : string     := FixSaturate_Sat_c;
        Tmr_g      : tmr_mode_t := TmrNone_c
    );
    port (
        -- Control Signals
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Valid  : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Ready  : out   tmr_sl_t(Tmr_g'range);
        In_Num    : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(NumFmt_g)-1 downto 0);
        In_Denom  : in    tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(DenomFmt_g)-1 downto 0);
        -- Output
        Out_Valid : out   tmr_sl_t(Tmr_g'range);
        Out_Quot  : out   tmr_slv_t(Tmr_g'range)(fixFmtWidthFromString(OutFmt_g)-1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_bin_div_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Formats
    constant NumFmt_c     : FixFormat_t   := cl_fix_format_from_string(NumFmt_g);
    constant DenomFmt_c   : FixFormat_t   := cl_fix_format_from_string(DenomFmt_g);
    constant OutFmt_c     : FixFormat_t   := cl_fix_format_from_string(OutFmt_g);
    constant EntityName_c : string        := "osh_fix_bin_div";
    constant Round_c      : FixRound_t    := cl_fix_round_from_string(Round_g);
    constant Saturate_c   : FixSaturate_t := cl_fix_saturate_from_string(Saturate_g);

    -- constants
    constant FirstShift_c   : integer     := OutFmt_c.I;
    constant NumAbsFmt_c    : FixFormat_t := (0, NumFmt_c.I+NumFmt_c.S, NumFmt_c.F);
    constant DenomAbsFmt_c  : FixFormat_t := (0, DenomFmt_c.I+DenomFmt_c.S, DenomFmt_c.F);
    constant ResultIntFmt_c : FixFormat_t := (1, OutFmt_c.I+1, OutFmt_c.F+1);
    constant DenomCompFmt_c : FixFormat_t := (0, DenomAbsFmt_c.I+FirstShift_c, DenomAbsFmt_c.F-FirstShift_c);
    constant NumCompFmt_c   : FixFormat_t := (0, max(DenomCompFmt_c.I, NumAbsFmt_c.I), max(DenomCompFmt_c.F, NumAbsFmt_c.F));
    constant Iterations_c   : integer     := OutFmt_c.I+OutFmt_c.F+2;

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_fix_bin_div_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -----------------------------------------------------------------------------------------------
    -- Addertions
    -----------------------------------------------------------------------------------------------
    assert compareNoCase(Mode_g, "PIPELINED") or compareNoCase(Mode_g, "SERIAL")
        report errorMessage(EntityName_c, "Mode_g must be PIPELINED or SERIAL")
        severity error;

    -----------------------------------------------------------------------------------------------
    -- Serial implementation
    -----------------------------------------------------------------------------------------------
    g_serial : if compareNoCase(Mode_g, "SERIAL") generate
        -- types
        type State_t is (Idle_s, Init1_s, Init2_s, Calc_s, Output_s);

        -- Two process method
        type TwoProcess_r is record
            State     : State_t;
            Num       : std_logic_vector(fixFmtWidthFromString(NumFmt_g)-1 downto 0);
            Denom     : std_logic_vector(fixFmtWidthFromString(DenomFmt_g)-1 downto 0);
            NumSign   : std_logic;
            DenomSign : std_logic;
            NumAbs    : std_logic_vector(cl_fix_width(NumAbsFmt_c)-1 downto 0);
            DenomAbs  : std_logic_vector(cl_fix_width(DenomAbsFmt_c)-1 downto 0);
            DenomComp : std_logic_vector(cl_fix_width(DenomCompFmt_c)-1 downto 0);
            NumComp   : std_logic_vector(cl_fix_width(NumCompFmt_c)-1 downto 0);
            IterCnt   : integer range 0 to Iterations_c-1;
            ResultInt : std_logic_vector(cl_fix_width(ResultIntFmt_c)-1 downto 0);
            Out_Valid : std_logic;
            Out_Quot  : std_logic_vector(cl_fix_width(OutFmt_c)-1 downto 0);
            In_Ready  : std_logic;
        end record;

        type TwoProcess_t is array (natural range <>) of TwoProcess_r;

        function tmrVote (a, b, c : State_t) return State_t is
        begin
            return State_t'val(tmrVote(State_t'pos(a), State_t'pos(b), State_t'pos(c)));
        end function;

        function vote (
            Regs   : TwoProcess_t;
            Bypass : std_logic) return TwoProcess_r is
        begin
            if Regs'length = 1 or Bypass = '1' then
                return Regs(0);
            end if;
            return (
                State     => tmrVote(Regs(0).State, Regs(1).State, Regs(2).State),
                Num       => tmrVote(Regs(0).Num, Regs(1).Num, Regs(2).Num),
                Denom     => tmrVote(Regs(0).Denom, Regs(1).Denom, Regs(2).Denom),
                NumSign   => tmrVote(Regs(0).NumSign, Regs(1).NumSign, Regs(2).NumSign),
                DenomSign => tmrVote(Regs(0).DenomSign, Regs(1).DenomSign, Regs(2).DenomSign),
                NumAbs    => tmrVote(Regs(0).NumAbs, Regs(1).NumAbs, Regs(2).NumAbs),
                DenomAbs  => tmrVote(Regs(0).DenomAbs, Regs(1).DenomAbs, Regs(2).DenomAbs),
                DenomComp => tmrVote(Regs(0).DenomComp, Regs(1).DenomComp, Regs(2).DenomComp),
                NumComp   => tmrVote(Regs(0).NumComp, Regs(1).NumComp, Regs(2).NumComp),
                IterCnt   => tmrVote(Regs(0).IterCnt, Regs(1).IterCnt, Regs(2).IterCnt),
                ResultInt => tmrVote(Regs(0).ResultInt, Regs(1).ResultInt, Regs(2).ResultInt),
                Out_Valid => tmrVote(Regs(0).Out_Valid, Regs(1).Out_Valid, Regs(2).Out_Valid),
                Out_Quot  => tmrVote(Regs(0).Out_Quot, Regs(1).Out_Quot, Regs(2).Out_Quot),
                In_Ready  => tmrVote(Regs(0).In_Ready, Regs(1).In_Ready, Regs(2).In_Ready)
            );
        end function;

        -- Registers, and per copy of the logic: voted registers and next values
        signal r      : TwoProcess_t(0 to RegCopies_c - 1);
        signal r_vote : TwoProcess_t(Tmr_g'range);
        signal r_next : TwoProcess_t(Tmr_g'range);

        -- Synthesis attributes - keep the copies apart (no effect without TMR)
        attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
        attribute preserve of r : signal is Keep_c;
        attribute dont_merge of r : signal is Keep_c;
        attribute syn_preserve of r : signal is KeepInt_c;
        attribute syn_keep of r_vote, r_next : signal is KeepInt_c;
    begin

        g_copy : for copy in Tmr_g'range generate

            r_vote(copy) <= vote(r, Bypass(copy));

            -- *** Combinatorial Process ***
            p_comb : process (all) is
                variable c, v             : TwoProcess_r;
                variable NumIn_DenomFmt_v : std_logic_vector(cl_fix_width(DenomCompFmt_c) -1 downto 0);
            begin
                -- *** Hold variables stable ***
                c := r_vote(copy);
                v := c;

                -- *** State Machine ***
                v.In_Ready       := '0';
                v.Out_Valid      := '0';
                NumIn_DenomFmt_v := (others => '0');

                case c.State is
                    when Idle_s =>
                        -- start execution if valid
                        if In_Valid(copy) = '1' then
                            v.State := Init1_s;
                            v.Num   := In_Num(copy);
                            v.Denom := In_Denom(copy);
                        else
                            v.In_Ready := '1';
                        end if;

                    when Init1_s =>
                        -- state handling
                        v.State := Init2_s;
                        -- latch signs
                        if NumFmt_c.S = 0 then
                            v.NumSign := '0';
                        else
                            v.NumSign := c.Num(c.Num'left);
                        end if;
                        if DenomFmt_c.S = 0 then
                            v.DenomSign := '0';
                        else
                            v.DenomSign := c.Denom(c.Denom'left);
                        end if;
                        -- calculate absolute values
                        v.NumAbs   := cl_fix_abs(c.Num, NumFmt_c, NumAbsFmt_c);
                        v.DenomAbs := cl_fix_abs(c.Denom, DenomFmt_c, DenomAbsFmt_c);

                    when Init2_s =>
                        -- state handling
                        v.State := Calc_s;
                        -- Initialize calculation
                        v.DenomComp := cl_fix_shift(c.DenomAbs, DenomAbsFmt_c, FirstShift_c, DenomCompFmt_c);
                        v.NumComp   := cl_fix_resize(c.NumAbs, NumAbsFmt_c, NumCompFmt_c);
                        v.IterCnt   := Iterations_c-1;
                        v.ResultInt := (others => '0');

                    when Calc_s =>
                        -- state handling
                        if c.IterCnt = 0 then
                            v.State := Output_s;
                        else
                            v.IterCnt := c.IterCnt - 1;
                        end if;

                        -- Calculation
                        v.ResultInt      := c.ResultInt(c.ResultInt'high-1 downto 0) & '0'; -- shift left
                        NumIn_DenomFmt_v := cl_fix_resize(c.NumComp, NumCompFmt_c, DenomCompFmt_c, Trunc_s, None_s);
                        if unsigned(c.DenomComp) <= unsigned(NumIn_DenomFmt_v) then
                            v.ResultInt(0) := '1';
                            v.NumComp      := cl_fix_sub(c.NumComp, NumCompFmt_c, c.DenomComp, DenomCompFmt_c, NumCompFmt_c);
                        end if;
                        v.NumComp := cl_fix_shift(v.NumComp, NumCompFmt_c, 1, NumCompFmt_c, Trunc_s, Sat_s);

                    when Output_s =>
                        v.State     := Idle_s;
                        v.Out_Valid := '1';
                        v.In_Ready  := '1';
                        if c.NumSign /= c.DenomSign then
                            v.Out_Quot := cl_fix_neg(c.ResultInt, ResultIntFmt_c, OutFmt_c, Round_c, Saturate_c);
                        else
                            v.Out_Quot := cl_fix_resize(c.ResultInt, ResultIntFmt_c, OutFmt_c, Round_c, Saturate_c);
                        end if;

                    -- coverage off
                    when others => v.State := Idle_s; -- unreachable code, safe recovery
                    -- coverage on
                end case;

                -- *** Assign to signal ***
                r_next(copy) <= v;

            end process;

            -- *** Outputs ***
            Out_Valid(copy) <= r_vote(copy).Out_Valid;
            Out_Quot(copy)  <= r_vote(copy).Out_Quot;
            In_Ready(copy)  <= r_vote(copy).In_Ready;

        end generate;

        -- *** Sequential Proccess ***
        g_reg : for i in r'range generate
            -- Copy of the logic that feeds this copy of the registers
            constant Src_c : natural := i mod Tmr_g'length;
        begin

            p_seq : process (Clk) is
            begin
                if rising_edge(Clk) then
                    r(i) <= r_next(Src_c);
                    if Rst(Src_c) = '1' then
                        r(i).State     <= Idle_s;
                        r(i).Out_Valid <= '0';
                        r(i).In_Ready  <= '0';
                    end if;
                end if;
            end process;

        end generate;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Pipelined implementation
    -----------------------------------------------------------------------------------------------
    g_pipelined : if compareNoCase(Mode_g, "PIPELINED") generate

        g_copy : for copy in Tmr_g'range generate

            In_Ready(copy) <= '1';

        end generate;

        i_pipe : entity work.osh_fix_private_bin_div_core
            generic map (
                NumFmt_g   => NumFmt_g,
                DenomFmt_g => DenomFmt_g,
                OutFmt_g   => OutFmt_g,
                Round_g    => Round_g,
                Saturate_g => Saturate_g,
                Tmr_g      => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Valid  => In_Valid,
                In_Num    => In_Num,
                In_Denom  => In_Denom,
                Out_Valid => Out_Valid,
                Out_Quot  => Out_Quot
            );

    end generate;

end architecture;
