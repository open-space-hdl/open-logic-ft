---------------------------------------------------------------------------------------------------
-- Copyright (c) 2026 by Julian Schneider
-- Authors: Julian Schneider
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- Description
---------------------------------------------------------------------------------------------------
-- ECC-protected configurable delay element using SECDED (Single Error Correction, Double Error
-- Detection) Hamming code. Wraps osh_base_delay_cfg with a codeword-wide word, so every storage
-- tap holds an ECC codeword. The ECC is transparent to the user: data is encoded at the input
-- and decoded/corrected at the output. RstState_g additionally suppresses reading storage that
-- was never written since reset (no spurious error flags during warm-up).
--
-- Documentation: doc/ft/osh_ft_delay_cfg.md
--
-- Core with selectable TMR and array ports (one element per copy), derived from olo_ft_delay_cfg of Open Logic.
-- Wrappers:
--   osh_ft_delay_cfg                 plain ports, Tmr_g = "NONE" or "LOCAL"
--   osh_ft_delay_cfg_dtmr            ports with suffix _0/_1/_2, distributed TMR
--
-- Memories: one RAM per copy of the logic, or a single RAM with voted inputs for RamTmr_g = false.
-- Local TMR does not triplicate memories, the data is protected by the ECC.

---------------------------------------------------------------------------------------------------
-- Libraries
---------------------------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

library work;
    use work.osh_base_pkg_math.all;
    use work.osh_ft_pkg_ecc.all;
    use work.osh_base_pkg_tmr.all;
    use work.osh_base_pkg_attribute.all;

---------------------------------------------------------------------------------------------------
-- Entity
---------------------------------------------------------------------------------------------------
entity osh_ft_delay_cfg_core is
    generic (
        Width_g       : positive;
        MaxDelay_g    : positive             := 256;
        SupportZero_g : boolean              := false;
        RstState_g    : boolean              := true;
        RamBehavior_g : string               := "RBW";
        RamStyle_g    : string               := "auto";
        EccPipeline_g : natural range 0 to 1 := 0;
        Tmr_g         : tmr_mode_t           := TmrNone_c;
        RamTmr_g      : boolean              := true  -- Only used for TmrDistributed_c
    );
    port (
        -- Control Ports
        Clk               : in    std_logic;
        Rst               : in    tmr_sl_t(Tmr_g'range);
        Delay             : in    tmr_slv_t(Tmr_g'range)(log2ceil(MaxDelay_g + 1) - 1 downto 0);
        -- Data
        In_Data           : in    tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        In_Valid          : in    tmr_sl_t(Tmr_g'range)                                          := (others => '1');
        Out_Data          : out   tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
        Out_EccSec        : out   tmr_sl_t(Tmr_g'range);
        Out_EccDed        : out   tmr_sl_t(Tmr_g'range);
        -- Error injection (latched, applied to the next In_Valid beat)
        In_ErrInj_BitFlip : in    tmr_slv_t(Tmr_g'range)(eccCodewordWidth(Width_g) - 1 downto 0) := (others => (others => '0'));
        In_ErrInj_Valid   : in    tmr_sl_t(Tmr_g'range)                                          := (others => '0')
    );
end entity;

---------------------------------------------------------------------------------------------------
-- Architecture
---------------------------------------------------------------------------------------------------
architecture rtl of osh_ft_delay_cfg_core is

    -- *** TMR ***
    constant RegCopies_c : positive := tmrRegCopies(Tmr_g);
    constant Keep_c      : boolean  := RegCopies_c > 1;
    constant KeepInt_c   : integer  := choose(Keep_c, 1, 0);

    constant CodewordWidth_c : positive := eccCodewordWidth(Width_g);

    -- With the optional output register (EccPipeline_g = 1) the wrapped delay runs one sample
    -- shorter, so the base entity must support a delay of zero (combinational bypass).
    constant BaseSupportZero_c : boolean := SupportZero_g or (EccPipeline_g = 1);

    -- Encoder -> delay line (codeword domain)
    signal EncCodeword : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);

    -- Delay applied to the wrapped entity (Delay - EccPipeline_g, clamped at zero)
    signal BaseDelay : tmr_slv_t(Tmr_g'range)(log2ceil(MaxDelay_g + 1) - 1 downto 0);

    -- Delay line -> decoder (codeword domain)
    signal DlyCodeword : tmr_slv_t(Tmr_g'range)(CodewordWidth_c - 1 downto 0);

    -- Combinational decoder outputs
    signal DecData   : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
    signal DecEccSec : tmr_sl_t(Tmr_g'range);
    signal DecEccDed : tmr_sl_t(Tmr_g'range);

    -- Outputs before the warm-up gate
    signal UngatedData   : tmr_slv_t(Tmr_g'range)(Width_g - 1 downto 0);
    signal UngatedEccSec : tmr_sl_t(Tmr_g'range);
    signal UngatedEccDed : tmr_sl_t(Tmr_g'range);

    -- Always '0', keeps the voters of the copies apart
    signal Bypass : tmr_sl_t(Tmr_g'range);

begin

    assert tmrModeValid(Tmr_g)
        report "osh_ft_delay_cfg_core - Tmr_g must be TmrNone_c, TmrLocal_c or TmrDistributed_c"
        severity failure;

    i_bypass : entity work.osh_base_private_tmr_bypass
        generic map (
            Tmr_g => Tmr_g
        )
        port map (
            Bypass => Bypass
        );

    g_copy : for copy in Tmr_g'range generate

        -- Delay seen by the wrapped entity
        g_basedelay_comb : if EccPipeline_g = 0 generate
            BaseDelay(copy) <= Delay(copy);
        end generate;

        g_basedelay_reg : if EccPipeline_g = 1 generate
            BaseDelay(copy) <= std_logic_vector(unsigned(Delay(copy)) - 1) when unsigned(Delay(copy)) /= 0 else
                               (others => '0');
        end generate;

        -- Combinational output (EccPipeline_g = 0)
        g_comb : if EccPipeline_g = 0 generate
            UngatedData(copy)   <= DecData(copy);
            UngatedEccSec(copy) <= DecEccSec(copy);
            UngatedEccDed(copy) <= DecEccDed(copy);
        end generate;

        g_norststate : if not RstState_g generate
            Out_Data(copy)   <= UngatedData(copy);
            Out_EccSec(copy) <= UngatedEccSec(copy);
            Out_EccDed(copy) <= UngatedEccDed(copy);
        end generate;

    end generate;

    -- Encoder: combinational encode, the injection latch inside the codec is armed by
    -- In_ErrInj_Valid and cleared/applied on the next In_Valid beat.
    i_enc : entity work.osh_ft_ecc_encode_core
        generic map (
            Width_g    => Width_g,
            Pipeline_g => 0,
            UseReady_g => false,
            Tmr_g      => Tmr_g
        )
        port map (
            Clk            => Clk,
            Rst            => Rst,
            In_Valid       => In_Valid,
            In_Ready       => open,
            In_Data        => In_Data,
            Out_Valid      => open,
            Out_Codeword   => EncCodeword,
            ErrInj_BitFlip => In_ErrInj_BitFlip,
            ErrInj_Valid   => In_ErrInj_Valid
        );

    -- Base configurable delay with codeword-wide word. Every storage tap holds an ECC codeword,
    -- so a single upset in any storage medium is corrected at decode.
    i_delay : entity work.osh_base_delay_cfg_core
        generic map (
            Width_g       => CodewordWidth_c,
            MaxDelay_g    => MaxDelay_g,
            SupportZero_g => BaseSupportZero_c,
            RamBehavior_g => RamBehavior_g,
            RamStyle_g    => RamStyle_g,
            Tmr_g         => Tmr_g,
            RamTmr_g      => RamTmr_g
        )
        port map (
            Clk      => Clk,
            Rst      => Rst,
            Delay    => BaseDelay,
            In_Data  => EncCodeword,
            In_Valid => In_Valid,
            Out_Data => DlyCodeword
        );

    -- Decoder: combinational decode + SEC/DED flags, time-aligned with the data
    i_dec : entity work.osh_ft_ecc_decode_core
        generic map (
            Width_g    => Width_g,
            Pipeline_g => 0,
            UseReady_g => false,
            Tmr_g      => Tmr_g
        )
        port map (
            Clk            => Clk,
            Rst            => Rst,
            In_Valid       => (others => '1'),
            In_Codeword    => DlyCodeword,
            Out_Ready      => (others => '1'),
            Out_Data       => DecData,
            Out_EccSec     => DecEccSec,
            Out_EccDed     => DecEccDed,
            ErrInj_BitFlip => (others => (others => '0')),
            ErrInj_Valid   => (others => '0')
        );

    -- Registered output (EccPipeline_g = 1): one In_Valid-gated register on the decoded outputs.
    -- It contributes the one sample removed from the wrapped delay, so the total stays Delay.
    -- With SupportZero_g the Delay = 0 bypass goes combinationally around the register.
    g_reg : if EccPipeline_g = 1 generate
        type TwoProcess_r is record
            Data   : std_logic_vector(Width_g - 1 downto 0);
            EccSec : std_logic;
            EccDed : std_logic;
        end record;

        constant TwoProcessRst_c : TwoProcess_r := (
            Data   => (others => '0'),
            EccSec => '0',
            EccDed => '0'
        );

        type TwoProcess_t is array (natural range <>) of TwoProcess_r;

        function vote (
            Regs   : TwoProcess_t;
            Bypass : std_logic) return TwoProcess_r is
        begin
            if Regs'length = 1 or Bypass = '1' then
                return Regs(0);
            end if;
            return (
                Data   => tmrVote(Regs(0).Data, Regs(1).Data, Regs(2).Data),
                EccSec => tmrVote(Regs(0).EccSec, Regs(1).EccSec, Regs(2).EccSec),
                EccDed => tmrVote(Regs(0).EccDed, Regs(1).EccDed, Regs(2).EccDed)
            );
        end function;

        -- Registers, and per copy of the logic: voted registers and next values
        signal r      : TwoProcess_t(0 to RegCopies_c - 1) := (others => TwoProcessRst_c);
        signal r_vote : TwoProcess_t(Tmr_g'range);
        signal r_next : TwoProcess_t(Tmr_g'range);

        -- Synthesis attributes - keep the copies apart (no effect without TMR)
        attribute dont_touch of r, r_vote, r_next : signal is Keep_c;
        attribute preserve of r : signal is Keep_c;
        attribute dont_merge of r : signal is Keep_c;
        attribute syn_preserve of r : signal is KeepInt_c;
        attribute syn_keep of r_vote, r_next : signal is KeepInt_c;
    begin

        g_copy : for copy in Tmr_g'range generate

            r_vote(copy) <= vote(r, Bypass(copy));

            p_comb : process (all) is
                variable c, v : TwoProcess_r;
            begin
                c := r_vote(copy);
                v := c;

                if In_Valid(copy) = '1' then
                    v.Data   := DecData(copy);
                    v.EccSec := DecEccSec(copy);
                    v.EccDed := DecEccDed(copy);
                end if;

                r_next(copy) <= v;
            end process;

            g_zero : if SupportZero_g generate
                UngatedData(copy)   <= DecData(copy) when fromUslv(Delay(copy)) = 0 else r_vote(copy).Data;
                UngatedEccSec(copy) <= DecEccSec(copy) when fromUslv(Delay(copy)) = 0 else r_vote(copy).EccSec;
                UngatedEccDed(copy) <= DecEccDed(copy) when fromUslv(Delay(copy)) = 0 else r_vote(copy).EccDed;
            end generate;

            g_nozero : if not SupportZero_g generate
                UngatedData(copy)   <= r_vote(copy).Data;
                UngatedEccSec(copy) <= r_vote(copy).EccSec;
                UngatedEccDed(copy) <= r_vote(copy).EccDed;
            end generate;

        end generate;

        g_reg : for i in r'range generate
            -- Copy of the logic that feeds this copy of the registers
            constant Src_c : natural := i mod Tmr_g'length;
        begin

            p_seq : process (Clk) is
            begin
                if rising_edge(Clk) then
                    r(i) <= r_next(Src_c);
                    if Rst(Src_c) = '1' then
                        r(i) <= TwoProcessRst_c;
                    end if;
                end if;
            end process;

        end generate;

    end generate;

    -- Warm-up gate: suppress output data and error flags while the configured delay reaches
    -- back to storage that was never written since reset (would decode as garbage codewords
    -- with spurious error flags). Covers reset and delay increases beyond the written history.
    g_rststate : if RstState_g generate
        type Warmup_r is record
            Cnt : natural range 0 to MaxDelay_g;
        end record;

        type Warmup_t is array (natural range <>) of Warmup_r;

        function vote (
            Regs   : Warmup_t;
            Bypass : std_logic) return Warmup_r is
        begin
            if Regs'length = 1 or Bypass = '1' then
                return Regs(0);
            end if;
            return (
                Cnt => tmrVote(Regs(0).Cnt, Regs(1).Cnt, Regs(2).Cnt)
            );
        end function;

        -- Registers, and per copy of the logic: voted registers and next values
        signal rw      : Warmup_t(0 to RegCopies_c - 1) := (others => (Cnt => 0));
        signal rw_vote : Warmup_t(Tmr_g'range);
        signal rw_next : Warmup_t(Tmr_g'range);

        -- Synthesis attributes - keep the copies apart (no effect without TMR)
        attribute dont_touch of rw, rw_vote, rw_next : signal is Keep_c;
        attribute preserve of rw : signal is Keep_c;
        attribute dont_merge of rw : signal is Keep_c;
        attribute syn_preserve of rw : signal is KeepInt_c;
        attribute syn_keep of rw_vote, rw_next : signal is KeepInt_c;
    begin

        g_copy : for copy in Tmr_g'range generate

            rw_vote(copy) <= vote(rw, Bypass(copy));

            p_comb_warmup : process (all) is
                variable c, v : Warmup_r;
            begin
                c := rw_vote(copy);
                v := c;

                if In_Valid(copy) = '1' and c.Cnt < MaxDelay_g then
                    v.Cnt := c.Cnt + 1;
                end if;

                rw_next(copy) <= v;
            end process;

            Out_Data(copy)   <= (others => '0') when rw_vote(copy).Cnt < fromUslv(Delay(copy)) else UngatedData(copy);
            Out_EccSec(copy) <= '0' when rw_vote(copy).Cnt < fromUslv(Delay(copy)) else UngatedEccSec(copy);
            Out_EccDed(copy) <= '0' when rw_vote(copy).Cnt < fromUslv(Delay(copy)) else UngatedEccDed(copy);

        end generate;

        g_reg_warmup : for i in rw'range generate
            -- Copy of the logic that feeds this copy of the registers
            constant Src_c : natural := i mod Tmr_g'length;
        begin

            p_seq_warmup : process (Clk) is
            begin
                if rising_edge(Clk) then
                    rw(i) <= rw_next(Src_c);
                    if Rst(Src_c) = '1' then
                        rw(i).Cnt <= 0;
                    end if;
                end if;
            end process;

        end generate;

    end generate;

end architecture;
