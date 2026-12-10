---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- EDAC monitor for the fault-tolerant (ft) area: aggregates the SEC/DED indications of up to 255
-- ft instances into per-channel saturating counters with sticky DED flags, event pulses and a
-- RAM-style read port with per-channel read-and-clear.
--
-- Documentation:
-- https://github.com/open-logic/open-logic/blob/main/doc/ft/olo_ft_ecc_monitor.md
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
-- Entity
---------------------------------------------------------------------------------------------------
entity olo_ft_ecc_monitor is
    generic (
        Channels_g     : positive range 1 to 255;
        CounterWidth_g : positive range 1 to 16 := 16;
        AsyncReset_g   : boolean                := false;
        ResetAll_g     : boolean                := false;
        Tmr_g          : boolean                := false
    );
    port (
        -- Control Ports
        Clk        : in    std_logic;
        Rst        : in    std_logic;
        Clr        : in    std_logic                                                   := '0';
        -- Event Inputs
        In_EccSec  : in    std_logic_vector(Channels_g - 1 downto 0);
        In_EccDed  : in    std_logic_vector(Channels_g - 1 downto 0);
        In_Valid   : in    std_logic_vector(Channels_g - 1 downto 0)                   := (others => '1');
        -- Status
        DedSticky  : out   std_logic_vector(Channels_g - 1 downto 0);
        Evt_Sec    : out   std_logic;
        Evt_Ded    : out   std_logic;
        -- Read Port
        Rd_Channel : in    std_logic_vector(max(log2ceil(Channels_g), 1) - 1 downto 0) := (others => '0');
        Rd_Ena     : in    std_logic                                                   := '0';
        Rd_Clr     : in    std_logic                                                   := '0';
        Rd_SecCnt  : out   std_logic_vector(CounterWidth_g - 1 downto 0);
        Rd_DedCnt  : out   std_logic_vector(CounterWidth_g - 1 downto 0);
        Rd_Valid   : out   std_logic
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of olo_ft_ecc_monitor is

    -- All counters saturate at this value
    constant CounterMax_c : unsigned(CounterWidth_g - 1 downto 0) := (others => '1');

    type Counter_a is array (0 to Channels_g - 1) of unsigned(CounterWidth_g - 1 downto 0);

    type TwoProcess_r is record
        SecCnt    : Counter_a;
        DedCnt    : Counter_a;
        DedSticky : std_logic_vector(Channels_g - 1 downto 0);
        EvtSec    : std_logic;
        EvtDed    : std_logic;
        RdSecCnt  : std_logic_vector(CounterWidth_g - 1 downto 0);
        RdDedCnt  : std_logic_vector(CounterWidth_g - 1 downto 0);
        RdValid   : std_logic;
    end record;

    -- Reset value of every register
    constant TwoProcessRst_c : TwoProcess_r := (
        SecCnt    => (others => (others => '0')),
        DedCnt    => (others => (others => '0')),
        DedSticky => (others => '0'),
        EvtSec    => '0',
        EvtDed    => '0',
        RdSecCnt  => (others => '0'),
        RdDedCnt  => (others => '0'),
        RdValid   => '0'
    );

    signal r, r_next : TwoProcess_r;

begin

    -- *** Combinatorial Process ***
    p_comb : process (all) is
        variable v       : TwoProcess_r;
        variable RdIdx_v : natural;
    begin
        v := r;

        -- Read sampling first: a simultaneous clear or event acts after the sample, so the read
        -- returns the state as of the beginning of the cycle.
        v.RdValid := '0';
        RdIdx_v   := fromUslv(Rd_Channel);
        if Rd_Ena = '1' then
            v.RdValid := '1';
            if RdIdx_v < Channels_g then
                v.RdSecCnt := std_logic_vector(r.SecCnt(RdIdx_v));
                v.RdDedCnt := std_logic_vector(r.DedCnt(RdIdx_v));
                -- Atomic read-and-clear of the addressed channel
                if Rd_Clr = '1' then
                    v.SecCnt(RdIdx_v)    := (others => '0');
                    v.DedCnt(RdIdx_v)    := (others => '0');
                    v.DedSticky(RdIdx_v) := '0';
                end if;
            else
                -- Channel index beyond Channels_g-1 (possible for non-power-of-two channel counts)
                v.RdSecCnt := (others => '0');
                v.RdDedCnt := (others => '0');
            end if;
        end if;

        -- Global clear
        if Clr = '1' then

            for i in 0 to Channels_g - 1 loop
                v.SecCnt(i) := (others => '0');
                v.DedCnt(i) := (others => '0');
            end loop;

            v.DedSticky := (others => '0');
        end if;

        -- Count events last: an event arriving in the same cycle as a clear is counted after the
        -- clear, so no event is ever lost.
        v.EvtSec := '0';
        v.EvtDed := '0';

        for i in 0 to Channels_g - 1 loop
            if In_Valid(i) = '1' then
                if In_EccSec(i) = '1' then
                    if v.SecCnt(i) /= CounterMax_c then
                        v.SecCnt(i) := v.SecCnt(i) + 1;
                    end if;
                    v.EvtSec := '1';
                end if;
                if In_EccDed(i) = '1' then
                    if v.DedCnt(i) /= CounterMax_c then
                        v.DedCnt(i) := v.DedCnt(i) + 1;
                    end if;
                    v.DedSticky(i) := '1';
                    v.EvtDed       := '1';
                end if;
            end if;
        end loop;

        r_next <= v;
    end process;

    -- Outputs
    DedSticky <= r.DedSticky;
    Evt_Sec   <= r.EvtSec;
    Evt_Ded   <= r.EvtDed;
    Rd_SecCnt <= r.RdSecCnt;
    Rd_DedCnt <= r.RdDedCnt;
    Rd_Valid  <= r.RdValid;

    -- *** Sequential Process ***
    g_reg : if not Tmr_g generate

        p_seq : process (Clk, Rst) is
        begin
            if AsyncReset_g and Rst = '1' then
                r <= TwoProcessRst_c;
            elsif rising_edge(Clk) then
                r <= r_next;
                if not AsyncReset_g and Rst = '1' then
                    if ResetAll_g then
                        r <= TwoProcessRst_c;
                    else
                        r.SecCnt    <= (others => (others => '0'));
                        r.DedCnt    <= (others => (others => '0'));
                        r.DedSticky <= (others => '0');
                        r.EvtSec    <= '0';
                        r.EvtDed    <= '0';
                        r.RdValid   <= '0';
                    end if;
                end if;
            end if;
        end process;

    end generate;

    -- *** Sequential Process, local TMR ***
    -- Three copies of the registers, each loading the next value computed from the voted value
    g_reg_tmr : if Tmr_g generate

        type TwoProcessTmr_t is array (0 to 2) of TwoProcess_r;

        function majority (a, b, c : Counter_a) return Counter_a is
            variable Result_v : Counter_a;
        begin

            for i in Result_v'range loop
                Result_v(i) := majority(a(i), b(i), c(i));
            end loop;

            return Result_v;
        end function;

        function majority (a, b, c : TwoProcess_r) return TwoProcess_r is
        begin
            return (
                SecCnt    => majority(a.SecCnt, b.SecCnt, c.SecCnt),
                DedCnt    => majority(a.DedCnt, b.DedCnt, c.DedCnt),
                DedSticky => majority(a.DedSticky, b.DedSticky, c.DedSticky),
                EvtSec    => majority(a.EvtSec, b.EvtSec, c.EvtSec),
                EvtDed    => majority(a.EvtDed, b.EvtDed, c.EvtDed),
                RdSecCnt  => majority(a.RdSecCnt, b.RdSecCnt, c.RdSecCnt),
                RdDedCnt  => majority(a.RdDedCnt, b.RdDedCnt, c.RdDedCnt),
                RdValid   => majority(a.RdValid, b.RdValid, c.RdValid)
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
