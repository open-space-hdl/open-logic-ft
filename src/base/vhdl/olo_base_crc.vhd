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
-- Documentation:
-- https://github.com/open-logic/open-logic/blob/main/doc/base/olo_base_crc.md
--
-- Note: The link points to the documentation of the latest release. If you
--       use an older version, the documentation might not match the code.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.olo_base_pkg_logic.all;
    use work.olo_base_pkg_math.all;
    use work.olo_base_pkg_string.all;
    use work.olo_base_pkg_attribute.all;
    use work.olo_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity olo_base_crc is
    generic (
        DataWidth_g     : positive;
        Polynomial_g    : std_logic_vector;  -- according to https://crccalc.com/?crc=01&method=CRC-8&datatype=hex&outtype=bin
        InitialValue_g  : std_logic_vector := "0";
        BitOrder_g      : string           := "MSB_FIRST"; -- "MSB_FIRST" or "LSB_FIRST"
        ByteOrder_g     : string           := "NONE";      -- "NONE", "MSB_FIRST" or "LSB_FIRST"
        BitflipOutput_g : boolean          := false;
        XorOutput_g     : std_logic_vector := "0";
        AsyncReset_g    : boolean          := false;
        ResetAll_g      : boolean          := false;
        Tmr_g           : boolean          := false
    );
    port (
        -- Control Ports
        Clk              : in    std_logic;
        Rst              : in    std_logic;
        -- Input
        In_Data          : in    std_logic_vector(DataWidth_g-1 downto 0);
        In_Valid         : in    std_logic                                  := '1';
        In_Ready         : out   std_logic;
        In_Last          : in    std_logic                                  := '0';
        In_First         : in    std_logic                                  := '0';
        In_Be            : in    std_logic_vector(DataWidth_g/8-1 downto 0) := (others => '1');
        -- Output
        Out_Crc          : out   std_logic_vector(Polynomial_g'range);
        Out_Valid        : out   std_logic;
        Out_Ready        : in    std_logic                                  := '1'
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture Declaration
---------------------------------------------------------------------------------------------------

architecture rtl of olo_base_crc is

    -- Constants
    constant EntityName_c          : string                                  := "olo_base_crc";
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

    signal r, r_next : TwoProcess_r;

    -- Signals
    signal In_Ready_I : std_logic;

begin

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

    -- *** Combinatorial Process ***
    p_comb : process (all) is
        variable v           : TwoProcess_r;
        variable Input_v     : std_logic_vector(In_Data'range);
        variable Lfsr_v      : std_logic_vector(CrcWidth_c-1 downto 0);
        variable InBit_v     : std_logic;
        variable Out_v       : std_logic_vector(CrcWidth_c-1 downto 0);
        variable InputHigh_v : natural;
        variable ShiftBits_v : natural;
    begin
        -- Hold variables stable
        v := r;

        -- In_Last and In_Be are only defined for a beat (AXI4-Stream), so the byte-enable window is evaluated
        -- for an accepted beat only. Input_v and InputHigh_v are used in the branch of an accepted beat only.
        if (BeMode_c and In_Last = '1' and In_Valid = '1' and In_Ready_I = '1') then
            InputHigh_v := count(In_Be, '1') * 8 - 1;

            -- Zero the invalid (upper) bytes so the full-width reversals below bring in zeros
            -- when the valid window is re-aligned to the LSB.
            Input_v := (others => '0');

            -- Copy the valid data byte-by-byte in a fixed-range loop (variable-index slices are
            -- not synthesizable).
            for i in 0 to In_Be'length - 1 loop
                if (i * 8 <= InputHigh_v) then
                    Input_v((i + 1) * 8 - 1 downto i * 8) := In_Data((i + 1) * 8 - 1 downto i * 8);
                end if;
            end loop;

        else
            Input_v     := In_Data;
            InputHigh_v := In_Data'high;
        end if;

        -- Handle Input permutation (LFSR always processes MSB first). The reversals act on the
        -- valid, LSB-aligned window [InputHigh_v:0]. Each windowed reversal is done as a
        -- full-width (statically bounded) reversal followed by a variable right-shift that
        -- re-aligns the window to the LSB. A variable-width slice into a reversal function is
        -- NOT synthesizable and silently drops the data in hardware, so it must be avoided.
        ShiftBits_v := In_Data'high - InputHigh_v;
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
        if r.OutValid = '1' and Out_Ready = '1' then
            v.OutValid := '0';
        end if;

        -- Normal Operation
        if In_Valid = '1' and In_Ready_I = '1' then

            -- First Handling
            if In_First = '1' then
                Lfsr_v := InitialValue_c;
            else
                Lfsr_v := r.Lfsr;
            end if;

            -- Iterate over all bits of In_Data, including those disabled by In_Be
            -- The loop bounds must be static, as variable ranges are not synthesizable
            for bit in In_Data'high downto 0 loop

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
            if In_Last = '1' then
                Lfsr_v     := InitialValue_c;
                v.OutValid := '1';
            end if;
            v.Lfsr := Lfsr_v;
        end if;

        -- Assign signal
        r_next <= v;
    end process;

    -- Checks of the byte enables of an accepted beat (simulation only)
    -- synthesis translate_off
    p_check : process (Clk) is
        variable BePlus_v : std_logic_vector(In_Be'range);
    begin
        if rising_edge(Clk) then
            if In_Valid = '1' and In_Ready_I = '1' then
                if BeMode_c and In_Last = '1' then
                    BePlus_v := std_logic_vector(unsigned(In_Be) + 1);
                    assert (In_Be and BePlus_v) = zerosVector(In_Be'length)
                        report errorMessage(EntityName_c, "In_Be must have LSB asserted and all asserted bits must be contiguous. " &
                               "Trailing-Only Byte-Enable convention violated.")
                        severity error;
                elsif BeMode_c then
                    assert In_Be = onesVector(In_Be'length)
                        report errorMessage(EntityName_c, "In_Be is de-asserted while In_Last='0'. Trailing-Only Byte-Enable convention violated.")
                        severity warning;
                else
                    assert In_Be = onesVector(In_Be'length)
                        report errorMessage(EntityName_c, "In_Be is ignored when DataWidth_g is not a multiple of 8.")
                        severity warning;
                end if;
            end if;
        end if;
    end process;

    -- synthesis translate_on

    -- *** Sequential Process ***
    -- Every register is reset, so ResetAll_g has no effect.
    g_reg : if not Tmr_g generate

        p_seq : process (Clk, Rst) is
        begin
            if AsyncReset_g and Rst = '1' then
                r <= TwoProcessRst_c;
            elsif rising_edge(Clk) then
                r <= r_next;
                if not AsyncReset_g and Rst = '1' then
                    r <= TwoProcessRst_c;
                end if;
            end if;
        end process;

    end generate;

    -- *** Sequential Process, local TMR ***
    -- Three copies of the registers, each loading the next value computed from the voted value
    g_reg_tmr : if Tmr_g generate

        type TwoProcessTmr_t is array (0 to 2) of TwoProcess_r;

        function majority (a, b, c : TwoProcess_r) return TwoProcess_r is
        begin
            return (
                Lfsr     => majority(a.Lfsr, b.Lfsr, c.Lfsr),
                Crc      => majority(a.Crc, b.Crc, c.Crc),
                OutValid => majority(a.OutValid, b.OutValid, c.OutValid)
            );
        end function;

        signal RegCopies : TwoProcessTmr_t;

        -- Synthesis attributes - keep the copies apart, no automatic TMR of the copies
        attribute syn_preserve of RegCopies     : signal is SynPreserve_SuppressChanges_c;
        attribute dont_touch of RegCopies       : signal is DontTouch_SuppressChanges_c;
        attribute preserve of RegCopies         : signal is Preserve_SuppressChanges_c;
        attribute dont_merge of RegCopies       : signal is DontMerge_SuppressChanges_c;
        attribute syn_radhardlevel of RegCopies : signal is SynRadhardlevel_None_c;

    begin

        g_copy : for i in 0 to 2 generate
            -- Reset of the copy (own net, so that a testbench can upset a single copy)
            signal CopyRst : std_logic;
        begin

            CopyRst <= Rst;

            p_seq : process (Clk, CopyRst) is
            begin
                if AsyncReset_g and CopyRst = '1' then
                    RegCopies(i) <= TwoProcessRst_c;
                elsif rising_edge(Clk) then
                    RegCopies(i) <= r_next;
                    if not AsyncReset_g and CopyRst = '1' then
                        RegCopies(i) <= TwoProcessRst_c;
                    end if;
                end if;
            end process;

        end generate;

        r <= majority(RegCopies(0), RegCopies(1), RegCopies(2));

    end generate;

    -- Combinatorial handling
    In_Ready_I <= Out_Ready or not r.OutValid;

    -- Forward internal signal to outputs
    Out_Crc   <= r.Crc;
    Out_Valid <= r.OutValid;
    In_Ready  <= In_Ready_I;

end architecture;
