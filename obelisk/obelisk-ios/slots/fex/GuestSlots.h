// SPDX-License-Identifier: MIT
// ADR-0009 (obelisk-ios, patch privé) : traduction d'adresse invitée par table de tranches.
// Copié dans FEXCore/Source/Interface/Core/JIT/GuestSlots.h par slots/fex/apply.sh.
//
// Mode actif quand FEXCore::GuestSlotTable != 0 au moment où le JIT génère le code (comme
// GuestBase et GuestSize). Le registre GUESTBASE (x24) contient alors l'adresse de la table
// et non plus une base : hôte(g) = g + table[g >> Shift], entrée 0 = tranche sans hôte.
// Shift et RevBits viennent de la réserve (gs_pool_shift, gs_pool_rev_bits) et sont émis en
// immédiats : le code généré n'est valable que pour la réserve qui l'a vu naître.
#pragma once

#include <CodeEmitter/Emitter.h>

#include <cstdint>

namespace FEXCore::CPU::GuestSlots {
constexpr uint32_t GuestBits = 47;    // = GS_GUEST_BITS de slots/guest_slots.h
constexpr uint32_t DefaultShift = 26; // = GS_SHIFT_DEFAULT
constexpr uint32_t MinShift = 21, MaxShift = 30;     // = GS_SHIFT_MIN, GS_SHIFT_MAX
constexpr uint32_t MinRevBits = 9, MaxRevBits = 20;  // = GS_REV_BITS_MIN, GS_REV_BITS_MAX

// Géométrie de la réserve : tranche de 2^Shift octets, table inverse de 2^RevBits entrées,
// posée juste sous la table (RevBytes octets).
struct Layout {
  uint32_t Shift = DefaultShift;
  uint32_t RevBits = 13;
  constexpr uint64_t RevBytes() const {
    return uint64_t {8} << RevBits;
  }
  // Bornes de l'émetteur : REP compare Count >> (Shift - log2(taille)), et la table inverse est
  // atteinte par sub #RevBytes/4096, lsl #12 (multiple de 4 Kio, immédiat sur 12 bits).
  constexpr bool Valid() const {
    return Shift >= MinShift && Shift <= MaxShift && RevBits >= MinRevBits && RevBits <= MaxRevBits;
  }
};

// BRK des pointeurs hôtes qui avancent (REP, éléments vectoriels) et sortent de la tranche
// active de l'espace : 0x6200 | 0x100 si le pas est négatif | 0x20 écriture | registre. Le
// gestionnaire de signal retrouve l'adresse invitée, la retraduit et reprend (rebase), ou
// livre SIGSEGV si elle n'a pas d'hôte. Distinct de 0x6000..0x61ff (J1.6).
constexpr uint16_t BrkWalk = 0x6200;

inline void EmitConstant(ARMEmitter::Emitter& E, ARMEmitter::Register Dst, uint64_t V) {
  E.movz(ARMEmitter::Size::i64Bit, Dst, V & 0xffff, 0);
  for (uint32_t Shift = 16; Shift < 64; Shift += 16) {
    if ((V >> Shift) & 0xffff) {
      E.movk(ARMEmitter::Size::i64Bit, Dst, (V >> Shift) & 0xffff, Shift);
    }
  }
}

// Out = rev[(Host - PoolBase) >> Shift] de l'espace courant : son décalage si Host est dans une
// tranche active de cet espace, 0 sinon (y compris hors de la réserve, voir GS_POOL_MAX_SLOTS).
// Out doit différer de Host et de Table. NZCV intact.
inline void EmitRevLookup(ARMEmitter::Emitter& E, ARMEmitter::Register Out, ARMEmitter::Register Host,
                          ARMEmitter::Register Table, uint64_t PoolBase, const Layout& L) {
  static_assert((uint64_t {8} << MinRevBits) % 4096 == 0 && (uint64_t {8} << MaxRevBits) / 4096 < 4096);
  EmitConstant(E, Out, PoolBase);
  E.sub(ARMEmitter::Size::i64Bit, Out, Host, Out, ARMEmitter::ShiftType::LSL, 0);
  E.ubfx(ARMEmitter::Size::i64Bit, Out, Out, L.Shift, L.RevBits);
  E.add(ARMEmitter::Size::i64Bit, Out, Table, Out, ARMEmitter::ShiftType::LSL, 3);
  E.sub(ARMEmitter::Size::i64Bit, Out, Out, L.RevBytes() / 4096, true);
  E.ldr(Out.X(), Out, 0);
}

// Contrôle d'un pointeur hôte qui avance : BRK BrkWalk|Flags|Host si Host n'est plus dans une
// tranche active de l'espace. Utilise Check. NZCV intact.
inline void EmitWalkCheck(ARMEmitter::Emitter& E, ARMEmitter::Register Host, ARMEmitter::Register Table,
                          ARMEmitter::Register Check, uint64_t PoolBase, const Layout& L, bool Write, bool Backward) {
  ARMEmitter::ForwardLabel Good {};
  EmitRevLookup(E, Check, Host, Table, PoolBase, L);
  (void)E.cbnz(ARMEmitter::Size::i64Bit, Check, &Good);
  E.brk(BrkWalk | (Backward ? 0x100 : 0) | (Write ? 0x20 : 0) | Host.Idx());
  (void)E.Bind(&Good);
}

// Traduit Guest en Dst. Sur tranche sans hôte ou adresse >= 2^47 : BRK BrkImm, qui porte le
// registre invité, intact (le gestionnaire de signal lit l'adresse invitée dedans). Ne touche
// ni NZCV ni aucun registre autre que Check et Dst. Dst peut être Guest : le BRK précède l'écriture.
// Séquence exécutée et vérifiée par slots/tests/test_xlate_arm64.c.
inline void EmitTranslate(ARMEmitter::Emitter& E, ARMEmitter::Register Dst, ARMEmitter::Register Guest,
                          ARMEmitter::Register Table, ARMEmitter::Register Check, const Layout& L, uint16_t BrkImm) {
  ARMEmitter::ForwardLabel Bad {}, Done {};
  E.lsr(ARMEmitter::Size::i64Bit, Check, Guest, GuestBits);
  (void)E.cbnz(ARMEmitter::Size::i64Bit, Check, &Bad);
  E.lsr(ARMEmitter::Size::i64Bit, Check, Guest, L.Shift);
  E.ldr(Check.X(), Table, Check, ARMEmitter::ExtendedType::LSL_64, 3);
  (void)E.cbz(ARMEmitter::Size::i64Bit, Check, &Bad);
  E.add(ARMEmitter::Size::i64Bit, Dst, Guest, Check, ARMEmitter::ShiftType::LSL, 0);
  (void)E.b(&Done);
  (void)E.Bind(&Bad);
  E.brk(BrkImm);
  (void)E.Bind(&Done);
}
} // namespace FEXCore::CPU::GuestSlots
