---------------------------------------------------------------------------------------------------
-- Copyright (c) 2019 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2026 by Oliver Bründler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Tap chain of the parallel FIR filter, from the input registers of the multipliers to the output.
-- Runtime coefficients are only stored in the multiplier inputs. An upset there stays until the coefficient is written.
--
-- Pipeline without protection, derived from olo_fix_fir_dec_par_chtdm of Open Logic.
-- osh_fix_private_fir_par_core contains one pipeline per copy of the registers and votes the outputs.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_array.all;
    use work.osh_base_pkg_string.all;
    use work.en_cl_fix_pkg.all;
    use work.osh_fix_pkg.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_fix_private_fir_par_pipe is
    generic (
        InFmt_g        : string;
        CoefFmt_g      : string;
        AccuFmt_g      : string;
        OutFmt_g       : string;
        Channels_g     : positive;
        Taps_g         : positive;
        Stages_g       : positive;
        IsSymmetric_g  : boolean;
        Round_g        : string;
        Saturate_g     : string;
        MultRegs_g     : positive;
        CoefInit_g     : string;
        CoefWritable_g : boolean
    );
    port (
        -- Control Ports
        Clk            : in    std_logic;
        Rst            : in    std_logic;
        -- Input, one element per tap stage
        In_TapValid    : in    std_logic_vector(Stages_g - 1 downto 0);
        In_TapA        : in    std_logic_vector(Stages_g * fixFmtWidthFromString(InFmt_g) - 1 downto 0);
        In_TapC        : in    std_logic_vector(Stages_g * fixFmtWidthFromString(InFmt_g) - 1 downto 0);
        -- Coefficients (only used for CoefWritable_g = true)
        In_CoefWe      : in    std_logic_vector(Stages_g - 1 downto 0);
        In_Coef        : in    std_logic_vector(Stages_g * fixFmtWidthFromString(CoefFmt_g) - 1 downto 0);
        -- Decimation: only sums with Dec_Ena = 1 are forwarded to the output
        Dec_Ena        : in    std_logic;
        -- A cascade (only for several channels) and valid of the sum
        Out_ACasc      : out   std_logic_vector(Stages_g * fixFmtWidthFromString(InFmt_g) - 1 downto 0);
        Out_ChainValid : out   std_logic;
        -- Output
        Out_Valid      : out   std_logic;
        Out_Data       : out   std_logic_vector(fixFmtWidthFromString(OutFmt_g) - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_fix_private_fir_par_pipe is

    -- *** Formats ***
    constant InFmt_c   : FixFormat_t := cl_fix_format_from_string(InFmt_g);
    constant CoefFmt_c : FixFormat_t := cl_fix_format_from_string(CoefFmt_g);
    constant AccuFmt_c : FixFormat_t := cl_fix_format_from_string(AccuFmt_g);

    constant InWidth_c   : natural := cl_fix_width(InFmt_c);
    constant CoefWidth_c : natural := cl_fix_width(CoefFmt_c);

    -- *** Types ***
    subtype InData_t   is std_logic_vector(cl_fix_width(InFmt_c) - 1 downto 0);
    subtype CoefData_t is std_logic_vector(cl_fix_width(CoefFmt_c) - 1 downto 0);
    subtype AccuData_t is std_logic_vector(cl_fix_width(AccuFmt_c) - 1 downto 0);

    type InData_a   is array (natural range <>) of InData_t;
    type CoefData_a is array (natural range <>) of CoefData_t;
    type AccuData_a is array (natural range <>) of AccuData_t;

    -- *** Functions ***
    -- Taps not specified in the initialization string are initialized to zero
    function getCoefInit return CoefData_a is
        constant InitReal_c : RealArray_t                 := fromString(CoefInit_g);
        variable Coefs_v    : CoefData_a(0 to Taps_g - 1) := (others => (others => '0'));
    begin

        for i in 0 to Taps_g - 1 loop
            if i <= InitReal_c'high then
                Coefs_v(i) := cl_fix_from_real(InitReal_c(i), CoefFmt_c);
            end if;
        end loop;

        return Coefs_v;
    end function;

    constant CoefInit_c : CoefData_a(0 to Taps_g - 1) := getCoefInit;

    -- A multiplier is only required if the coefficient can be different from zero
    function tapRequiresMult (tap : natural) return boolean is
    begin
        return CoefWritable_g or unsigned(CoefInit_c(tap)) /= 0;
    end function;

    -- *** Signals ***
    signal CoefData   : CoefData_a(0 to Stages_g - 1);
    signal CoefWe     : std_logic_vector(0 to Stages_g - 1);
    signal TapData    : InData_a(0 to Stages_g - 1);
    signal ACascOut   : InData_a(0 to Stages_g - 1);
    signal AddChain   : AccuData_a(0 to Stages_g);
    signal ChainValid : std_logic;
    signal SumValid   : std_logic;

begin

    -- Fixed coefficients are constants inside of the pipeline, so the synthesis tool can optimize the multipliers
    g_coef_fixed : if not CoefWritable_g generate
        CoefData <= CoefInit_c(0 to Stages_g - 1);
        CoefWe   <= (others => '1');
    end generate;

    g_coef_writable : if CoefWritable_g generate

        g_stage : for i in 0 to Stages_g - 1 generate
            CoefData(i) <= In_Coef((i + 1) * CoefWidth_c - 1 downto i * CoefWidth_c);
            CoefWe(i)   <= In_CoefWe(i);
        end generate;

    end generate;

    AddChain(0) <= (others => '0');

    g_tap : for i in 0 to Stages_g - 1 generate
        signal TapOutValid : std_logic;
    begin

        g_madd : if tapRequiresMult(i) and not IsSymmetric_g generate

            i_madd : entity work.osh_fix_madd_pipe
                generic map (
                    InBIsCoef_g   => true,
                    ACascade_g    => true,
                    AFmt_g        => InFmt_g,
                    BFmt_g        => CoefFmt_g,
                    AddChainFmt_g => AccuFmt_g,
                    MultRegs_g    => MultRegs_g
                )
                port map (
                    Clk        => Clk,
                    Rst        => Rst,
                    InAC_Valid => In_TapValid(i),
                    InA_Data   => TapData(i),
                    InB_Valid  => CoefWe(i),
                    InB_Data   => CoefData(i),
                    MaccIn     => AddChain(i),
                    ACascOut   => ACascOut(i),
                    Out_Valid  => TapOutValid,
                    Out_Data   => AddChain(i + 1)
                );

        end generate;

        -- Symmetric: The samples are delayed outside of the pipeline to compensate for the latency of the adder chain
        g_madd_sym : if tapRequiresMult(i) and IsSymmetric_g generate

            -- Odd number of taps: The center tap has no partner and hence does not use a pre-adder. There
            -- the A cascade registers provide the latency of the pre-adder and input C is unused.
            i_madd : entity work.osh_fix_madd_pipe
                generic map (
                    PreAdd_g      => 2 * i /= Taps_g - 1,
                    InBIsCoef_g   => true,
                    ACascade_g    => 2 * i = Taps_g - 1,
                    AFmt_g        => InFmt_g,
                    BFmt_g        => CoefFmt_g,
                    CFmt_g        => InFmt_g,
                    AddChainFmt_g => AccuFmt_g,
                    MultRegs_g    => MultRegs_g
                )
                port map (
                    Clk        => Clk,
                    Rst        => Rst,
                    InAC_Valid => In_TapValid(i),
                    InA_Data   => TapData(i),
                    InC_Data   => In_TapC((i + 1) * InWidth_c - 1 downto i * InWidth_c),
                    InB_Valid  => CoefWe(i),
                    InB_Data   => CoefData(i),
                    MaccIn     => AddChain(i),
                    Out_Valid  => TapOutValid,
                    Out_Data   => AddChain(i + 1)
                );

        end generate;

        -- Coefficient fixed to zero: No multiplier, only the registers that keep the timing of osh_fix_madd
        g_no_madd : if not tapRequiresMult(i) generate
            signal VldPipe : std_logic_vector(0 to MultRegs_g + 2);
        begin

            -- A cascade (symmetric filters do not have one)
            g_a_cascade : if not IsSymmetric_g generate
                signal A_0 : InData_t;
            begin

                p_a_cascade : process (Clk) is
                begin
                    if rising_edge(Clk) then
                        if In_TapValid(i) = '1' then
                            A_0 <= TapData(i);
                        end if;
                        ACascOut(i) <= A_0;

                        -- Reset
                        if Rst = '1' then
                            A_0         <= (others => '0');
                            ACascOut(i) <= (others => '0');
                        end if;
                    end if;
                end process;

            end generate;

            p_no_madd : process (Clk) is
            begin
                if rising_edge(Clk) then
                    -- Adder chain
                    AddChain(i + 1) <= AddChain(i);

                    -- Valid
                    VldPipe <= In_TapValid(i) & VldPipe(0 to VldPipe'high - 1);

                    -- Reset
                    if Rst = '1' then
                        AddChain(i + 1) <= (others => '0');
                        VldPipe         <= (others => '0');
                    end if;
                end if;
            end process;

            TapOutValid <= VldPipe(VldPipe'high);

        end generate;

        -- All taps run with the same timing, the output of the last tap marks the valid sums
        g_last : if i = Stages_g - 1 generate
            ChainValid <= TapOutValid;
        end generate;

        -- Cascade to the next tap. With several channels, there is a delay outside of the pipeline in between.
        g_next : if i < Stages_g - 1 and Channels_g = 1 and not IsSymmetric_g generate
            TapData(i + 1) <= ACascOut(i);
        end generate;

        g_first : if i = 0 or Channels_g > 1 or IsSymmetric_g generate
            TapData(i) <= In_TapA((i + 1) * InWidth_c - 1 downto i * InWidth_c);
        end generate;

        g_acasc : if Channels_g > 1 and not IsSymmetric_g generate
            Out_ACasc((i + 1) * InWidth_c - 1 downto i * InWidth_c) <= ACascOut(i);
        end generate;

        g_no_acasc : if Channels_g = 1 or IsSymmetric_g generate
            Out_ACasc((i + 1) * InWidth_c - 1 downto i * InWidth_c) <= (others => '0');
        end generate;

    end generate;

    Out_ChainValid <= ChainValid;
    SumValid       <= ChainValid and Dec_Ena;

    i_resize : entity work.osh_fix_resize_pipe
        generic map (
            AFmt_g      => AccuFmt_g,
            ResultFmt_g => OutFmt_g,
            Round_g     => Round_g,
            Saturate_g  => Saturate_g,
            RoundReg_g  => "YES",
            SatReg_g    => "YES"
        )
        port map (
            Clk        => Clk,
            Rst        => Rst,
            In_Valid   => SumValid,
            In_A       => AddChain(Stages_g),
            Out_Valid  => Out_Valid,
            Out_Result => Out_Data
        );

end architecture;
