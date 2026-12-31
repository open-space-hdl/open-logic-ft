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
-- Documentation: doc/ft/osh_ft_ecc_monitor.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_ecc_monitor of Open Logic.
-- Wrappers:
--   osh_ft_ecc_monitor               plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_ft_ecc_monitor_dtmr          ports with suffix _0/_1/_2, distributed TMR

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_ft_ecc_monitor_core is
    generic (
        Channels_g     : positive range 1 to 255;
        CounterWidth_g : positive range 1 to 16 := 16;
        AsyncReset_g   : boolean                := false;
        ResetAll_g     : boolean                := false;
        Tmr_g          : tmr_mode_t             := TmrNone_c
    );
    port (
        -- Control Ports
        Clk        : in    std_logic;
        Rst        : in    tmr_sl_t(Tmr_g'range);
        Clr        : in    tmr_sl_t(Tmr_g'range)                                             := (others => '0');
        -- Event Inputs
        In_EccSec  : in    tmr_slv_t(Tmr_g'range)(Channels_g - 1 downto 0);
        In_EccDed  : in    tmr_slv_t(Tmr_g'range)(Channels_g - 1 downto 0);
        In_Valid   : in    tmr_slv_t(Tmr_g'range)(Channels_g - 1 downto 0)                   := (others => (others => '1'));
        -- Status
        DedSticky  : out   tmr_slv_t(Tmr_g'range)(Channels_g - 1 downto 0);
        Evt_Sec    : out   tmr_sl_t(Tmr_g'range);
        Evt_Ded    : out   tmr_sl_t(Tmr_g'range);
        -- Read Port
        Rd_Channel : in    tmr_slv_t(Tmr_g'range)(max(log2ceil(Channels_g), 1) - 1 downto 0) := (others => (others => '0'));
        Rd_Ena     : in    tmr_sl_t(Tmr_g'range)                                             := (others => '0');
        Rd_Clr     : in    tmr_sl_t(Tmr_g'range)                                             := (others => '0');
        Rd_SecCnt  : out   tmr_slv_t(Tmr_g'range)(CounterWidth_g - 1 downto 0);
        Rd_DedCnt  : out   tmr_slv_t(Tmr_g'range)(CounterWidth_g - 1 downto 0);
        Rd_Valid   : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_ft_ecc_monitor_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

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

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : Counter_a) return Counter_a is
        variable Result_v : Counter_a;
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
            SecCnt    => tmrVote(Regs(0).SecCnt, Regs(1).SecCnt, Regs(2).SecCnt),
            DedCnt    => tmrVote(Regs(0).DedCnt, Regs(1).DedCnt, Regs(2).DedCnt),
            DedSticky => tmrVote(Regs(0).DedSticky, Regs(1).DedSticky, Regs(2).DedSticky),
            EvtSec    => tmrVote(Regs(0).EvtSec, Regs(1).EvtSec, Regs(2).EvtSec),
            EvtDed    => tmrVote(Regs(0).EvtDed, Regs(1).EvtDed, Regs(2).EvtDed),
            RdSecCnt  => tmrVote(Regs(0).RdSecCnt, Regs(1).RdSecCnt, Regs(2).RdSecCnt),
            RdDedCnt  => tmrVote(Regs(0).RdDedCnt, Regs(1).RdDedCnt, Regs(2).RdDedCnt),
            RdValid   => tmrVote(Regs(0).RdValid, Regs(1).RdValid, Regs(2).RdValid)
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
        report "osh_ft_ecc_monitor_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v    : TwoProcess_r;
            variable RdIdx_v : natural;
        begin
            c := r_vote(copy);
            v := c;

            -- Read sampling first: a simultaneous clear or event acts after the sample, so the read
            -- returns the state as of the beginning of the cycle.
            v.RdValid := '0';
            RdIdx_v   := fromUslv(Rd_Channel(copy));
            if Rd_Ena(copy) = '1' then
                v.RdValid := '1';
                if RdIdx_v < Channels_g then
                    v.RdSecCnt := std_logic_vector(c.SecCnt(RdIdx_v));
                    v.RdDedCnt := std_logic_vector(c.DedCnt(RdIdx_v));
                    -- Atomic read-and-clear of the addressed channel
                    if Rd_Clr(copy) = '1' then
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
            if Clr(copy) = '1' then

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
                if In_Valid(copy)(i) = '1' then
                    if In_EccSec(copy)(i) = '1' then
                        if v.SecCnt(i) /= CounterMax_c then
                            v.SecCnt(i) := v.SecCnt(i) + 1;
                        end if;
                        v.EvtSec := '1';
                    end if;
                    if In_EccDed(copy)(i) = '1' then
                        if v.DedCnt(i) /= CounterMax_c then
                            v.DedCnt(i) := v.DedCnt(i) + 1;
                        end if;
                        v.DedSticky(i) := '1';
                        v.EvtDed       := '1';
                    end if;
                end if;
            end loop;

            r_next(copy) <= v;
        end process;

        -- Outputs
        DedSticky(copy) <= r_vote(copy).DedSticky;
        Evt_Sec(copy)   <= r_vote(copy).EvtSec;
        Evt_Ded(copy)   <= r_vote(copy).EvtDed;
        Rd_SecCnt(copy) <= r_vote(copy).RdSecCnt;
        Rd_DedCnt(copy) <= r_vote(copy).RdDedCnt;
        Rd_Valid(copy)  <= r_vote(copy).RdValid;

    end generate;

    -- *** Sequential Process ***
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
                    -- With TMR, every register is reset so that all copies start with the same value
                    if ResetAll_g or RegCopies_c > 1 then
                        r(i) <= TwoProcessRst_c;
                    else
                        r(i).SecCnt    <= (others => (others => '0'));
                        r(i).DedCnt    <= (others => (others => '0'));
                        r(i).DedSticky <= (others => '0');
                        r(i).EvtSec    <= '0';
                        r(i).EvtDed    <= '0';
                        r(i).RdValid   <= '0';
                    end if;
                end if;
            end if;
        end process;

    end generate;

end architecture;
