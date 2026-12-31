---------------------------------------------------------------------------------------------------
-- Copyright (c) 2025 by Oliver Bruendler
-- Authors: Oliver Bruendler
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description:
---------------------------------------------------------------------------------------------------
-- Check the CRC appended to AXI4-Stream packets and drop packets with errors.
--
-- Documentation: doc/base/osh_base_crc_check.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_base_crc_check of Open Logic.
-- Wrappers:
--   osh_base_crc_check               plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_base_crc_check_dtmr          ports with suffix _0/_1/_2, distributed TMR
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
    use work.osh_base_pkg_logic.all;
    use work.osh_base_pkg_math.all;
    use work.osh_base_pkg_string.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_base_crc_check_core is
    generic (
        DataWidth_g        : positive;
        FifoDepth_g        : positive         := 1024;
        FifoRamStyle_g     : string           := "auto";
        FifoRamBehavior_g  : string           := "RBW";
        Mode_g             : string           := "DROP";
        CrcPolynomial_g    : std_logic_vector;  -- See osh_base_crc
        CrcInitialValue_g  : std_logic_vector := "0";  -- See osh_base_crc
        CrcBitOrder_g      : string           := "MSB_FIRST";  -- See osh_base_crc
        CrcByteOrder_g     : string           := "NONE";  -- See osh_base_crc
        CrcBitflipOutput_g : boolean          := false;  -- See osh_base_crc
        CrcXorOutput_g     : std_logic_vector := "0";  -- See osh_base_crc
        Tmr_g              : tmr_mode_t       := TmrNone_c;
        RamTmr_g           : boolean          := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Control Ports
        Clk        : in    std_logic;
        Rst        : in    tmr_sl_t(Tmr_g'range);
        -- Input
        In_Data    : in    tmr_slv_t(Tmr_g'range)(DataWidth_g-1 downto 0);
        In_Valid   : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        In_Ready   : out   tmr_sl_t(Tmr_g'range);
        In_Last    : in    tmr_sl_t(Tmr_g'range);
        -- Output
        Out_Data   : out   tmr_slv_t(Tmr_g'range)(DataWidth_g-1 downto 0);
        Out_Valid  : out   tmr_sl_t(Tmr_g'range);
        Out_Ready  : in    tmr_sl_t(Tmr_g'range) := (others => '1');
        Out_Last   : out   tmr_sl_t(Tmr_g'range);
        Out_CrcErr : out   tmr_sl_t(Tmr_g'range)
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_base_crc_check_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    -- *** Constants ***
    constant EntityName_c : string := "osh_base_crc_check";

    -- *** Types ***
    type Fsm_t is (First_s, Others_s);

    -- *** Two Process Method ***
    type TwoProcess_r is record
        Data : std_logic_vector(DataWidth_g-1 downto 0);
        Fsm  : Fsm_t;
    end record;

    type TwoProcess_t is array (natural range <>) of TwoProcess_r;

    function tmrVote (a, b, c : Fsm_t) return Fsm_t is
    begin
        return Fsm_t'val(tmrVote(Fsm_t'pos(a), Fsm_t'pos(b), Fsm_t'pos(c)));
    end function;

    function vote (
        Regs   : TwoProcess_t;
        Bypass : std_logic) return TwoProcess_r is
    begin
        if Regs'length = 1 or Bypass = '1' then
            return Regs(0);
        end if;
        return (
            Data => tmrVote(Regs(0).Data, Regs(1).Data, Regs(2).Data),
            Fsm  => tmrVote(Regs(0).Fsm, Regs(1).Fsm, Regs(2).Fsm)
        );
    end function;

    -- Registers, and per copy of the logic: voted registers and next values
    signal r      : TwoProcess_t(0 to RegCopies_c - 1);
    signal r_vote : TwoProcess_t(Tmr_g'range);
    signal r_next : TwoProcess_t(Tmr_g'range);

    -- *** Instantiation Signals ***
    signal Crc_Crc   : tmr_slv_t(Tmr_g'range)(CrcPolynomial_g'length-1 downto 0);
    signal Pl_Valid  : tmr_sl_t(Tmr_g'range);
    signal Pl_Ready  : tmr_sl_t(Tmr_g'range);
    signal Pl_CrcErr : tmr_sl_t(Tmr_g'range);
    signal Pl_Data   : tmr_slv_t(Tmr_g'range)(DataWidth_g-1 downto 0);
    signal In_Beat   : tmr_sl_t(Tmr_g'range);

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
        report "osh_base_crc_check_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    -- *** Assertions ***
    assert CrcPolynomial_g'length <= DataWidth_g
        report errorMessage(EntityName_c, "Polynomial_g must be smaller or equal width than DataWidth_g")
        severity error;

    assert compareNoCase(Mode_g, "drop") or compareNoCase(Mode_g, "flag")
        report errorMessage(EntityName_c, "Mode_g must be FLAG or DROP")
        severity error;

    g_copy : for copy in Tmr_g'range generate

        r_vote(copy) <= vote(r, Bypass(copy));

        -- *** Combinatorial Process ***
        p_comb : process (all) is
            variable c, v : TwoProcess_r;
        begin
            -- *** Hold Variables Stable ***
            c := r_vote(copy);
            v := c;

            -- *** FSM ***
            Pl_CrcErr(copy) <= '0';
            In_Ready(copy)  <= '0';
            Pl_Valid(copy)  <= '0';

            case c.Fsm is
                when First_s =>
                    -- This data is not forwarded but only stored
                    In_Ready(copy) <= '1';
                    Pl_Valid(copy) <= '0';
                    -- Upon first data, change state
                    if In_Valid(copy) = '1' and In_Last(copy) = '0' then -- Ignore single beat packets with CRC only
                        v.Fsm  := Others_s;
                        v.Data := In_Data(copy);
                    end if;

                when Others_s =>
                    -- Handshaking betwen output part (PL or FIFO) and input directly
                    In_Ready(copy) <= Pl_Ready(copy);
                    Pl_Valid(copy) <= In_Valid(copy);

                    -- Handle data and check CRC
                    if Pl_Ready(copy) = '1' and In_Valid(copy) = '1' then
                        v.Data := In_Data(copy);
                        if In_Last(copy) = '1' then
                            v.Fsm := First_s;
                            if In_Data(copy)(CrcPolynomial_g'length-1 downto 0) /= Crc_Crc(copy) then
                                Pl_CrcErr(copy) <= '1';
                            end if;
                        end if;
                    end if;

                -- coverage off
                when others => v.Fsm := First_s; -- unreachable code, safe recovery
                -- coverage on
            end case;

            -- *** Detect Data Beats ***
            In_Beat(copy) <= In_Ready(copy) and In_Valid(copy);

            -- *** Assign Signal ***
            r_next(copy) <= v;

        end process;

        -- *** Instantiations ***
        Pl_Data(copy) <= r_vote(copy).Data;

    end generate;

    -- *** Sequential Process ***
    g_reg : for i in r'range generate
        -- Copy of the logic that feeds this copy of the registers
        constant Src_c : natural := i mod Tmr_g'length;
    begin

        p_seq : process (Clk) is
        begin
            if rising_edge(Clk) then
                r(i) <= r_next(Src_c);

                -- Reset
                if Rst(Src_c) = '1' then
                    r(i).Fsm <= First_s;
                end if;
            end if;
        end process;

    end generate;

    i_crc : entity work.osh_base_crc_core
        generic map (
            DataWidth_g     => DataWidth_g,
            Polynomial_g    => CrcPolynomial_g,
            InitialValue_g  => CrcInitialValue_g,
            BitOrder_g      => CrcBitOrder_g,
            ByteOrder_g     => CrcByteOrder_g,
            BitflipOutput_g => CrcBitflipOutput_g,
            XorOutput_g     => CrcXorOutput_g,
            Tmr_g           => Tmr_g
        )
        port map (
            Clk      => Clk,
            Rst      => Rst,
            In_Data  => In_Data,
            In_Valid => In_Beat,
            In_Last  => In_Last,
            Out_Crc  => Crc_Crc
        );

    -- For DROP a packet FIFO is required
    g_drop : if compareNoCase(Mode_g, "drop") generate

        i_fifo : entity work.osh_base_fifo_packet_core
            generic map (
                Width_g       => DataWidth_g,
                Depth_g       => FifoDepth_g,
                FeatureSet_g  => "DROP_ONLY",
                RamStyle_g    => FifoRamStyle_g,
                RamBehavior_g => FifoRamBehavior_g,
                Tmr_g         => Tmr_g,
                RamTmr_g      => RamTmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                -- Input Data
                In_Valid  => Pl_Valid,
                In_Ready  => Pl_Ready,
                In_Data   => Pl_Data,
                In_Last   => In_Last,
                In_Drop   => Pl_CrcErr,
                Out_Valid => Out_Valid,
                Out_Ready => Out_Ready,
                Out_Data  => Out_Data,
                Out_Last  => Out_Last
            );

        g_copy : for copy in Tmr_g'range generate

            Out_CrcErr(copy) <= Pl_CrcErr(copy);

        end generate;

    end generate;

    g_flag : if compareNoCase(Mode_g, "flag") generate
        signal InData  : tmr_slv_t(Tmr_g'range)(DataWidth_g+1 downto 0);
        signal OutData : tmr_slv_t(Tmr_g'range)(DataWidth_g+1 downto 0);
    begin

        g_copy : for copy in Tmr_g'range generate

            -- Input Assembly
            InData(copy) <= Pl_CrcErr(copy) & In_Last(copy) & r_vote(copy).Data;

            -- Output Disassembly
            Out_CrcErr(copy) <= OutData(copy)(OutData(copy)'high);
            Out_Last(copy)   <= OutData(copy)(OutData(copy)'high-1);
            Out_Data(copy)   <= OutData(copy)(DataWidth_g-1 downto 0);

        end generate;

        -- Instantiation
        i_pl : entity work.osh_base_pl_stage_core
            generic map (
                Width_g => DataWidth_g+2,
                Tmr_g   => Tmr_g
            )
            port map (
                Clk       => Clk,
                Rst       => Rst,
                In_Valid  => Pl_Valid,
                In_Ready  => Pl_Ready,
                In_Data   => InData,
                Out_Valid => Out_Valid,
                Out_Ready => Out_Ready,
                Out_Data  => OutData
            );

    end generate;

end architecture;
