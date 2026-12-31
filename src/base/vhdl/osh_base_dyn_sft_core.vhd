---------------------------------------------------------------------------------------------------
-- Copyright (c) 2020-2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements a dynamic shift implemented in multiple stages in
-- order to achieve good timing.
--
-- Documentation: doc/base/osh_base_dyn_sft.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_dyn_sft of Open Logic.
-- Wrappers:
--   osh_base_dyn_sft                 plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_dyn_sft_dtmr            ports with suffix _0/_1/_2, distributed TMR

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
entity osh_base_dyn_sft_core is
    generic (
        Direction_g       : string;
        SelBitsPerStage_g : positive   := 4;
        MaxShift_g        : positive;
        Width_g           : positive;
        SignExtend_g      : boolean    := false;
        Tmr_g             : tmr_mode_t := TmrNone_c
    );
    port (
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        In_Valid  : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Shift  : in    tmr_slv_t(Tmr_g'range)(log2ceil(MaxShift_g+1)- 1 downto 0);
        In_Data   : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_Valid : out   tmr_sl_t(Tmr_g'range);
        Out_Data  : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_dyn_sft_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Constants
    constant EntityName_c             : string  := "osh_base_dyn_sft";
    constant Stages_c                 : integer := integer(ceil(real(In_Shift(0)'length) / real(SelBitsPerStage_g)));
    constant SelBitsPerStageLimited_c : integer := work.osh_base_pkg_math.min(SelBitsPerStage_g, In_Shift(0)'length);

    -- Types
    type Data_t is array (natural range <>) of std_logic_vector(Width_g - 1 downto 0);
    type Shift_t is array (natural range <>) of std_logic_vector(log2ceil(MaxShift_g+1)- 1 downto 0);

    -- Two Process Method
    type TwoProcess_r is record
        Vld   : std_logic_vector(0 to Stages_c);
        Data  : Data_t(0 to Stages_c);
        Shift : Shift_t(0 to Stages_c);
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : Data_t) return Data_t is
        variable Result_v : Data_t(a'range);
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function tmrVote (a, b, c : Shift_t) return Shift_t is
        variable Result_v : Shift_t(a'range);
    begin

        for i in a'range loop
            Result_v(i) := tmrVote(a(i), b(i), c(i));
        end loop;

        return Result_v;
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            Vld   => tmrVote(Regs(0).Vld, Regs(1).Vld, Regs(2).Vld),
            Data  => tmrVote(Regs(0).Data, Regs(1).Data, Regs(2).Data),
            Shift => tmrVote(Regs(0).Shift, Regs(1).Shift, Regs(2).Shift)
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
        report "osh_base_dyn_sft_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Assertions ***
    assert compareNoCase(Direction_g, "LEFT") or compareNoCase(Direction_g, "RIGHT")
        report errorMessage(EntityName_c, "Direction_g must be LEFT or RIGHT")
        severity error;

    assert MaxShift_g <= Width_g
        report errorMessage(EntityName_c, "MaxShift_g must be smaller or equal to Width_g")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Cobinatorial Process ***
        p_comb : process (all) is
            variable c, v       : TwoProcess_r;
            variable StepSize_v : natural;
            variable Select_v   : natural range 0 to 2**SelBitsPerStage_g - 1;
            variable TempData_v : std_logic_vector(Width_g * 2 - 1 downto 0);
        begin
            -- hold variables stable
            c := r_vote(copy);
            v := c;

            -- Input stages
            v.Data(0)  := In_Data(copy);
            v.Shift(0) := In_Shift(copy);
            v.Vld(0)   := In_Valid(copy);

            -- Shift stages
            for stg in 0 to Stages_c - 1 loop
                -- Stage constants calculation
                StepSize_v := 2**(stg * SelBitsPerStageLimited_c);

                -- Shift implementation
                Select_v := fromUslv(c.Shift(stg)(SelBitsPerStageLimited_c - 1 downto 0));
                if compareNoCase(Direction_g, "RIGHT") then
                    if SignExtend_g then
                        TempData_v := (others => c.Data(stg)(Width_g - 1));
                    else
                        TempData_v := (others => '0');
                    end if;
                    TempData_v(2 * Width_g - 1 - Select_v * StepSize_v downto Width_g - Select_v * StepSize_v) := c.Data(stg);
                    v.Data(stg + 1)                                                                            := TempData_v(2 * Width_g - 1 downto Width_g);
                -- LEFT (other values are rejected by the assertion on Direction_g)
                else
                    TempData_v                                                                   := (others => '0');
                    TempData_v(Select_v * StepSize_v + Width_g - 1 downto Select_v * StepSize_v) := c.Data(stg);
                    v.Data(stg + 1)                                                              := TempData_v(Width_g - 1 downto 0);
                end if;
                v.Shift(stg + 1) := shiftRight(c.Shift(stg), SelBitsPerStageLimited_c, '0');
                v.Vld(stg + 1)   := c.Vld(stg);
            end loop;

            -- Outputs
            Out_Data(copy)  <= c.Data(Stages_c);
            Out_Valid(copy) <= c.Vld(Stages_c);

            -- Apply to record
            r_next(copy) <= v;

        end process;

    end generate;

    -- *** Sequential Process ***
    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk) is
        begin
            if rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if Rst(Src_c) = '1' then
                    r(i).Vld <= (others => '0');
                end if;
            end if;
        end process;

    end generate;

end architecture;
