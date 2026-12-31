---------------------------------------------------------------------------------------------------
-- Copyright (c) 2024-2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
----------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- This components implements a content addressable memory.
--
-- Documentation: doc/base/osh_base_cam.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_cam of Open Logic.
-- Wrappers:
--   osh_base_cam                     plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_cam_dtmr                ports with suffix _0/_1/_2, distributed TMR
--
-- Memories: one RAM per copy of the logic, or a single RAM with voted inputs for RamTmr_g = false.
-- Memories are not protected by local TMR.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;
    use ieee.math_real.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_cam_core is
    generic (
        -- Basic Configuration
        Addresses_g          : positive;
        ContentWidth_g       : positive;
        RamStyle_g           : string     := "auto";
        RamBehavior_g        : string     := "RBW";
        RamBlockDepth_g      : positive   := 512;
        ClearAfterReset_g    : boolean    := true;
        ReadPriority_g       : boolean    := true;
        StrictOrdering_g     : boolean    := false;
        UseAddrOut_g         : boolean    := true;
        RegisterInput_g      : boolean    := true;
        RegisterMatch_g      : boolean    := true;
        FirstBitDecLatency_g : natural    := 1;
        Tmr_g                : tmr_mode_t := TmrNone_c;
        RamTmr_g             : boolean    := true  -- Only used for TmrDistributed_c
    -- Read/Write interleaving
    -- Pipelineing
    );
    port (
        -- Control Signals
        Clk         : in    std_logic;
        Rst         : in    tmr_sl_t(Tmr_g'range);

        -- CAM read request
        Rd_Valid    : in    tmr_sl_t(Tmr_g'range);
        Rd_Ready    : out   tmr_sl_t(Tmr_g'range);
        Rd_Content  : in    tmr_slv_t(Tmr_g'range)(ContentWidth_g-1 downto 0);

        -- Cam write
        Wr_Valid    : in    tmr_sl_t(Tmr_g'range);
        Wr_Ready    : out   tmr_sl_t(Tmr_g'range);
        Wr_Content  : in    tmr_slv_t(Tmr_g'range)(ContentWidth_g-1 downto 0);
        Wr_Addr     : in    tmr_slv_t(Tmr_g'range)(log2ceil(Addresses_g)-1 downto 0);
        Wr_Write    : in    tmr_sl_t(Tmr_g'range);
        Wr_Clear    : in    tmr_sl_t(Tmr_g'range) := (others => '0');
        Wr_ClearAll : in    tmr_sl_t(Tmr_g'range) := (others => '0');

        -- CAM one hot read response
        Match_Valid : out   tmr_sl_t(Tmr_g'range);
        Match_Match : out   tmr_slv_t(Tmr_g'range)(Addresses_g-1 downto 0);

        -- CAM binary read response
        Addr_Valid  : out   tmr_sl_t(Tmr_g'range);
        Addr_Found  : out   tmr_sl_t(Tmr_g'range);
        Addr_Addr   : out   tmr_slv_t(Tmr_g'range)(log2ceil(Addresses_g)-1 downto 0)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_cam_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant EntityName_c     : string   := "osh_base_cam";
    constant BlockAddrBits_c  : positive := log2ceil(RamBlockDepth_g);
    constant BlocksParallel_c : positive := integer(ceil(real(ContentWidth_g) / real(BlockAddrBits_c)));
    constant TotalAddrBits_c  : positive := BlocksParallel_c * BlockAddrBits_c;

    -- *** Two Process Method ***
    type TwoProcess_r is record
        -- Stage 0
        Content_0         : std_logic_vector(ContentWidth_g - 1 downto 0);
        Addr_0            : std_logic_vector(log2ceil(Addresses_g)-1 downto 0);
        Write_0           : std_logic;
        Clear_0           : std_logic;
        ClearAll_0        : std_logic;
        Read_0            : std_logic;
        -- Stage 1
        ContentExtended_1 : std_logic_vector(TotalAddrBits_c - 1 downto 0);
        Addr_1            : std_logic_vector(log2ceil(Addresses_g)-1 downto 0);
        Write_1           : std_logic;
        Clear_1           : std_logic;
        ClearAll_1        : std_logic;
        Read_1            : std_logic;
        -- Stage 2
        Match_2           : std_logic_vector(Addresses_g-1 downto 0);
        Read_2            : std_logic;
        -- Clear after reset
        RstClearDone      : std_logic;
        RstClearCounter   : unsigned(BlockAddrBits_c-1 downto 0);
        RstClearWr        : std_logic;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            Content_0         => tmrVote(Regs(0).Content_0, Regs(1).Content_0, Regs(2).Content_0),
            Addr_0            => tmrVote(Regs(0).Addr_0, Regs(1).Addr_0, Regs(2).Addr_0),
            Write_0           => tmrVote(Regs(0).Write_0, Regs(1).Write_0, Regs(2).Write_0),
            Clear_0           => tmrVote(Regs(0).Clear_0, Regs(1).Clear_0, Regs(2).Clear_0),
            ClearAll_0        => tmrVote(Regs(0).ClearAll_0, Regs(1).ClearAll_0, Regs(2).ClearAll_0),
            Read_0            => tmrVote(Regs(0).Read_0, Regs(1).Read_0, Regs(2).Read_0),
            ContentExtended_1 => tmrVote(Regs(0).ContentExtended_1, Regs(1).ContentExtended_1, Regs(2).ContentExtended_1),
            Addr_1            => tmrVote(Regs(0).Addr_1, Regs(1).Addr_1, Regs(2).Addr_1),
            Write_1           => tmrVote(Regs(0).Write_1, Regs(1).Write_1, Regs(2).Write_1),
            Clear_1           => tmrVote(Regs(0).Clear_1, Regs(1).Clear_1, Regs(2).Clear_1),
            ClearAll_1        => tmrVote(Regs(0).ClearAll_1, Regs(1).ClearAll_1, Regs(2).ClearAll_1),
            Read_1            => tmrVote(Regs(0).Read_1, Regs(1).Read_1, Regs(2).Read_1),
            Match_2           => tmrVote(Regs(0).Match_2, Regs(1).Match_2, Regs(2).Match_2),
            Read_2            => tmrVote(Regs(0).Read_2, Regs(1).Read_2, Regs(2).Read_2),
            RstClearDone      => tmrVote(Regs(0).RstClearDone, Regs(1).RstClearDone, Regs(2).RstClearDone),
            RstClearCounter   => tmrVote(Regs(0).RstClearCounter, Regs(1).RstClearCounter, Regs(2).RstClearCounter),
            RstClearWr        => tmrVote(Regs(0).RstClearWr, Regs(1).RstClearWr, Regs(2).RstClearWr)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- *** Instantiation Signal Types ***
    type RamData_t is array (natural range <>) of std_logic_vector(Addresses_g-1 downto 0);

    -- *** Instantiation Signals ***
    signal ReadContent_0 : tmr_slv_t(Tmr_g'range)(ContentWidth_g-1 downto 0);
    type RamDataTmr_t is array (natural range <>) of RamData_t(0 to BlocksParallel_c-1);

    signal RamRead_1  : RamDataTmr_t(Tmr_g'range);
    signal RamWrite_1 : RamDataTmr_t(Tmr_g'range);
    signal WrMem_1    : tmr_sl_t(Tmr_g'range);
    signal MatchInt   : tmr_slv_t(Tmr_g'range)(Addresses_g-1 downto 0);
    signal MatchValid : tmr_sl_t(Tmr_g'range);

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
        report "osh_base_cam_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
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
    assert isPower2(RamBlockDepth_g)
        report errorMessage(EntityName_c, "RamBlockDepth_g must be a power of 2")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -------------------------------------------------------------------------------------------
        -- Combinatorial Proccess
        -------------------------------------------------------------------------------------------
        p_cob : process (all) is
            variable c, v                     : TwoProcess_r;
            variable ClearMask_v, SetMask_v   : std_logic_vector(Addresses_g-1 downto 0);
            variable InRdReady_v, InWrReady_v : std_logic;
        begin
            -- *** Hold variables stable ***
            c := r_vote(copy);
            v := c;

            -- *** Input Ready Handling ***
            if ReadPriority_g then
                InRdReady_v := '1';
                InWrReady_v := not Rd_Valid(copy);
            else
                InWrReady_v := '1';
                InRdReady_v := not Wr_Valid(copy);
            end if;
            -- For Write and Rad with strict ordering, wait until write is done
            if c.Write_0 = '1' or c.Clear_0 = '1' or c.ClearAll_0 = '1' then
                InWrReady_v := '0';
                if StrictOrdering_g and compareNoCase(RamBehavior_g, "RBW") then
                    -- If the ordering is not strict or the ram writes befor read, we camm continue reading immediately
                    InRdReady_v := '0';
                else
                    -- If ordering is not strict, we can always take a read after a write (because WrReady is low)
                    InRdReady_v := '1';
                end if;
            end if;
            -- Handle Reset
            if Rst(copy) = '1' or (ClearAfterReset_g and c.RstClearDone = '0') then
                InRdReady_v := '0';
                InWrReady_v := '0';
            end if;
            Rd_Ready(copy) <= InRdReady_v;
            Wr_Ready(copy) <= InWrReady_v;

            -- *** Stage 0 ***
            v.Addr_0     := Wr_Addr(copy);
            v.Write_0    := '0';
            v.Clear_0    := '0';
            v.Read_0     := '0';
            v.ClearAll_0 := '0';
            if InWrReady_v = '1' and Wr_Valid(copy) = '1' then
                v.Content_0  := Wr_Content(copy);
                v.Write_0    := Wr_Write(copy);
                v.Clear_0    := Wr_Clear(copy);
                v.ClearAll_0 := Wr_ClearAll(copy);
            elsif InRdReady_v = '1' and Rd_Valid(copy) = '1' then
                v.Content_0 := Rd_Content(copy);
                v.Read_0    := '1';
            end if;
            if RegisterInput_g then
                ReadContent_0(copy) <= c.Content_0;
            else
                ReadContent_0(copy) <= v.Content_0;
            end if;

            -- *** Stage 1 ***
            if RegisterInput_g then
                -- Wait for RAM to respond
                v.ContentExtended_1                            := (others => '0');
                v.ContentExtended_1(ContentWidth_g-1 downto 0) := c.Content_0;
                v.Addr_1                                       := c.Addr_0;
                v.Write_1                                      := c.Write_0;
                v.Clear_1                                      := c.Clear_0;
                v.Read_1                                       := c.Read_0;
                v.ClearAll_1                                   := c.ClearAll_0;
            else
                -- Skip one register state
                v.ContentExtended_1                            := (others => '0');
                v.ContentExtended_1(ContentWidth_g-1 downto 0) := v.Content_0;
                v.Addr_1                                       := v.Addr_0;
                v.Write_1                                      := v.Write_0;
                v.Clear_1                                      := v.Clear_0;
                v.Read_1                                       := v.Read_0;
                v.ClearAll_1                                   := v.ClearAll_0;
            end if;

            -- *** Stage 2 ***
            v.Read_2 := c.Read_1;
            -- Find one hot matching address
            v.Match_2 := RamRead_1(copy)(0);

            -- Loop over all parallel blocks
            for i in 1 to BlocksParallel_c-1 loop
                v.Match_2 := v.Match_2 and RamRead_1(copy)(i);
            end loop;

            -- Modify CAM content if required
            ClearMask_v := (others => '1');
            SetMask_v   := (others => '0');
            if c.Write_1 = '1' then
                -- Write new CAM entry
                SetMask_v(fromUslv(to01(c.Addr_1))) := '1';
            end if;
            if c.Clear_1 = '1' then
                -- Clear single CAM entry
                ClearMask_v(fromUslv(to01(c.Addr_1))) := '0';
            end if;
            if c.ClearAll_1 = '1' then
                -- Clear all CAM entries - this overrides the single clear mask
                -- Note: ClearAll is somewhat timing suboptimal and shall only be used if this is tolerable
                ClearMask_v := not v.Match_2;
            end if;

            -- loop over all blocks
            for i in 0 to BlocksParallel_c-1 loop
                RamWrite_1(copy)(i) <= (RamRead_1(copy)(i) and ClearMask_v) or SetMask_v;
            end loop;

            WrMem_1(copy) <= c.Write_1 or c.Clear_1 or c.ClearAll_1 or c.RstClearWr;
            -- One hot output
            if RegisterMatch_g then
                MatchValid(copy) <= c.Read_2;
                MatchInt(copy)   <= c.Match_2;
            else
                MatchValid(copy) <= v.Read_2;
                MatchInt(copy)   <= v.Match_2;
            end if;

            -- *** Clear after reset ***
            v.RstClearWr := '0';
            if ClearAfterReset_g then
                -- Increment Counter
                if c.RstClearDone = '0' then
                    if c.RstClearCounter = 2**BlockAddrBits_c-1 then
                        v.RstClearDone := '1';
                    else
                        v.RstClearCounter := c.RstClearCounter + 1;
                    end if;
                else
                    v.RstClearDone := '1';
                end if;
                -- Control clearing signal
                if c.RstClearDone = '0' then
                    -- Deasserting ready signals is done further up where the ready signals are assigned
                    -- Clear CAM
                    v.RstClearWr := '1'; -- Assignment to memory write done further up in code

                    -- loop over all blocks
                    for i in 0 to BlocksParallel_c-1 loop
                        v.ContentExtended_1((i+1)*BlockAddrBits_c-1 downto i*BlockAddrBits_c) := std_logic_vector(c.RstClearCounter);
                    end loop;

                end if;
                if c.RstClearWr = '1' then
                    RamWrite_1(copy) <= (others => (others => '0'));
                end if;
            end if;

            -- *** Assign to signal ***
            r_next(copy) <= v;
        end process;

        -- Output signals
        Match_Valid(copy) <= MatchValid(copy);
        Match_Match(copy) <= MatchInt(copy);

        g_naddrout : if not UseAddrOut_g generate

            -- Dummy signals
            Addr_Valid(copy) <= '0';
            Addr_Found(copy) <= '0';
            Addr_Addr(copy)  <= (others => '0');

        end generate;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Sequential Proccess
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
                    r(i).Write_0         <= '0';
                    r(i).Clear_0         <= '0';
                    r(i).ClearAll_0      <= '0';
                    r(i).Read_0          <= '0';
                    r(i).Write_1         <= '0';
                    r(i).Clear_1         <= '0';
                    r(i).ClearAll_1      <= '0';
                    r(i).Read_1          <= '0';
                    r(i).Read_2          <= '0';
                    r(i).RstClearDone    <= '0';
                    r(i).RstClearCounter <= (others => '0');
                end if;
            end if;
        end process;

    end generate;

    -----------------------------------------------------------------------------------------------
    -- Instantiations
    -----------------------------------------------------------------------------------------------
    -- CAM memory array
    g_addr : for i in 0 to BlocksParallel_c-1 generate
        signal RamWrAddr_1 : tmr_slv_t(Tmr_g'range)(BlockAddrBits_c-1 downto 0);
        signal RamWrData_1 : tmr_slv_t(Tmr_g'range)(Addresses_g-1 downto 0);
        signal RamRdAddr_0 : tmr_slv_t(Tmr_g'range)(BlockAddrBits_c-1 downto 0);
        signal RamRdData_1 : tmr_slv_t(Tmr_g'range)(Addresses_g-1 downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate
            signal ContentExtended_0 : std_logic_vector(TotalAddrBits_c-1 downto 0) := (others => '0');
        begin
            -- Address Assembly
            ContentExtended_0(ContentWidth_g-1 downto 0) <= ReadContent_0(copy);

            RamRdAddr_0(copy) <= to01(ContentExtended_0((i+1)*BlockAddrBits_c-1 downto i*BlockAddrBits_c));
            RamWrAddr_1(copy) <= to01(r_vote(copy).ContentExtended_1((i+1)*BlockAddrBits_c-1 downto i*BlockAddrBits_c));

            -- Data of this block
            RamWrData_1(copy)  <= RamWrite_1(copy)(i);
            RamRead_1(copy)(i) <= RamRdData_1(copy);
        end generate;

        -- RAM Instance
        i_ram : entity work.osh_base_ram_sdp_core
            generic map (
                Depth_g       => RamBlockDepth_g,
                Width_g       => Addresses_g,
                RamStyle_g    => RamStyle_g,
                RamBehavior_g => RamBehavior_g,
                Tmr_g         => Tmr_g,
                RamTmr_g      => RamTmr_g
            )
            port map (
                Clk     => Clk,
                Wr_Addr => RamWrAddr_1,
                Wr_Ena  => WrMem_1,
                Wr_Data => RamWrData_1,
                Rd_Addr => RamRdAddr_0,
                Rd_Data => RamRdData_1
            );

    end generate;

    -- First bit decoder
    g_addrout : if UseAddrOut_g generate

        i_addrout : entity work.osh_base_decode_firstbit_core
            generic map (
                InWidth_g => Addresses_g,
                InReg_g   => false,  -- Regiser is in r
                OutReg_g  => choose(FirstBitDecLatency_g = 0, false, true),
                PlRegs_g  => choose(FirstBitDecLatency_g = 0, 0, FirstBitDecLatency_g-1),
                Tmr_g     => Tmr_g
            )
            port map (
                Clk          => Clk,
                Rst          => Rst,
                In_Data      => MatchInt,
                In_Valid     => MatchValid,
                Out_FirstBit => Addr_Addr,
                Out_Found    => Addr_Found,
                Out_Valid    => Addr_Valid
            );

    end generate;

end architecture;
