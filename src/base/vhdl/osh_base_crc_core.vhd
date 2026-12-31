---------------------------------------------------------------------------------------------------
-- Copyright (c) 2025 by Oliver Bruendler
-- Authors: Oliver Bruendler, Rene Brglez
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description:
---------------------------------------------------------------------------------------------------
-- A CRC generator based on a linear-feedback shifter register. Can be used to generate CRCs to add
-- on TX side or to calculate CRCs to compare to received CRC on RX side.
--
-- Documentation: doc/base/osh_base_crc.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_crc of Open Logic.
-- Wrappers:
--   osh_base_crc                     plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_crc_dtmr                ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_crc_core is
    generic (
        DataWidth_g     : positive;
        Polynomial_g    : std_logic_vector;  -- according to https://crccalc.com/?crc=01&method=CRC-8&datatype=hex&outtype=bin
        InitialValue_g  : std_logic_vector := "0";
        BitOrder_g      : string           := "MSB_FIRST";  -- "MSB_FIRST" or "LSB_FIRST"
        ByteOrder_g     : string           := "NONE";  -- "NONE", "MSB_FIRST" or "LSB_FIRST"
        BitflipOutput_g : boolean          := false;
        XorOutput_g     : std_logic_vector := "0";
        AsyncReset_g    : boolean          := false;
        ResetAll_g      : boolean          := false;
        Tmr_g           : tmr_mode_t       := TmrNone_c
    );
    port (
        -- Control Ports
        Clk       : in    std_logic;
        Rst       : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Data   : in    tmr_slv_t(Tmr_g'range)(DataWidth_g-1 downto 0);
        In_Valid  : in    tmr_sl_t(Tmr_g'range)                            := (others => '1');
        In_Ready  : out   tmr_sl_t(Tmr_g'range);
        In_Last   : in    tmr_sl_t(Tmr_g'range)                            := (others => '0');
        In_First  : in    tmr_sl_t(Tmr_g'range)                            := (others => '0');
        In_Be     : in    tmr_slv_t(Tmr_g'range)(DataWidth_g/8-1 downto 0) := (others => (others => '1'));
        -- Output
        Out_Crc   : out   tmr_slv_t(Tmr_g'range)(Polynomial_g'range);
        Out_Valid : out   tmr_sl_t(Tmr_g'range);
        Out_Ready : in    tmr_sl_t(Tmr_g'range)                            := (others => '1')
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_crc_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Constants
    constant EntityName_c          : string                                  := "osh_base_crc";
    constant CrcWidth_c            : natural                                 := Polynomial_g'length;
    constant BeMode_c              : boolean                                 := choose(DataWidth_g mod 8 = 0, true, false);
    constant ZeroPoly_c            : std_logic_vector(CrcWidth_c-1 downto 0) := (others => '0');
    -- Resized constants - required because modelsim does not compile choose() if inputs have different size, even if
    -- .. the input in question is not selected
    constant InitialValueResized_c : std_logic_vector(CrcWidth_c-1 downto 0) := std_logic_vector(resize(signed(InitialValue_g), CrcWidth_c));
    constant XorValueResized_c     : std_logic_vector(CrcWidth_c-1 downto 0) := std_logic_vector(resize(signed(XorOutput_g), CrcWidth_c));
    constant InitialValue_c        : std_logic_vector(CrcWidth_c-1 downto 0) := choose(InitialValue_g = "0", ZeroPoly_c, InitialValueResized_c);
    constant XorOutput_c           : std_logic_vector(CrcWidth_c-1 downto 0) := choose(XorOutput_g = "0", ZeroPoly_c, XorValueResized_c);

    -- Two Process Method
    type TwoProcess_r is record
        Lfsr     : std_logic_vector(CrcWidth_c-1 downto 0);
        Crc      : std_logic_vector(CrcWidth_c-1 downto 0);
        OutValid : std_logic;
    end record;

    -- Reset value of every register
    constant TwoProcessRst_c : TwoProcess_r := (
        Lfsr     => InitialValue_c,
        Crc      => (others => '0'),
        OutValid => '0'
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
            Lfsr     => tmrVote(Regs(0).Lfsr, Regs(1).Lfsr, Regs(2).Lfsr),
            Crc      => tmrVote(Regs(0).Crc, Regs(1).Crc, Regs(2).Crc),
            OutValid => tmrVote(Regs(0).OutValid, Regs(1).OutValid, Regs(2).OutValid)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Signals
    signal In_Ready_I : tmr_sl_t(Tmr_g'range);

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
        report "osh_base_crc_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    assert compareNoCase(BitOrder_g, "MSB_FIRST") or compareNoCase(BitOrder_g, "LSB_FIRST")
        report errorMessage(EntityName_c, "Illegal value for BitOrder_g")
        severity error;

    assert compareNoCase(ByteOrder_g, "NONE") or compareNoCase(ByteOrder_g, "LSB_FIRST") or compareNoCase(ByteOrder_g, "MSB_FIRST")
        report errorMessage(EntityName_c, "Illegal value for ByteOrder_g")
        severity error;

    assert compareNoCase(ByteOrder_g, "NONE") or DataWidth_g mod 8 = 0
        report errorMessage(EntityName_c, "For DataWidth_g not being a multiple of 8, only ByteOrder_g=NONE is allowed")
        severity error;

    assert InitialValue_c'length = CrcWidth_c
        report errorMessage(EntityName_c, "InitialValue_g must have the same length as Polynomial_g")
        severity error;

    assert XorOutput_c'length = CrcWidth_c
        report errorMessage(EntityName_c, "XorOutput_g must have the same length as Polynomial_g")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v        : TwoProcess_r;
            variable Input_v     : std_logic_vector(DataWidth_g-1 downto 0);
            variable Lfsr_v      : std_logic_vector(CrcWidth_c-1 downto 0);
            variable InBit_v     : std_logic;
            variable Out_v       : std_logic_vector(CrcWidth_c-1 downto 0);
            variable InputHigh_v : natural;
            variable ShiftBits_v : natural;
        begin
            -- Hold variables stable
            c := r_vote(copy);
            v := c;

            -- In_Last and In_Be are only defined for a beat (AXI4-Stream), so the byte-enable window is evaluated
            -- for an accepted beat only. Input_v and InputHigh_v are used in the branch of an accepted beat only.
            if (BeMode_c and In_Last(copy) = '1' and In_Valid(copy) = '1' and In_Ready_I(copy) = '1') then
                InputHigh_v := count(In_Be(copy), '1') * 8 - 1;

                -- Zero the invalid (upper) bytes so the full-width reversals below bring in zeros
                -- when the valid window is re-aligned to the LSB.
                Input_v := (others => '0');

                -- Copy the valid data byte-by-byte in a fixed-range loop (variable-index slices are
                -- not synthesizable).
                for i in 0 to In_Be(copy)'length - 1 loop
                    if (i * 8 <= InputHigh_v) then
                        Input_v((i + 1) * 8 - 1 downto i * 8) := In_Data(copy)((i + 1) * 8 - 1 downto i * 8);
                    end if;
                end loop;

            else
                Input_v     := In_Data(copy);
                InputHigh_v := In_Data(copy)'high;
            end if;

            -- Handle Input permutation (LFSR always processes MSB first). The reversals act on the
            -- valid, LSB-aligned window [InputHigh_v:0]. Each windowed reversal is done as a
            -- full-width (statically bounded) reversal followed by a variable right-shift that
            -- re-aligns the window to the LSB. A variable-width slice into a reversal function is
            -- NOT synthesizable and silently drops the data in hardware, so it must be avoided.
            ShiftBits_v := In_Data(copy)'high - InputHigh_v;
            if compareNoCase(BitOrder_g, "MSB_FIRST") then
                if compareNoCase(ByteOrder_g, "LSB_FIRST") then
                    Input_v := std_logic_vector(shift_right(unsigned(invertByteOrder(Input_v)), ShiftBits_v));
                end if;
            else
                if compareNoCase(ByteOrder_g, "MSB_FIRST") then
                    Input_v := std_logic_vector(shift_right(unsigned(invertByteOrder(Input_v)), ShiftBits_v));
                end if;
                Input_v := std_logic_vector(shift_right(unsigned(invertBitOrder(Input_v)), ShiftBits_v));
            end if;

            -- Reset valid after output transmitted
            if c.OutValid = '1' and Out_Ready(copy) = '1' then
                v.OutValid := '0';
            end if;

            -- Normal Operation
            if In_Valid(copy) = '1' and In_Ready_I(copy) = '1' then

                -- First Handling
                if In_First(copy) = '1' then
                    Lfsr_v := InitialValue_c;
                else
                    Lfsr_v := c.Lfsr;
                end if;

                -- Iterate over all bits of In_Data, including those disabled by In_Be
                -- The loop bounds must be static, as variable ranges are not synthesizable
                for bit in In_Data(copy)'high downto 0 loop

                    -- Only execute for the valid bits in input.
                    if bit <= InputHigh_v then

                        -- Input Handling
                        InBit_v := Input_v(bit) xor Lfsr_v(Lfsr_v'high);

                        -- XOR handling
                        Lfsr_v := Lfsr_v(Lfsr_v'high-1 downto 0) & '0';
                        if InBit_v = '1' then
                            Lfsr_v := Lfsr_v xor Polynomial_g;
                        end if;

                    end if;

                end loop;

                -- Output Data
                Out_v := Lfsr_v;
                if BitflipOutput_g then
                    Out_v := invertBitOrder(Out_v);
                end if;
                v.Crc := Out_v xor XorOutput_c;

                -- Last Handling
                if In_Last(copy) = '1' then
                    Lfsr_v     := InitialValue_c;
                    v.OutValid := '1';
                end if;
                v.Lfsr := Lfsr_v;
            end if;

            -- Assign signal
            r_next(copy) <= v;
        end process;

        -- Checks of the byte enables of an accepted beat (simulation only)
        -- synthesis translate_off
        p_check : process (Clk) is
            variable BePlus_v : std_logic_vector(DataWidth_g/8-1 downto 0);
        begin
            if rising_edge(Clk) then
                if In_Valid(copy) = '1' and In_Ready_I(copy) = '1' then
                    if BeMode_c and In_Last(copy) = '1' then
                        BePlus_v := std_logic_vector(unsigned(In_Be(copy)) + 1);
                        assert (In_Be(copy) and BePlus_v) = zerosVector(In_Be(copy)'length)
                            report errorMessage(EntityName_c, "In_Be must have LSB asserted and all asserted bits must be contiguous. " &
                                   "Trailing-Only Byte-Enable convention violated.")
                            severity error;
                    elsif BeMode_c then
                        assert In_Be(copy) = onesVector(In_Be(copy)'length)
                            report errorMessage(EntityName_c, "In_Be is de-asserted while In_Last='0'. Trailing-Only Byte-Enable convention violated.")
                            severity warning;
                    else
                        assert In_Be(copy) = onesVector(In_Be(copy)'length)
                            report errorMessage(EntityName_c, "In_Be is ignored when DataWidth_g is not a multiple of 8.")
                            severity warning;
                    end if;
                end if;
            end if;
        end process;

        -- synthesis translate_on

        -- Combinatorial handling
        In_Ready_I(copy) <= Out_Ready(copy) or not r_vote(copy).OutValid;

        -- Forward internal signal to outputs
        Out_Crc(copy)   <= r_vote(copy).Crc;
        Out_Valid(copy) <= r_vote(copy).OutValid;
        In_Ready(copy)  <= In_Ready_I(copy);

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

end architecture;
