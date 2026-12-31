---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- Private opportunistic memory-scrubber core for the ECC-protected RAM wrappers
-- (osh_ft_ram_sp_scrub, osh_ft_ram_sdp_scrub). It owns the scrub FSM and the user/scrubber
-- arbitration; the user always wins, so user accesses are never stalled. Scrub reads fill idle
-- read-port cycles, writebacks wait for a free write slot, and only a user write to the address
-- currently being scrubbed aborts the operation in flight. Not intended for end-user
-- instantiation.
--
-- Documentation: doc/ft/osh_ft_private_scrubber.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_private_scrubber of Open Logic.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_attribute.all;
    use work.osh_base_pkg_tmr.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_ft_private_scrubber_core is
    generic (
        Depth_g            : positive range 2 to positive'high;
        Width_g            : positive;
        TotalReadLatency_g : positive;
        SinglePortRam_g    : boolean    := false;
        ScrubClkHz_g       : real;
        ScrubPeriod_g      : real       := 0.0;
        AsyncReset_g       : boolean    := false;
        ResetAll_g         : boolean    := false;
        Tmr_g              : tmr_mode_t := TmrNone_c
    -- Single-port address collapse: drive Ram_Addr for osh_ft_ram_sp_scrub; false for dual-port.
    -- Optional internal pacer: one scrub pass every ScrubPeriod_g seconds. Free-running when
    -- ScrubPeriod_g = 0.0 (the default). ScrubClkHz_g must be the actual Clk frequency.
    -- Reset style (see the wrappers)
    );
    port (
        -- Clock and Reset
        Clk            : in    std_logic;
        Rst            : in    tmr_sl_t(Tmr_g'range);
        -- Scrubber Enable ('0' suspends scrubbing and the pacer watchdog; the address is preserved)
        Scrub_Enable   : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        -- User Write Channel
        User_Wr_Addr   : in    tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
        User_Wr_Ena    : in    tmr_sl_t(Tmr_g'range);
        User_Wr_Data   : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        -- User Read Channel
        User_Rd_Addr   : in    tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
        User_Rd_Ena    : in    tmr_sl_t(Tmr_g'range);
        -- RAM Write Channel (muxed user/scrubber requests)
        Ram_Wr_Addr    : out   tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
        Ram_Wr_Ena     : out   tmr_sl_t(Tmr_g'range);
        Ram_Wr_Data    : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        -- RAM Read Channel (muxed user/scrubber requests)
        Ram_Rd_Addr    : out   tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
        Ram_Rd_Ena     : out   tmr_sl_t(Tmr_g'range);
        -- Collapsed single-port RAM address (driven only when SinglePortRam_g = true, else tied '0').
        Ram_Addr       : out   tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g) - 1 downto 0);
        -- Decoded RAM Read (response, for the scrub FSM and writeback payload)
        Ram_Rd_Data    : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Ram_Rd_EccSec  : in    tmr_sl_t(Tmr_g'range);
        Ram_Rd_EccDed  : in    tmr_sl_t(Tmr_g'range);
        -- RAM read-valid (pulses for every read, user or scrubber)
        Ram_Rd_Valid   : in    tmr_sl_t(Tmr_g'range);
        -- User-facing read valid: Ram_Rd_Valid with scrubber-owned read cycles masked out
        User_Rd_Valid  : out   tmr_sl_t(Tmr_g'range);
        -- Scrub Status
        Scrub_EccSec   : out   tmr_sl_t(Tmr_g'range);
        Scrub_EccDed   : out   tmr_sl_t(Tmr_g'range);
        Scrub_PassDone : out   tmr_sl_t(Tmr_g'range);
        Scrub_Overrun  : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_ft_private_scrubber_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    constant AddrWidth_c : positive := log2ceil(Depth_g);

    type ScrubFsm_t is (Idle_s, ReadWait_s, Decide_s);

    type TwoProcess_r is record
        Fsm         : ScrubFsm_t;
        ScrubAddr   : unsigned(AddrWidth_c - 1 downto 0);
        WaitCnt     : natural range 0 to TotalReadLatency_g;
        ValidPipe   : std_logic_vector(TotalReadLatency_g - 1 downto 0);
        PassDone    : std_logic;
        -- Pacer state: ScrubActive arms one pass per period strobe (constant '1' when
        -- free-running), Overrun pulses when a period strobe finds the pass still unfinished.
        ScrubActive : std_logic;
        Overrun     : std_logic;
        -- Decoder response registered on the scrub read-return cycle; breaks the
        -- read -> decode -> re-encode -> write combinational loop and holds the writeback payload
        -- stable while Decide_s waits for a free write slot (user read responses keep flowing
        -- through the shared decode path meanwhile).
        EccSecReg   : std_logic;
        EccDedReg   : std_logic;
        WbData      : std_logic_vector(Width_g - 1 downto 0);
    end record;

    -- Reset value of every register
    constant TwoProcessRst_c : TwoProcess_r := (
        Fsm         => Idle_s,
        ScrubAddr   => (others => '0'),
        WaitCnt     => 0,
        ValidPipe   => (others => '0'),
        PassDone    => '0',
        ScrubActive => '0',
        Overrun     => '0',
        EccSecReg   => '0',
        EccDedReg   => '0',
        WbData      => (others => '0')
    );

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : ScrubFsm_t) return ScrubFsm_t is
    begin
        return ScrubFsm_t'val(tmrVote(ScrubFsm_t'pos(a), ScrubFsm_t'pos(b), ScrubFsm_t'pos(c)));
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            Fsm         => tmrVote(Regs(0).Fsm, Regs(1).Fsm, Regs(2).Fsm),
            ScrubAddr   => tmrVote(Regs(0).ScrubAddr, Regs(1).ScrubAddr, Regs(2).ScrubAddr),
            WaitCnt     => tmrVote(Regs(0).WaitCnt, Regs(1).WaitCnt, Regs(2).WaitCnt),
            ValidPipe   => tmrVote(Regs(0).ValidPipe, Regs(1).ValidPipe, Regs(2).ValidPipe),
            PassDone    => tmrVote(Regs(0).PassDone, Regs(1).PassDone, Regs(2).PassDone),
            ScrubActive => tmrVote(Regs(0).ScrubActive, Regs(1).ScrubActive, Regs(2).ScrubActive),
            Overrun     => tmrVote(Regs(0).Overrun, Regs(1).Overrun, Regs(2).Overrun),
            EccSecReg   => tmrVote(Regs(0).EccSecReg, Regs(1).EccSecReg, Regs(2).EccSecReg),
            EccDedReg   => tmrVote(Regs(0).EccDedReg, Regs(1).EccDedReg, Regs(2).EccDedReg),
            WbData      => tmrVote(Regs(0).WbData, Regs(1).WbData, Regs(2).WbData)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Scrubber-internal requests (FSM -> muxes). Scrub_RdReq/Scrub_WrReq are mutually exclusive,
    -- so a single Scrub_Addr feeds both muxes.
    signal Scrub_RdReq : tmr_sl_t(Tmr_g'range);
    signal Scrub_WrReq : tmr_sl_t(Tmr_g'range);
    signal Scrub_Addr  : tmr_slv_t(Tmr_g'range)(AddrWidth_c - 1 downto 0);

    -- Optional pacer (ScrubPeriod_g > 0.0): one "start a pass" strobe every ScrubPeriod_g seconds.
    constant Paced_c    : boolean  := ScrubPeriod_g > 0.0;
    constant BaseHz_c   : real     := 1000.0;
    constant DivRatio_c : positive := integer(round(max(1.0, ScrubPeriod_g * BaseHz_c)));

    signal PeriodPulse : tmr_sl_t(Tmr_g'range);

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
        report "osh_ft_private_scrubber_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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

        -- Request muxes: the user request wins, otherwise the scrubber fills the idle cycle. The
        -- writeback payload is the registered decoded read data (WbData).
        Ram_Wr_Addr(copy) <= User_Wr_Addr(copy) when User_Wr_Ena(copy) = '1' else Scrub_Addr(copy);
        Ram_Wr_Ena(copy)  <= User_Wr_Ena(copy)  or  Scrub_WrReq(copy);
        Ram_Wr_Data(copy) <= User_Wr_Data(copy) when User_Wr_Ena(copy) = '1' else r_vote(copy).WbData;
        Ram_Rd_Addr(copy) <= User_Rd_Addr(copy) when User_Rd_Ena(copy) = '1' else Scrub_Addr(copy);
        Ram_Rd_Ena(copy)  <= User_Rd_Ena(copy)  or  Scrub_RdReq(copy);

        -- Single-port address collapse: drive the one physical port from Ram_Addr (write address wins,
        -- else read address, else scrub address). Tied '0' for dual-port wrappers.
        g_sp_addr : if SinglePortRam_g generate
            Ram_Addr(copy) <= User_Wr_Addr(copy) when User_Wr_Ena(copy) = '1' else
                              User_Rd_Addr(copy) when User_Rd_Ena(copy) = '1' else
                              Scrub_Addr(copy);
        end generate;

        g_dp_addr : if not SinglePortRam_g generate
            Ram_Addr(copy) <= (others => '0');
        end generate;

        g_free : if not Paced_c generate
            PeriodPulse(copy) <= '0';
        end generate;

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v             : TwoProcess_r;
            variable IssueRead_v      : std_logic;
            variable IssueWrite_v     : std_logic;
            variable Collision_v      : std_logic;
            variable PortBusy_v       : std_logic;
            variable NeedsWriteback_v : boolean;
            variable WrSlotFree_v     : boolean;
        begin
            -- Hold variables stable
            c := r_vote(copy);
            v := c;

            IssueRead_v  := '0';
            IssueWrite_v := '0';
            v.PassDone   := '0';
            v.Overrun    := '0';

            -- Only a user write to the address currently being scrubbed collides with the scrub
            -- operation (read-during-write hazard on issue, stale-writeback hazard in flight). All
            -- other user traffic merely occupies ports.
            Collision_v := '0';
            if User_Wr_Ena(copy) = '1' and unsigned(User_Wr_Addr(copy)) = c.ScrubAddr then
                Collision_v := '1';
            end if;

            -- On a single-port RAM any user access occupies the one physical port.
            if SinglePortRam_g then
                PortBusy_v := User_Wr_Ena(copy) or User_Rd_Ena(copy);
            else
                PortBusy_v := '0';
            end if;

            -- Pacer: arm one pass per period strobe; disarm when the pass completes. A strobe that
            -- finds the pass still running flags an overrun. Suspension (Scrub_Enable = '0') disarms
            -- the pacer including its overrun watchdog.
            if Paced_c then
                if c.PassDone = '1' then
                    v.ScrubActive := '0';
                end if;
                if Scrub_Enable(copy) = '0' then
                    v.ScrubActive := '0';
                end if;
                if PeriodPulse(copy) = '1' and Scrub_Enable(copy) = '1' then
                    if c.ScrubActive = '1' and c.PassDone = '0' then
                        v.Overrun := '1';
                    end if;
                    v.ScrubActive := '1';
                end if;
            else
                v.ScrubActive := '1';
            end if;

            -- Capture the decoder response on the scrub read-return cycle only; Decide_s consumes the
            -- time-aligned copy one cycle later and it stays stable while waiting for a write slot.
            if c.ValidPipe(TotalReadLatency_g - 1) = '1' then
                v.EccSecReg := Ram_Rd_EccSec(copy);
                v.EccDedReg := Ram_Rd_EccDed(copy);
                v.WbData    := Ram_Rd_Data(copy);
            end if;

            NeedsWriteback_v := (c.EccSecReg = '1') and (c.EccDedReg = '0');
            WrSlotFree_v     := (User_Wr_Ena(copy) = '0') and (PortBusy_v = '0');

            case c.Fsm is

                when Idle_s =>
                    -- Fill any idle read-port cycle, unless the pass is not armed or the user writes
                    -- the scrub address in this very cycle. The check is on v.ScrubActive (computed
                    -- above) so a completed pass disarms in the same beat and no extra operation
                    -- leaks out at the pass boundary.
                    if Scrub_Enable(copy) = '1' and v.ScrubActive = '1' and User_Rd_Ena(copy) = '0' and
                       PortBusy_v = '0' and Collision_v = '0' then
                        IssueRead_v := '1';
                        -- Start the read-latency count; Decide_s (one cycle after WaitCnt = L) consumes
                        -- the registered decoder outputs.
                        v.WaitCnt := 1;
                        v.Fsm     := ReadWait_s;
                    end if;

                when ReadWait_s =>
                    -- User reads and user writes to other addresses do not disturb the read in flight.
                    if Collision_v = '1' or Scrub_Enable(copy) = '0' then
                        v.Fsm := Idle_s;
                    elsif c.WaitCnt = TotalReadLatency_g then
                        v.Fsm := Decide_s;
                    else
                        v.WaitCnt := c.WaitCnt + 1;
                    end if;

                when Decide_s =>
                    if Collision_v = '1' or Scrub_Enable(copy) = '0' then
                        -- Abort without advancing: the same address is retried.
                        v.Fsm := Idle_s;
                    elsif (not NeedsWriteback_v) or WrSlotFree_v then
                        -- Write back SEC only (DED data is unreliable), using the registered flags.
                        -- Clean and DED words advance immediately; a pending SEC writeback executes
                        -- in the first free write slot (the state waits here for one).
                        if NeedsWriteback_v then
                            IssueWrite_v := '1';
                        end if;
                        if c.ScrubAddr = Depth_g - 1 then
                            v.ScrubAddr := (others => '0');
                            v.PassDone  := '1';
                        else
                            v.ScrubAddr := c.ScrubAddr + 1;
                        end if;
                        v.Fsm := Idle_s;
                    end if;

                -- coverage off
                when others => v.Fsm := Idle_s; -- unreachable code, safe recovery
                -- coverage on

            end case;

            -- Shift IssueRead_v through L stages, decoupled from FSM state so the scrub read-return
            -- pulse still lands on the codec-return cycle even when the FSM aborted mid-flight.
            v.ValidPipe(0) := IssueRead_v;

            for i in 1 to TotalReadLatency_g - 1 loop
                v.ValidPipe(i) := c.ValidPipe(i - 1);
            end loop;

            Scrub_RdReq(copy) <= IssueRead_v;
            Scrub_WrReq(copy) <= IssueWrite_v;
            Scrub_Addr(copy)  <= std_logic_vector(c.ScrubAddr);
            -- Mask the scrubber's own read cycles out of the user-facing read valid.
            User_Rd_Valid(copy) <= Ram_Rd_Valid(copy) and not c.ValidPipe(TotalReadLatency_g - 1);
            -- Status: gate the codec flags with the scrub read-return pulse to get clean countable pulses.
            Scrub_EccSec(copy)   <= Ram_Rd_EccSec(copy) and c.ValidPipe(TotalReadLatency_g - 1);
            Scrub_EccDed(copy)   <= Ram_Rd_EccDed(copy) and c.ValidPipe(TotalReadLatency_g - 1);
            Scrub_PassDone(copy) <= c.PassDone;
            Scrub_Overrun(copy)  <= c.Overrun;

            r_next(copy) <= v;

        end process;

        -- *** Overrun warning (simulation only) ***
        -- synthesis translate_off
        p_overrun : process (Clk) is
        begin
            if rising_edge(Clk) then
                assert r_next(copy).Overrun = '0'
                    report "osh_ft_private_scrubber: scrub pass did not complete within ScrubPeriod_g (overrun)"
                    severity warning;
            end if;
        end process;

        -- synthesis translate_on

    end generate;

    -- *** Optional pacer period strobe ***
    -- Config sanity (static, checked at elaboration). The period resolution is 1 ms.
    assert (not Paced_c) or (ScrubClkHz_g >= BaseHz_c)
        report "osh_ft_private_scrubber: ScrubClkHz_g must be >= 1000.0 when the pacer is enabled (ScrubPeriod_g > 0.0)"
        severity failure;

    assert (not Paced_c) or (ScrubPeriod_g >= 0.001)
        report "osh_ft_private_scrubber: ScrubPeriod_g must be >= 0.001 s when the pacer is enabled (1 ms resolution)"
        severity failure;

    -- The period strobe is derived in two stages: osh_base_strobe_gen divides Clk down to a 1 kHz
    -- base tick and osh_base_strobe_div divides that tick down to one strobe per ScrubPeriod_g.
    -- A single osh_base_strobe_gen stage cannot cover realistic scrub periods: its ratio is
    -- limited to FreqClkHz_g / FreqStrobeHz_g <= 214'748'000, which at 100 MHz caps the period at
    -- about 2.1 s. The cascade supports periods up to 2**31 - 1 ms with 1 ms resolution.
    g_paced : if Paced_c generate
        signal BaseTick : tmr_sl_t(Tmr_g'range);
    begin

        i_strobe : entity work.osh_base_strobe_gen_core
            generic map (
                FreqClkHz_g    => ScrubClkHz_g,
                FreqStrobeHz_g => BaseHz_c,
                AsyncReset_g   => AsyncReset_g,
                ResetAll_g     => ResetAll_g,
                Tmr_g          => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                Out_Valid => BaseTick
            );

        i_div : entity work.osh_base_strobe_div_core
            generic map (
                MaxRatio_g   => DivRatio_c,
                AsyncReset_g => AsyncReset_g,
                ResetAll_g   => ResetAll_g,
                Tmr_g        => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Valid  => BaseTick,
                Out_Valid => PeriodPulse
            );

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
                        r(i).Fsm         <= Idle_s;
                        r(i).ScrubAddr   <= (others => '0');
                        r(i).PassDone    <= '0';
                        r(i).ScrubActive <= '0';
                        r(i).Overrun     <= '0';
                        -- WaitCnt is intentionally not reset (loaded in Idle_s before ReadWait_s reads it).
                        -- ValidPipe is reset so no spurious read-return pulse occurs at startup.
                        r(i).ValidPipe <= (others => '0');
                    end if;
                end if;
            end if;
        end process;

    end generate;

end architecture;
