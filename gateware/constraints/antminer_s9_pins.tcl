#-----------------------------------------------------------------
# open-logic-bit on the Antminer S9 control board: probe pins
#
# Edit the lists below to choose the pins. The project scripts
# (board = s9) read this file and write build/antminer_s9_probes.xdc
# with exactly num_probes probe pins (plus ext_clk_i when
# ext_clk_support = 1), so no constraint is left pointing at a port
# that does not exist.
#
# Hash board connectors J1..J9: pins 5, 11, 12 and 15 of each go to
# bank 34 (VCCO 3.3 V). Bring the probes in through a level
# translator (SN74LVC8T245 / SN74LVC16T245, B side at 3.3 V, A side
# at the target's logic level), see docs/PORTS.md, "Antminer S9".
#
# Each entry: <package pin> <connector.pin>
#-----------------------------------------------------------------

# Probe order D0, D1, ... The first num_probes entries are used.
# J2 is left out on purpose: W13 / V12 (J2.12 / J2.11) carry the audio
# output in the existing design, R19 (J2.5, IO_0_34) is the
# "plug" line of the hash board connector.
# J6 comes last: J6.11 (U18) is the best external clock input.
set s9_probe_pins {
    T11 J1.5    T12 J1.11   U12 J1.12   T10 J1.15
    T14 J3.5    P14 J3.11   R14 J3.12   T15 J3.15
    Y16 J4.5    W14 J4.11   Y14 J4.12   Y17 J4.15
    T16 J5.5    V15 J5.11   W15 J5.12   U17 J5.15
    T20 J7.5    V20 J7.11   W20 J7.12   U20 J7.15
    Y18 J8.5    V16 J8.11   W16 J8.12   Y19 J8.15
    R16 J9.5    T17 J9.11   R18 J9.12   R17 J9.15
    U14 J6.5    U19 J6.12   U15 J6.15   U18 J6.11
}

# External sample clock (ext_clk_support = 1): a clock capable pin.
# U18 = IO_L12P_T1_MRCC_34 (J6.11). U14 = IO_L11P_T1_SRCC_34 (J6.5)
# would also do. The pin must not be in the probe list above among
# the first num_probes entries.
set s9_ext_clk_pin {U18 J6.11}

# Weak pull-down on every probe input: the translator's outputs go
# high impedance while its A side supply (the target) is off.
set s9_probe_pull PULLDOWN
