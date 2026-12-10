---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Benoit Stef, Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a very basic strobe generator. It produces pulses with a duration
-- of one clock cycle at a given frequency.
--
-- Documentation:
-- https://github.com/open-logic/open-logic/blob/main/doc/base/olo_base_strobe_gen.md
--
-- Note: The link points to the documentation of the latest release. If you
--       use an older version, the documentation might not match the code.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.olo_base_pkg_math.all;
    use work.olo_base_pkg_string.all;
    use work.olo_base_pkg_attribute.all;
    use work.olo_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity Declaration
---------------------------------------------------------------------------------------------------
entity olo_base_strobe_gen is
    generic (
        FreqClkHz_g      : real;
        FreqStrobeHz_g   : real;
        FractionalMode_g : boolean := false;
        AsyncReset_g     : boolean := false;
        ResetAll_g       : boolean := false;
        Tmr_g            : boolean := false
    );
    port (
        Clk         : in    std_logic;
        Rst         : in    std_logic;
        In_Sync     : in    std_logic := '0';
        Out_Valid   : out   std_logic;
        Out_Ready   : in    std_logic := '1'
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture Declaration
---------------------------------------------------------------------------------------------------
architecture rtl of olo_base_strobe_gen is

    -- Counter Period
    constant EntityName_c             : string  := "olo_base_strobe_gen";
    constant PeriodCountsFractional_c : integer := integer(work.olo_base_pkg_math.min(round(FreqClkHz_g / FreqStrobeHz_g * 100.0), real(integer'high)));
    constant PeriodCountsInteger_c    : integer := integer(round(FreqClkHz_g / FreqStrobeHz_g));
    constant PeriodCounts_c           : integer := choose(FractionalMode_g, PeriodCountsFractional_c, PeriodCountsInteger_c);

    -- Fractional mode increments by 100 every cycle
    constant Increment_c  : integer := choose(FractionalMode_g, 100, 1);
    constant WrapBorder_c : integer := PeriodCounts_c - Increment_c;

    -- *** Two Process Method ***
    type TwoProcess_r is record
        Count    : integer range 0 to PeriodCounts_c-1;
        OutValid : std_logic;
        SyncLast : std_logic;
    end record;

    -- Reset value of every register
    constant TwoProcessRst_c : TwoProcess_r := (
        Count    => 0,
        OutValid => '0',
        SyncLast => '0'
    );

    signal r, r_next : TwoProcess_r;

begin

    -- Fractional mode is only lsupported for a factor < 1'000'000 between FreqClkHz_g and FreqStrobeHz_g
    assert not (FractionalMode_g and (FreqClkHz_g / FreqStrobeHz_g >= 1.0e6))
        report errorMessage(EntityName_c, "Fractional mode is only supported for FreqClkHz_g < 1'000'000 x FreqStrobeHz_g")
        severity failure;

    -- Ratio between FreqClkHz_g and FreqStrobeHz_g must be <= 2'147'483'000
    assert (FreqClkHz_g / FreqStrobeHz_g <= 214748000.0)
        report errorMessage(EntityName_c, "FreqClkHz_g / FreqStrobeHz_g must be <= 2'147'483'000")
        severity failure;

    -- *** Combinatorial Process ***
    p_comb : process (all) is
        variable v : TwoProcess_r;
    begin
        -- *** hold variables stable ***
        v := r;

        -- Sync
        if (In_Sync = '1') and (r.SyncLast = '0') then
            v.Count    := 0;
            v.OutValid := '1';
        -- Wraparound
        elsif r.Count >= WrapBorder_c then
            v.OutValid := '1';
            if FractionalMode_g then
                v.Count := r.Count - WrapBorder_c;
            else
                v.Count := 0;
            end if;
        -- Increment
        else
            -- Keep Out_Valid asserted until Out_Ready is asserted as well
            if Out_Ready = '1' then
                v.OutValid := '0';
            end if;
            v.Count := r.Count + Increment_c;
        end if;
        v.SyncLast := In_Sync;

        -- *** assign signal ***
        r_next <= v;
    end process;

    -- Outputs
    Out_Valid <= r.OutValid;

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
                Count    => majority(a.Count, b.Count, c.Count),
                OutValid => majority(a.OutValid, b.OutValid, c.OutValid),
                SyncLast => majority(a.SyncLast, b.SyncLast, c.SyncLast)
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

end architecture;
