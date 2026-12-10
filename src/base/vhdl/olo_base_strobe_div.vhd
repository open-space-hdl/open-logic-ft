---------------------------------------------------------------------------------------------------
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Benoit Stef, Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This is a very basic strobe divider. It forwards only every Nth single
-- cycle pulse to the output.
--
-- Documentation:
-- https://github.com/open-logic/open-logic/blob/main/doc/base/olo_base_strobe_div.md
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
    use work.olo_base_pkg_math.all;
    use work.olo_base_pkg_attribute.all;
    use work.olo_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity Declaration
---------------------------------------------------------------------------------------------------
entity olo_base_strobe_div is
    generic (
        MaxRatio_g   : positive;
        Latency_g    : natural range 0 to 1 := 1;
        AsyncReset_g : boolean              := false;
        ResetAll_g   : boolean              := false;
        Tmr_g        : boolean              := false
    );
    port (
        Clk         : in    std_logic;
        Rst         : in    std_logic;
        In_Ratio    : in    std_logic_vector(log2ceil(MaxRatio_g)-1 downto 0) := toUslv(MaxRatio_g-1, log2ceil(MaxRatio_g));
        In_Valid    : in    std_logic;
        Out_Valid   : out   std_logic;
        Out_Ready   : in    std_logic                                         := '1'
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture Declaration
---------------------------------------------------------------------------------------------------
architecture rtl of olo_base_strobe_div is

    -- *** Two Process Method ***
    type TwoProcess_r is record
        Count    : natural range 0 to MaxRatio_g-1;
        OutValid : std_logic;
    end record;

    -- Reset value of every register
    constant TwoProcessRst_c : TwoProcess_r := (
        Count    => 0,
        OutValid => '0'
    );

    signal r, r_next : TwoProcess_r;

begin

    p_comb : process (all) is
        variable OutValid_v : std_logic;
        variable v          : TwoProcess_r;
    begin
        -- *** hold variables stable ***
        v := r;

        -- Ratio Counter
        if In_Valid = '1' then
            if r.Count >= unsigned(In_Ratio) or MaxRatio_g = 1 then
                v.Count    := 0;
                v.OutValid := '1';
            else
                v.Count := r.Count + 1;
            end if;
        end if;

        -- Latency Handling
        if Latency_g = 0 then
            OutValid_v := v.OutValid;
        else
            OutValid_v := r.OutValid;
        end if;

        -- Generate output Latency 1
        if OutValid_v = '1' and Out_Ready = '1' then
            v.OutValid := '0';
        end if;

        -- Outputs
        Out_Valid <= OutValid_v;

        -- *** assign signal ***
        r_next <= v;
    end process;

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

end architecture;
