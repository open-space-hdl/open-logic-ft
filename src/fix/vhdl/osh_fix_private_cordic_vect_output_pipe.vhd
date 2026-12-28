---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2025-2026 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Quadrant correction, gain compensation and output format conversion of the CORDIC vectoring.
--
-- Pipeline without protection, derived from olo_fix_cordic_vect of Open Logic.
-- osh_fix_private_cordic_vect_output_core contains one pipeline per copy of the registers and votes the outputs.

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
entity osh_fix_private_cordic_vect_output_pipe is
    generic (
        IntXyFmt_g        : string;
        IntAngFmt_g       : string;
        OutMagFmt_g       : string;
        OutAngFmt_g       : string;
        Iterations_g      : positive;
        GainCorrCoefFmt_g : string;
        Round_g           : string;
        Saturate_g        : string
    );
    port (
        -- Control Ports
        Clk       : in    std_logic;
        Rst       : in    std_logic;
        -- Input
        In_Valid  : in    std_logic;
        In_X      : in    std_logic_vector(fixFmtWidthFromString(IntXyFmt_g) - 1 downto 0);
        In_Z      : in    std_logic_vector(fixFmtWidthFromString(IntAngFmt_g) - 1 downto 0);
        In_Quad   : in    std_logic_vector(1 downto 0);
        -- Output
        Out_Valid : out   std_logic;
        Out_Mag   : out   std_logic_vector(fixFmtWidthFromString(OutMagFmt_g) - 1 downto 0);
        Out_Ang   : out   std_logic_vector(fixFmtWidthFromString(OutAngFmt_g) - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_private_cordic_vect_output_pipe is

    -- Formats
    constant OutMagFmt_c           : FixFormat_t   := cl_fix_format_from_string(OutMagFmt_g);
    constant OutAngFmt_c           : FixFormat_t   := cl_fix_format_from_string(OutAngFmt_g);
    constant IntXyFmt_c            : FixFormat_t   := cl_fix_format_from_string(IntXyFmt_g);
    constant IntAngFmt_c           : FixFormat_t   := cl_fix_format_from_string(IntAngFmt_g);
    constant GainCorrCoefFmt_c     : FixFormat_t   := choose(compareNoCase(GainCorrCoefFmt_g, "NONE"),
                                                             FixFmt_Unused_c,
                                                             fixFmtFromStringTolerant(GainCorrCoefFmt_g));
    constant UnsignedAngleIntFmt_c : FixFormat_t   := (0, 0, IntAngFmt_c.F);
    constant Round_c               : FixRound_t    := cl_fix_round_from_string(Round_g);
    constant Saturate_c            : FixSaturate_t := cl_fix_saturate_from_string(Saturate_g);

    function cordicGain (iterations : integer) return real is
        variable Gain_v : real := 1.0;
    begin

        for i in 0 to iterations-1 loop
            Gain_v := Gain_v * sqrt(1.0+2.0**(-2.0*real(i)));
        end loop;

        return Gain_v;
    end function;

    -- Constants
    constant GcCoef_c     : std_logic_vector(cl_fix_width(GainCorrCoefFmt_c)-1 downto 0) := cl_fix_from_real(1.0/cordicGain(Iterations_g), GainCorrCoefFmt_c);
    constant AngInt_0_5_c : std_logic_vector(cl_fix_width(IntAngFmt_c)-1 downto 0)       := cl_fix_from_real(0.5, UnsignedAngleIntFmt_c);
    constant AngInt_1_0_c : std_logic_vector(cl_fix_width(IntAngFmt_c)-1 downto 0)       := cl_fix_from_real(0.0, UnsignedAngleIntFmt_c);

    signal GcAng : std_logic_vector(cl_fix_width(OutAngFmt_c)-1 downto 0);
    signal GcMag : std_logic_vector(cl_fix_width(IntXyFmt_c)-1 downto 0);
    signal GcVld : std_logic;

begin

    p_quadrant : process (Clk) is
    begin
        if rising_edge(Clk) then
            GcVld <= In_Valid;
            GcMag <= In_X;

            case In_Quad is
                when "00" => GcAng <= cl_fix_resize(In_Z, IntAngFmt_c, OutAngFmt_c, Trunc_s, None_s);
                when "10" => GcAng <= cl_fix_sub(AngInt_0_5_c, IntAngFmt_c, In_Z, IntAngFmt_c, OutAngFmt_c, Trunc_s, None_s);
                when "11" => GcAng <= cl_fix_add(AngInt_0_5_c, IntAngFmt_c, In_Z, IntAngFmt_c, OutAngFmt_c, Trunc_s, None_s);
                when "01" => GcAng <= cl_fix_sub(AngInt_1_0_c, IntAngFmt_c, In_Z, IntAngFmt_c, OutAngFmt_c, Trunc_s, None_s);
                when others => null; -- unreachable code
            end case;

            -- Reset
            if Rst = '1' then
                GcVld <= '0';
            end if;
        end if;
    end process;

    g_no_gain_comp : if compareNoCase(GainCorrCoefFmt_g, "NONE") generate

        -- Resize Magnitued
        i_resize_mag : entity work.osh_fix_resize_pipe
            generic map (
                AFmt_g      => to_string(IntXyFmt_c),
                ResultFmt_g => to_string(OutMagFmt_c),
                Round_g     => to_string(Round_c),
                Saturate_g  => to_string(Saturate_c),
                RoundReg_g  => "YES",
                SatReg_g    => "YES"
            )
            port map (
                Clk         => Clk,
                Rst         => Rst,
                In_Valid    => GcVld,
                In_A        => GcMag,
                Out_Valid   => Out_Valid,
                Out_Result  => Out_Mag
            );

        -- Delay Angle
        i_delay_angle : entity work.osh_base_delay_core
            generic map (
                Width_g         => cl_fix_width(OutAngFmt_c),
                Delay_g         => 2,
                RstState_g      => false
            )
            port map (
                Clk         => Clk,
                Rst(0)      => Rst,
                In_Data(0)  => GcAng,
                Out_Data(0) => Out_Ang
            );

    end generate;

    -- Compensation Enabled
    g_gain_comp : if not compareNoCase(GainCorrCoefFmt_g, "NONE") generate

        i_mult_mag : entity work.osh_fix_mult_pipe
            generic map (
                AFmt_g      => to_string(IntXyFmt_c),
                BFmt_g      => to_string(GainCorrCoefFmt_c),
                ResultFmt_g => to_string(OutMagFmt_c),
                Round_g     => to_string(Round_c),
                Saturate_g  => to_string(Saturate_c),
                RoundReg_g  => "YES",
                SatReg_g    => "YES",
                OpRegs_g    => 1
            )
            port map (
                Clk         => Clk,
                Rst         => Rst,
                In_Valid    => GcVld,
                In_A        => GcMag,
                In_B        => GcCoef_c,
                Out_Valid   => Out_Valid,
                Out_Result  => Out_Mag
            );

        -- Delay Angle
        i_delay_angle : entity work.osh_base_delay_core
            generic map (
                Width_g         => cl_fix_width(OutAngFmt_c),
                Delay_g         => 3,
                RstState_g      => false
            )
            port map (
                Clk         => Clk,
                Rst(0)      => Rst,
                In_Data(0)  => GcAng,
                Out_Data(0) => Out_Ang
            );

    end generate;

end architecture;
