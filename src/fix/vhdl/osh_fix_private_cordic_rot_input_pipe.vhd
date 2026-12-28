---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2025-2026 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Input registers and gain compensation of the CORDIC rotation.
--
-- Pipeline without protection, derived from olo_fix_cordic_rot of Open Logic.
-- osh_fix_private_cordic_rot_input_core contains one pipeline per copy of the registers and votes the outputs.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_array.all;
    use work.en_cl_fix_pkg.all;
    use work.osh_fix_pkg.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_private_cordic_rot_input_pipe is
    generic (
        InMagFmt_g        : string;
        InAngFmt_g        : string;
        IntXyFmt_g        : string;
        Iterations_g      : positive;
        GainCorrCoefFmt_g : string
    );
    port (
        -- Control Ports
        Clk       : in    std_logic;
        Rst       : in    std_logic;
        -- Input
        In_Valid  : in    std_logic;
        In_Mag    : in    std_logic_vector(fixFmtWidthFromString(InMagFmt_g) - 1 downto 0);
        In_Ang    : in    std_logic_vector(fixFmtWidthFromString(InAngFmt_g) - 1 downto 0);
        -- Output
        Out_Valid : out   std_logic;
        Out_Mag   : out   std_logic_vector(fixFmtWidthFromString(IntXyFmt_g) - 1 downto 0);
        Out_Ang   : out   std_logic_vector(fixFmtWidthFromString(InAngFmt_g) - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_private_cordic_rot_input_pipe is

    -- Formats
    constant InMagFmt_c        : FixFormat_t := cl_fix_format_from_string(InMagFmt_g);
    constant InAngFmt_c        : FixFormat_t := cl_fix_format_from_string(InAngFmt_g);
    constant IntXyFmt_c        : FixFormat_t := cl_fix_format_from_string(IntXyFmt_g);
    constant GainCorrCoefFmt_c : FixFormat_t := choose(compareNoCase(GainCorrCoefFmt_g, "NONE"),
                                                       FixFmt_Unused_c,
                                                       fixFmtFromStringTolerant(GainCorrCoefFmt_g));

    function cordicGain (iterations : integer) return real is
        variable Gain_v : real := 1.0;
    begin

        for i in 0 to iterations-1 loop
            Gain_v := Gain_v * sqrt(1.0+2.0**(-2.0*real(i)));
        end loop;

        return Gain_v;
    end function;

    constant GcCoef_c : std_logic_vector(cl_fix_width(GainCorrCoefFmt_c)-1 downto 0) := cl_fix_from_real(1.0/cordicGain(Iterations_g), GainCorrCoefFmt_c);

begin

    -- *** Gain Correction and Input registers***
    -- Compensation Enabled
    g_gain_comp : if not compareNoCase(GainCorrCoefFmt_g, "NONE") generate
        signal In_Mag_Reg   : std_logic_vector(cl_fix_width(InMagFmt_c)-1 downto 0);
        signal In_Ang_Reg   : std_logic_vector(cl_fix_width(InAngFmt_c)-1 downto 0);
        signal In_Valid_Reg : std_logic;
    begin

        p_registers : process (Clk) is
        begin
            if rising_edge(Clk) then
                -- Input Regiseter
                In_Mag_Reg   <= In_Mag;
                In_Ang_Reg   <= In_Ang;
                In_Valid_Reg <= In_Valid;

                -- Compensate multiplier latency
                Out_Ang <= In_Ang_Reg;

                -- Reset
                if Rst = '1' then
                    In_Valid_Reg <= '0';
                end if;
            end if;
        end process;

        i_mult_i : entity work.osh_fix_mult_pipe
            generic map (
                AFmt_g      => to_string(InMagFmt_c),
                BFmt_g      => to_string(GainCorrCoefFmt_c),
                ResultFmt_g => to_string(IntXyFmt_c),
                Round_g     => FixRound_Trunc_c,
                Saturate_g  => FixSaturate_None_c,
                OpRegs_g    => 1,
                RoundReg_g  => "NO",
                SatReg_g    => "NO"
            )
            port map (
                Clk         => Clk,
                Rst         => Rst,
                In_Valid    => In_Valid_Reg,
                In_A        => In_Mag_Reg,
                In_B        => GcCoef_c,
                Out_Valid   => Out_Valid,
                Out_Result  => Out_Mag
            );

    end generate;

    -- Compensation EnablDisabled
    g_no_gain_comp : if compareNoCase(GainCorrCoefFmt_g, "NONE") generate
        signal In_Mag_Reg   : std_logic_vector(cl_fix_width(InMagFmt_c)-1 downto 0);
        signal In_Ang_Reg   : std_logic_vector(cl_fix_width(InAngFmt_c)-1 downto 0);
        signal In_Valid_Reg : std_logic;
    begin

        p_registers : process (Clk) is
        begin
            if rising_edge(Clk) then
                -- Input Regiseter
                In_Mag_Reg   <= In_Mag;
                In_Ang_Reg   <= In_Ang;
                In_Valid_Reg <= In_Valid;

                -- Reset
                if Rst = '1' then
                    In_Valid_Reg <= '0';
                end if;
            end if;
        end process;

        -- Directly assign inputs (register is in main cordic process)
        Out_Ang   <= In_Ang_Reg;
        Out_Mag   <= cl_fix_resize(In_Mag_Reg, InMagFmt_c, IntXyFmt_c, Trunc_s, None_s);
        Out_Valid <= In_Valid_Reg;

    end generate;

end architecture;
