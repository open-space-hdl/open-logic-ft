---------------------------------------------------------------------------------------------------
-- Copyright (c) 2018 by Paul Scherrer Institute, Switzerland
-- Copyright (c) 2024 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This entity implements an efficient priority arbiter. The highest index of
-- the input has priority.
--
-- Documentation:
-- https://github.com/open-logic/open-logic/blob/main/doc/base/olo_base_arb_prio.md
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
    use work.olo_base_pkg_logic.all;
    use work.olo_base_pkg_attribute.all;
    use work.olo_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity Declaration
---------------------------------------------------------------------------------------------------
entity olo_base_arb_prio is
    generic (
        Width_g      : positive;
        Latency_g    : natural := 1;
        AsyncReset_g : boolean := false;
        ResetAll_g   : boolean := false;
        Tmr_g        : boolean := false
    );
    port (
        Clk        : in    std_logic;
        Rst        : in    std_logic;
        In_Req     : in    std_logic_vector(Width_g-1 downto 0);
        Out_Grant  : out   std_logic_vector(Width_g-1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture Declaration
---------------------------------------------------------------------------------------------------
architecture rtl of olo_base_arb_prio is

    -- Types
    type Data_t is array (natural range<>) of std_logic_vector(Out_Grant'range);

    -- Signals
    signal Grant_I : std_logic_vector(Out_Grant'range);
    signal RdPipe  : Data_t(1 to Latency_g);

begin

    -- Only generate code for non-zero sized arbiters to avoid illegal range delcarations
    g_non_zero : if Width_g > 0 generate

        p_comb : process (all) is
            variable OredRequest_v : std_logic_vector(In_Req'range);
        begin
            -- Or request vector
            OredRequest_v := ppcOr(In_Req);

            -- Calculate Grant with Edge Detection
            Grant_I <= OredRequest_v and not ('0' & OredRequest_v(OredRequest_v'high downto 1));
        end process;

        -- Registered Output (every register is reset, so ResetAll_g has no effect)
        g_reg : if Latency_g > 0 generate

            -- Single set of registers
            g_single : if not Tmr_g generate

                p_outreg : process (Clk, Rst) is
                begin
                    if AsyncReset_g and Rst = '1' then
                        RdPipe <= (others => (others => '0'));
                    elsif rising_edge(Clk) then
                        if not AsyncReset_g and Rst = '1' then
                            RdPipe <= (others => (others => '0'));
                        else
                            RdPipe(1)              <= Grant_I;
                            RdPipe(2 to Latency_g) <= RdPipe(1 to Latency_g-1);
                        end if;
                    end if;
                end process;

            end generate;

            -- Local TMR: three copies of the registers, each loading the shifted voted value
            g_tmr : if Tmr_g generate

                type RdPipeCopies_t is array (0 to 2) of Data_t(1 to Latency_g);

                function majority (a, b, c : Data_t) return Data_t is
                    variable Result_v : Data_t(a'range);
                begin

                    for i in a'range loop
                        Result_v(i) := majority(a(i), b(i), c(i));
                    end loop;

                    return Result_v;
                end function;

                signal RdPipeCopies : RdPipeCopies_t;

                -- Synthesis attributes - keep the copies apart, no automatic TMR of the copies
                attribute syn_preserve of RdPipeCopies     : signal is SynPreserve_SuppressChanges_c;
                attribute dont_touch of RdPipeCopies       : signal is DontTouch_SuppressChanges_c;
                attribute preserve of RdPipeCopies         : signal is Preserve_SuppressChanges_c;
                attribute dont_merge of RdPipeCopies       : signal is DontMerge_SuppressChanges_c;
                attribute syn_radhardlevel of RdPipeCopies : signal is SynRadhardlevel_None_c;

            begin

                g_copy : for i in 0 to 2 generate
                    -- Reset of the copy (own net, so that a testbench can upset a single copy)
                    signal CopyRst : std_logic;
                begin

                    CopyRst <= Rst;

                    p_outreg : process (Clk, CopyRst) is
                    begin
                        if AsyncReset_g and CopyRst = '1' then
                            RdPipeCopies(i) <= (others => (others => '0'));
                        elsif rising_edge(Clk) then
                            if not AsyncReset_g and CopyRst = '1' then
                                RdPipeCopies(i) <= (others => (others => '0'));
                            else
                                RdPipeCopies(i)(1)              <= Grant_I;
                                RdPipeCopies(i)(2 to Latency_g) <= RdPipe(1 to Latency_g-1);
                            end if;
                        end if;
                    end process;

                end generate;

                RdPipe <= majority(RdPipeCopies(0), RdPipeCopies(1), RdPipeCopies(2));

            end generate;

            Out_Grant <= RdPipe(Latency_g);
        end generate;

        -- Combinatorial Output
        g_nreg : if Latency_g = 0 generate
            Out_Grant <= Grant_I;
        end generate;

    end generate;

end architecture;
