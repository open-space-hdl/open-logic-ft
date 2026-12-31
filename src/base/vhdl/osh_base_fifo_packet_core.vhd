---------------------------------------------------------------------------------------------------
-- Copyright (c) 2024-2026 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
--- This is a synchronous packet FIFO. In contrast to a normal FIFO, it allows
--- dropping and repeating packets as well as detecting how many packets
--- there are in the FIFO.
--- The FIFO works in store-and-forward mode.
--- The FIFO assumes that all packets fit into the FIFO. Cut-through operation
--- as required to handle packets bigger than the FIFO is not iplemented.
--
-- Documentation: doc/base/osh_base_fifo_packet.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_fifo_packet of Open Logic.
-- Wrappers:
--   osh_base_fifo_packet             plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_fifo_packet_dtmr        ports with suffix _0/_1/_2, distributed TMR
--
-- Memories: one RAM per copy of the logic, or a single RAM with voted inputs for RamTmr_g = false.
-- Memories are not protected by local TMR.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_fifo_packet_core is
    generic (
        Width_g            : positive;
        Depth_g            : positive;
        MaxPacketSize_g    : integer                           := -1;
        FeatureSet_g       : string                            := "FULL";
        Optimization_g     : string                            := "SPEED";
        RamStyle_g         : string                            := "auto";
        RamBehavior_g      : string                            := "RBW";
        SmallRamStyle_g    : string                            := "auto";
        SmallRamBehavior_g : string                            := "same";
        MaxPackets_g       : positive range 2 to positive'high := 17;
        Tmr_g              : tmr_mode_t                        := TmrNone_c;
        RamTmr_g           : boolean                           := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Control Ports
        Clk          : in    std_logic;
        Rst          : in    tmr_sl_t(Tmr_g'range);
        -- Input Data
        In_Valid     : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Ready     : out   tmr_sl_t(Tmr_g'range);
        In_Data      : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        In_Last      : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Drop      : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        In_IsDropped : out   tmr_sl_t(Tmr_g'range);
        -- Output Data
        Out_Valid    : out   tmr_sl_t(Tmr_g'range);
        Out_Ready    : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        Out_Data     : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_Size     : out   tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g + 1) - 1 downto 0);
        Out_Last     : out   tmr_sl_t(Tmr_g'range);
        Out_Next     : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        Out_Repeat   : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        -- Status
        PacketLevel  : out   tmr_slv_t(Tmr_g'range)(log2ceil(MaxPackets_g + 1) - 1 downto 0);
        FreeWords    : out   tmr_slv_t(Tmr_g'range)(log2ceil(Depth_g + 1) - 1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_fifo_packet_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- Constants
    constant EntityName_c       : string  := "osh_base_fifo_packet";
    constant SmallRamStyle_c    : string  := choose(compareNoCase(SmallRamStyle_g, "same"), RamStyle_g, SmallRamStyle_g);
    constant SmallRamBehavior_c : string  := choose(compareNoCase(SmallRamBehavior_g, "same"), RamBehavior_g, SmallRamBehavior_g);
    constant MaxPktSize_c       : natural := choose(MaxPacketSize_g = -1, Depth_g, work.osh_base_pkg_math.min(MaxPacketSize_g, Depth_g));
    -- Throughput optimization is not possible for FULL feature set
    constant ThroughputOpt_c    : boolean := compareNoCase(Optimization_g, "THROUGHPUT") and not compareNoCase(FeatureSet_g, "full");

    -- Range definitions
    subtype Addr_c is integer range log2ceil(Depth_g) downto 0; -- one additional bit to differentiate between full/empty
    subtype AddrApp_c is integer range log2ceil(Depth_g) - 1 downto 0; -- one additional bit to differentiate between full/empty

    -- Types
    type RdFsm_t is (Fetch_s, Data_s, Last_s);

    type TwoProcess_r is record
        -- Write Side
        WrAddr         : unsigned(Addr_c); -- Shifted by Depth_g to Read pointer
        WrPacketStart  : unsigned(Addr_c); -- Shifted by Depth_g to Read pointer
        WrSize         : unsigned(Addr_c);
        WrPacketActive : std_logic;
        DropLatch      : std_logic;
        Full           : std_logic;
        -- Read Side
        RdAddr         : unsigned(Addr_c);
        RdPacketStart  : unsigned(Addr_c);
        RdPacketEnd    : unsigned(Addr_c);
        RdValid        : std_logic;
        RdFsm          : RdFsm_t;
        RdRepeat       : std_logic;
        RdSize         : unsigned(log2ceil(Depth_g + 1) - 1 downto 0);
        NextLatch      : std_logic;
        -- Status
        PacketLevel    : unsigned(log2ceil(MaxPackets_g + 1)-1 downto 0);
    end record;

    -- Write address have the MSB (unused for RAM addressing) inverted. This leads to ReadAddr = WriteAddr indicating
    -- .. the full condition (and not the empty condition).

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : RdFsm_t) return RdFsm_t is
    begin
        return RdFsm_t'val(tmrVote(RdFsm_t'pos(a), RdFsm_t'pos(b), RdFsm_t'pos(c)));
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            WrAddr         => tmrVote(Regs(0).WrAddr, Regs(1).WrAddr, Regs(2).WrAddr),
            WrPacketStart  => tmrVote(Regs(0).WrPacketStart, Regs(1).WrPacketStart, Regs(2).WrPacketStart),
            WrSize         => tmrVote(Regs(0).WrSize, Regs(1).WrSize, Regs(2).WrSize),
            WrPacketActive => tmrVote(Regs(0).WrPacketActive, Regs(1).WrPacketActive, Regs(2).WrPacketActive),
            DropLatch      => tmrVote(Regs(0).DropLatch, Regs(1).DropLatch, Regs(2).DropLatch),
            Full           => tmrVote(Regs(0).Full, Regs(1).Full, Regs(2).Full),
            RdAddr         => tmrVote(Regs(0).RdAddr, Regs(1).RdAddr, Regs(2).RdAddr),
            RdPacketStart  => tmrVote(Regs(0).RdPacketStart, Regs(1).RdPacketStart, Regs(2).RdPacketStart),
            RdPacketEnd    => tmrVote(Regs(0).RdPacketEnd, Regs(1).RdPacketEnd, Regs(2).RdPacketEnd),
            RdValid        => tmrVote(Regs(0).RdValid, Regs(1).RdValid, Regs(2).RdValid),
            RdFsm          => tmrVote(Regs(0).RdFsm, Regs(1).RdFsm, Regs(2).RdFsm),
            RdRepeat       => tmrVote(Regs(0).RdRepeat, Regs(1).RdRepeat, Regs(2).RdRepeat),
            RdSize         => tmrVote(Regs(0).RdSize, Regs(1).RdSize, Regs(2).RdSize),
            NextLatch      => tmrVote(Regs(0).NextLatch, Regs(1).NextLatch, Regs(2).NextLatch),
            PacketLevel    => tmrVote(Regs(0).PacketLevel, Regs(1).PacketLevel, Regs(2).PacketLevel)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- Instantiation signals
    signal RamRdAddr        : tmr_slv_t(Tmr_g'range)(Addr_c);
    signal FifoInReady      : tmr_sl_t(Tmr_g'range);
    signal RdPacketEnd      : tmr_slv_t(Tmr_g'range)(Addr_c);
    signal RdPacketEndValid : tmr_sl_t(Tmr_g'range);
    signal RamWrEna         : tmr_sl_t(Tmr_g'range);
    signal FifoInValid      : tmr_sl_t(Tmr_g'range);
    signal FifoOutRdy       : tmr_sl_t(Tmr_g'range);
    signal WrAddrStdlv      : tmr_slv_t(Tmr_g'range)(Addr_c);
    signal RamWrAddr        : tmr_slv_t(Tmr_g'range)(AddrApp_c);
    signal RamRdAddrApp     : tmr_slv_t(Tmr_g'range)(AddrApp_c);
    signal OutLastDropOnly  : tmr_sl_t(Tmr_g'range);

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
        report "osh_base_fifo_packet_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -----------------------------------------------------------------------------------------------
    -- Assertions
    -----------------------------------------------------------------------------------------------
    assert log2(Depth_g) = log2ceil(Depth_g)
        report errorMessage(EntityName_c, "only power of two Depth_g is allowed")
        severity error;

    assert compareNoCase(FeatureSet_g, "full") or compareNoCase(FeatureSet_g, "drop_only") or compareNoCase(FeatureSet_g, "drop_skip_only")
        report errorMessage(EntityName_c, "FeatureSet_g must be FULL, DROP_SKIP_ONLY or DROP_ONLY")
        severity error;

    assert compareNoCase(Optimization_g, "throughput") or compareNoCase(Optimization_g, "speed")
        report errorMessage(EntityName_c, "Optimization_g must be THROUGHPUT or SPEED")
        severity error;

    assert MaxPacketSize_g = -1 or (MaxPacketSize_g >= 1 and MaxPacketSize_g <= Depth_g)
        report errorMessage(EntityName_c, "MaxPacketSize_g must be -1 (auto) or in range 1 to Depth_g")
        severity error;

    assert not compareNoCase(Optimization_g, "THROUGHPUT") or not compareNoCase(FeatureSet_g, "full")
        report errorMessage(EntityName_c, "Optimization_g = THROUGHPUT and FeatureSet_g = full are not compatible")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- MaxPackets_g is only relevant for FULL/DROP_SKIP_ONLY feature set with THROUGHPUT optimization

        -------------------------------------------------------------------------------------------
        -- Combinatorial Process
        -------------------------------------------------------------------------------------------
        p_comb : process (all) is
            variable c, v        : TwoProcess_r;
            variable In_Ready_v  : std_logic;
            variable InDrop_v    : std_logic;
            variable OutLast_v   : std_logic;
            variable OutNext_v   : std_logic;
            variable OutRepeat_v : std_logic;
        begin
            -- hold variables stable
            c := r_vote(copy);
            v := c;

            -- *** Write side ***

            -- Default Values
            In_Ready_v        := ((not c.Full) and FifoInReady(copy)) or c.DropLatch;
            InDrop_v          := c.DropLatch;
            RamWrEna(copy)    <= '0';
            FifoInValid(copy) <= '0';

            -- Implement getting free after Full
            if c.WrAddr /= c.RdPacketStart then
                v.Full := '0';
            end if;

            -- Handle packet drop between samples
            if In_Drop(copy) = '1' and (c.WrPacketActive = '1' or In_Valid(copy) = '1') then
                v.DropLatch := '1';
            end if;

            if In_Valid(copy) = '1' and In_Ready_v = '1' then
                -- Packet Active
                v.WrPacketActive := '1';

                -- Handle FIFO becomes Full
                if c.WrAddr = c.RdPacketStart-1 then
                    v.Full := '1';
                end if;

                -- Increment Address
                if c.WrAddr = Depth_g*2 - 1 then
                    v.WrAddr := (others => '0');
                else
                    v.WrAddr := c.WrAddr + 1;
                end if;

                -- Handle packet drop on sample
                if In_Drop(copy) = '1' then
                    InDrop_v    := '1';
                    v.DropLatch := '1';
                end if;

                -- Detect packets larger than allowed
                if c.WrSize = MaxPktSize_c then
                    v.DropLatch := '1';
                else
                    v.WrSize := c.WrSize + 1;
                end if;

                -- Handle end of packet
                if In_Last(copy) = '1' then
                    -- Packet dropped
                    if InDrop_v = '1' then
                        v.WrAddr := c.WrPacketStart;
                    -- Packet stored
                    else
                        v.WrPacketStart   := c.WrAddr + 1;
                        FifoInValid(copy) <= '1';
                    end if;
                    -- Reset signals for all packet ends
                    v.DropLatch      := '0';
                    v.WrSize         := to_unsigned(1, c.WrSize'length);
                    v.WrPacketActive := '0';
                end if;

                -- Write to RAM
                RamWrEna(copy) <= '1';

            end if;

            -- Avoid blocking due to Full detection for oversized packets
            if c.DropLatch = '1' then
                v.WrAddr := c.WrPacketStart;
                v.Full   := '0';
            end if;

            -- Output
            In_IsDropped(copy) <= InDrop_v;
            In_Ready(copy)     <= In_Ready_v;

            -- *** Status ***

            -- *** Read side ***

            -- Default Values
            FifoOutRdy(copy) <= '0';
            OutLast_v        := '0';

            -- Suppress deactivated feature sets
            OutNext_v   := '0';
            OutRepeat_v := '0';
            if compareNoCase(FeatureSet_g, "full") then
                OutRepeat_v := Out_Repeat(copy);
            end if;
            if not compareNoCase(FeatureSet_g, "drop_only") then
                OutNext_v := Out_Next(copy);
            end if;

            -- FSM
            case c.RdFsm is
                when Fetch_s =>
                    -- Set start address after completion of a packet
                    v.RdPacketStart := c.RdAddr;

                    -- Repeat packet
                    if c.RdRepeat = '1' then
                        if c.RdPacketEnd = c.RdPacketStart then
                            v.RdFsm := Last_s;
                        else
                            v.RdFsm := Data_s;
                        end if;
                        v.RdRepeat := '0';
                        v.RdAddr   := c.RdPacketStart;
                        v.RdValid  := '1';
                        -- Revert signals for repeated packets
                        v.RdPacketStart := c.RdPacketStart;

                    -- Read next packet info
                    elsif RdPacketEndValid(copy) = '1' then
                        FifoOutRdy(copy) <= '1';
                        v.RdRepeat       := '0';
                        if unsigned(RdPacketEnd(copy)) = c.RdAddr then
                            v.RdFsm := Last_s;
                        else
                            v.RdFsm := Data_s;
                        end if;
                        v.RdPacketEnd := unsigned(RdPacketEnd(copy));
                        v.RdValid     := '1';
                        -- Packet size is not supported in drop_only mode
                        if not compareNoCase(FeatureSet_g, "drop_only") then
                            v.RdSize := unsigned(RdPacketEnd(copy)) - c.RdAddr + 1;
                        end if;

                    end if;

                when Data_s =>
                    -- Transaction
                    if Out_Ready(copy) = '1' then
                        if v.RdAddr = Depth_g*2 - 1 then
                            v.RdAddr := (others => '0');
                        else
                            v.RdAddr := v.RdAddr + 1;
                        end if;

                        -- Handle normal end of packet
                        if c.RdAddr = c.RdPacketEnd - 1 then
                            v.RdFsm := Last_s;
                        end if;

                        -- Handle abortion of packet
                        if OutNext_v = '1' or c.NextLatch = '1' then
                            OutLast_v := '1';
                            v.RdValid := '0';
                            v.RdFsm   := Fetch_s;
                            v.RdAddr  := c.RdPacketEnd + 1;
                        end if;

                    end if;

                when Last_s =>
                    -- Assert last in this state (combinatorial)
                    OutLast_v := '1';

                    if Out_Ready(copy) = '1' then
                        -- Increment Address
                        if v.RdAddr = Depth_g*2 - 1 then
                            v.RdAddr := (others => '0');
                        else
                            v.RdAddr := v.RdAddr + 1;
                        end if;

                        -- Abort is not handled separately because it does not have any effect on the last word of a packet

                        -- To to idle cycle for fetch after packet completed
                        v.RdValid := '0';
                        v.RdFsm   := Fetch_s;

                        -- Fast-path for back-to-back packets: If the next packet is already valid, skip the idle cycle and directly go to data state
                        -- This is used for Optimization_g=THROUGHPUT to achieve maximum throughput for back-to-back packets at the cost of
                        -- slightly lower clock frequency. It is NOT supported for the FULL feature set because repeating packets is not possible in this case.
                        if RdPacketEndValid(copy) = '1' and ThroughputOpt_c then
                            v.RdPacketStart  := c.RdAddr;
                            FifoOutRdy(copy) <= '1';
                            v.RdRepeat       := '0';
                            if unsigned(RdPacketEnd(copy))-1 = c.RdAddr then
                                v.RdFsm := Last_s;
                            else
                                v.RdFsm := Data_s;
                            end if;
                            v.RdPacketEnd := unsigned(RdPacketEnd(copy));
                            v.RdValid     := '1';
                            -- Packet size is not supported in drop_only mode
                            if not compareNoCase(FeatureSet_g, "drop_only") then
                                v.RdSize := unsigned(RdPacketEnd(copy)) - c.RdAddr;
                            end if;
                        end if;
                    end if;

                -- coverage off
                when others => v.RdFsm := Fetch_s; -- unreachable code, safe recovery
                -- coverage on

            end case;

            -- In throughput optimization mode, free up space in the FIFO whenever read (allowed because packets
            -- are never repeated in this mode).
            if ThroughputOpt_c then
                v.RdPacketStart := c.RdAddr;
            end if;

            -- Output handling
            RamRdAddr(copy) <= std_logic_vector(v.RdAddr);
            Out_Valid(copy) <= c.RdValid;
            if compareNoCase(FeatureSet_g, "drop_only") then
                OutLast_v      := OutLastDropOnly(copy); -- Override default assignment further up in the process
                Out_Size(copy) <= (others => 'X');
            else
                Out_Size(copy) <= std_logic_vector(c.RdSize);
            end if;
            Out_Last(copy) <= OutLast_v;

            -- Latch Next between samples
            if c.RdValid = '1' and Out_Ready(copy) = '1' and OutLast_v = '1' then
                v.NextLatch := '0';
            elsif c.RdValid = '1' and OutNext_v = '1' then
                v.NextLatch := '1';
            end if;

            -- Handle Packet Level
            if In_Valid(copy) = '1' and In_Ready_v = '1' and In_Last(copy) = '1' and InDrop_v = '0' then
                v.PacketLevel := c.PacketLevel + 1;
            end if;
            if c.RdValid = '1' and Out_Ready(copy) = '1' and OutLast_v = '1' and c.RdRepeat = '0' and OutRepeat_v = '0' then
                v.PacketLevel := v.PacketLevel - 1;
            end if;
            PacketLevel(copy) <= std_logic_vector(c.PacketLevel);

            -- Handle Free Space
            FreeWords(copy) <= std_logic_vector(c.RdPacketStart(log2ceil(Depth_g + 1) - 1 downto 0) - c.WrAddr(log2ceil(Depth_g + 1) - 1 downto 0));

            -- Latch Repeat between samples
            -- Clearing is done in FSM
            if OutRepeat_v = '1' and c.RdValid = '1' then
                v.RdRepeat := '1';
            end if;

            -- Assign signal
            r_next(copy) <= v;

        end process;

        -------------------------------------------------------------------------------------------
        -- Component Instantiations
        -------------------------------------------------------------------------------------------

        -- Fix the "shift by depth" between Write/Read address pointers for full/empty detection
        WrAddrStdlv(copy)(AddrApp_c)              <= std_logic_vector(r_vote(copy).WrAddr(AddrApp_c));
        WrAddrStdlv(copy)(WrAddrStdlv(copy)'high) <= not r_vote(copy).WrAddr(r_vote(copy).WrAddr'high);
        RamWrAddr(copy)                           <= WrAddrStdlv(copy)(AddrApp_c);
        RamRdAddrApp(copy)                        <= RamRdAddr(copy)(AddrApp_c);

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Sequential Process
    -----------------------------------------------------------------------------------------------
    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk) is
        begin
            if rising_edge(Clk) then
                r(i) <= r_next(Src_c);
                if Rst(Src_c) = '1' then
                    r(i).WrAddr         <= to_unsigned(Depth_g, r(i).WrAddr'length);
                    r(i).WrPacketStart  <= to_unsigned(Depth_g, r(i).WrPacketStart'length);
                    r(i).WrSize         <= to_unsigned(1, r(i).WrSize'length);
                    r(i).WrPacketActive <= '0';
                    r(i).DropLatch      <= '0';
                    r(i).Full           <= '0';
                    r(i).RdAddr         <= (others => '0');
                    r(i).RdPacketStart  <= (others => '0');
                    r(i).RdFsm          <= Fetch_s;
                    r(i).RdRepeat       <= '0';
                    r(i).RdValid        <= '0';
                    r(i).NextLatch      <= '0';
                    r(i).PacketLevel    <= (others => '0');
                end if;
            end if;
        end process;

    end generate;

    -- Main RAM
    b_ram : block is
        -- RAM stores last for drop_only feature set
        constant RamWidth_c : natural := choose(not compareNoCase(FeatureSet_g, "drop_only"), Width_g, Width_g+1);

        signal RamInData  : tmr_slv_t(Tmr_g'range)(RamWidth_c-1 downto 0);
        signal RamOutData : tmr_slv_t(Tmr_g'range)(RamWidth_c-1 downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            p_map : process (all) is
            begin
                if not compareNoCase(FeatureSet_g, "drop_only") then
                    -- Input
                    RamInData(copy) <= In_Data(copy);
                    -- Output
                    Out_Data(copy) <= RamOutData(copy);
                else
                    -- Input
                    RamInData(copy)(RamInData(copy)'high) <= In_Last(copy);
                    RamInData(copy)(Width_g - 1 downto 0) <= In_Data(copy);
                    -- Output
                    OutLastDropOnly(copy) <= RamOutData(copy)(RamOutData(copy)'high); -- assigned in main comb process
                    Out_Data(copy)        <= RamOutData(copy)(Width_g - 1 downto 0);
                end if;
            end process;

        end generate;

        i_ram : entity work.osh_base_ram_sdp_core
            generic map (
                Depth_g       => Depth_g,
                Width_g       => RamWidth_c,
                RamStyle_g    => RamStyle_g,
                RamBehavior_g => RamBehavior_g,
                Tmr_g         => Tmr_g,
                RamTmr_g      => RamTmr_g
            )
            port map (
                Clk     => Clk,
                Wr_Addr => RamWrAddr,    -- Additional bit for full/empty differentiation is stripped
                Wr_Ena  => RamWrEna,
                Wr_Data => RamInData,
                Rd_Addr => RamRdAddrApp, -- Additional bit for full/empty differentiation is stripped
                Rd_Data => RamOutData
            );

    end block;

    -- FIFO transfer packet ends for full feature set
    g_small_fifo : if not compareNoCase(FeatureSet_g, "drop_only") generate

        i_pktend_fifo : entity work.osh_base_fifo_sync_core
            generic map (
                Width_g         => log2ceil(Depth_g)+1,
                -- Throughput optimization requires at least 2 packets to work
                Depth_g         => choose(ThroughputOpt_c and MaxPackets_g = 2, MaxPackets_g, MaxPackets_g-1),
                RamStyle_g      => SmallRamStyle_c,
                RamBehavior_g   => SmallRamBehavior_c,
                ReadyRstState_g => '0',
                Tmr_g           => Tmr_g,
                RamTmr_g        => RamTmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Data   => WrAddrStdlv,
                In_Valid  => FifoInValid,
                In_Ready  => FifoInReady,
                Out_Data  => RdPacketEnd,
                Out_Valid => RdPacketEndValid,
                Out_Ready => FifoOutRdy
            );

    end generate;

    -- For drop_only feature set only the last end address must be latched
    g_no_small_fifo : if compareNoCase(FeatureSet_g, "drop_only") generate
        type Latch_r is record
            PacketEnd : std_logic_vector(Addr_c);
            Valid     : std_logic;
        end record;

        type Latch_t is array (natural range <>) of Latch_r;

        function vote (
            Regs   : Latch_t;
            Bypass : std_logic) return Latch_r is
        begin
            if Regs'length = 1 or Bypass = '1' then
                return Regs(0);
            end if;
            return (
                PacketEnd => tmrVote(Regs(0).PacketEnd, Regs(1).PacketEnd, Regs(2).PacketEnd),
                Valid     => tmrVote(Regs(0).Valid, Regs(1).Valid, Regs(2).Valid)
            );
        end function;

        -- Registers, and per copy of the logic: voted registers and next values
        signal rp      : Latch_t(0 to RegCopies_c - 1);
        signal rp_vote : Latch_t(Tmr_g'range);
        signal rp_next : Latch_t(Tmr_g'range);

        -- Synthesis attributes - keep the copies apart (no effect without TMR)
        attribute dont_touch of rp, rp_vote, rp_next : signal is Keep_c;
        attribute preserve of rp : signal is Keep_c;
        attribute dont_merge of rp : signal is Keep_c;
        attribute syn_preserve of rp : signal is KeepInt_c;
        attribute syn_keep of rp_vote, rp_next : signal is KeepInt_c;
    begin

        g_copy : for copy in Tmr_g'range generate

            rp_vote(copy) <= vote(rp, Bypass(copy));

            FifoInReady(copy)      <= '1';
            RdPacketEnd(copy)      <= rp_vote(copy).PacketEnd;
            RdPacketEndValid(copy) <= rp_vote(copy).Valid;

            p_latch : process (all) is
                variable c, v : Latch_r;
            begin
                c := rp_vote(copy);
                v := c;

                if FifoOutRdy(copy) = '1' then
                    v.Valid := '0';
                end if;
                if FifoInValid(copy) = '1' then
                    v.Valid     := '1';
                    v.PacketEnd := WrAddrStdlv(copy);
                end if;

                rp_next(copy) <= v;
            end process;

        end generate;

        g_reg : for i in rp'range generate
            -- Copy of the logic that feeds this copy of the registers
            constant Src_c : natural := i mod Tmr_g'length;
        begin

            p_seq : process (Clk) is
            begin
                if rising_edge(Clk) then
                    rp(i) <= rp_next(Src_c);
                    if Rst(Src_c) = '1' then
                        rp(i).Valid <= '0';
                    end if;
                end if;
            end process;

        end generate;

    end generate;

end architecture;
